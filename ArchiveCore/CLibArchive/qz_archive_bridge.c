#include "qz_archive_bridge.h"

#include <archive.h>
#include <archive_entry.h>
#include <lzma.h>

#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

struct qz_reader {
    struct archive *a;
    uint64_t next_id;
    bool is_zip;
    bool has_passphrase;
};

struct qz_writer {
    struct archive *a;
    qz_write_format_t format;
    bool default_store;
    bool currently_store;
    bool closed;
};

static pthread_once_t g_locale_once = PTHREAD_ONCE_INIT;

static void init_utf8_locale_once(void) {
    if (!setlocale(LC_CTYPE, "UTF-8")) {
        if (!setlocale(LC_CTYPE, "en_US.UTF-8")) {
            setlocale(LC_CTYPE, "");
        }
    }
}

static void ensure_utf8_locale(void) {
    pthread_once(&g_locale_once, init_utf8_locale_once);
}

static void copy_err(char *dst, size_t dst_len, const char *msg) {
    if (!dst || dst_len == 0) return;
    if (!msg) {
        dst[0] = '\0';
        return;
    }
    snprintf(dst, dst_len, "%s", msg);
}

static bool contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle) return false;
    return strcasestr(haystack, needle) != NULL;
}

static qz_status_t classify_archive_error(struct archive *a, int r, bool has_passphrase, char *err_buf, size_t err_buf_len) {
    const char *msg = a ? archive_error_string(a) : NULL;
    int errnum = a ? archive_errno(a) : 0;
    copy_err(err_buf, err_buf_len, msg ? msg : "Archive operation failed");

    if (r == ARCHIVE_EOF) return QZ_STATUS_EOF;
    if (r == ARCHIVE_OK) return QZ_STATUS_OK;

    if (msg) {
        if (contains_ci(msg, "memory limit") ||
            contains_ci(msg, "exceeds limit") ||
            contains_ci(msg, "exceeds decoder memory limit") ||
            (errnum == ENOMEM && contains_ci(msg, "lzma"))) {
            return QZ_STATUS_ERR_MEMORY_LIMIT;
        }
        if (contains_ci(msg, "Passphrase is required") ||
            contains_ci(msg, "passphrase required") ||
            contains_ci(msg, "Encrypted file is unsupported") ||
            contains_ci(msg, "Encryption is not supported") ||
            contains_ci(msg, "not yet supported") ||
            contains_ci(msg, "encryption support") ||
            contains_ci(msg, "file content is encrypted")) {
            if (contains_ci(msg, "unsupported") ||
                contains_ci(msg, "not supported") ||
                contains_ci(msg, "not yet supported") ||
                contains_ci(msg, "encryption support") ||
                contains_ci(msg, "file content is encrypted")) {
                return QZ_STATUS_ERR_UNSUPPORTED;
            }
            return QZ_STATUS_ERR_PASSWORD_REQUIRED;
        }
        if (contains_ci(msg, "Incorrect passphrase") ||
            contains_ci(msg, "bad password") ||
            contains_ci(msg, "HMAC") ||
            (has_passphrase && (contains_ci(msg, "ZIP bad Authentication") ||
                                contains_ci(msg, "CRC") ||
                                contains_ci(msg, "inflate") ||
                                contains_ci(msg, "decryption")))) {
            return QZ_STATUS_ERR_PASSWORD_OR_CORRUPT;
        }
        if (contains_ci(msg, "CRC") ||
            contains_ci(msg, "checksum") ||
            contains_ci(msg, "BLAKE2") ||
            contains_ci(msg, "bad Authentication")) {
            return QZ_STATUS_ERR_CHECKSUM;
        }
        if (contains_ci(msg, "Unrecognized archive format") ||
            contains_ci(msg, "Unsupported") ||
            contains_ci(msg, "unsupported")) {
            return QZ_STATUS_ERR_UNSUPPORTED;
        }
    }

    if (errnum == ENOMEM) return QZ_STATUS_ERR_MEMORY_LIMIT;
    if (errnum == EACCES || errnum == EPERM || errnum == ENOENT || errnum == ENOSPC) {
        return QZ_STATUS_ERR_IO;
    }
    return QZ_STATUS_ERR_CORRUPT;
}

static bool is_valid_utf8(const uint8_t *bytes, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint8_t b = bytes[i];
        if (b < 0x80) {
            i++;
        } else if ((b & 0xE0) == 0xC0) {
            if (i + 1 >= len) return false;
            uint8_t b1 = bytes[i + 1];
            if ((b1 & 0xC0) != 0x80) return false;
            uint32_t cp = ((uint32_t)(b & 0x1F) << 6) | (b1 & 0x3F);
            if (cp < 0x80) return false;
            i += 2;
        } else if ((b & 0xF0) == 0xE0) {
            if (i + 2 >= len) return false;
            uint8_t b1 = bytes[i + 1], b2 = bytes[i + 2];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return false;
            uint32_t cp = ((uint32_t)(b & 0x0F) << 12) | ((uint32_t)(b1 & 0x3F) << 6) | (b2 & 0x3F);
            if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) return false;
            i += 3;
        } else if ((b & 0xF8) == 0xF0) {
            if (i + 3 >= len) return false;
            uint8_t b1 = bytes[i + 1], b2 = bytes[i + 2], b3 = bytes[i + 3];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return false;
            uint32_t cp = ((uint32_t)(b & 0x07) << 18) | ((uint32_t)(b1 & 0x3F) << 12) | ((uint32_t)(b2 & 0x3F) << 6) | (b3 & 0x3F);
            if (cp < 0x10000 || cp > 0x10FFFF) return false;
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

static uint16_t rd_le16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd_le64(const uint8_t *p) {
    return (uint64_t)rd_le32(p) | ((uint64_t)rd_le32(p + 4) << 32);
}

static bool pread_exact(int fd, void *buf, size_t len, off_t offset) {
    uint8_t *p = (uint8_t *)buf;
    size_t remaining = len;
    while (remaining > 0) {
        ssize_t n = pread(fd, p, remaining, offset);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        p += n;
        offset += n;
        remaining -= (size_t)n;
    }
    return true;
}

bool qz_probe_zip_central_directory(const char *path, qz_zip_cd_probe_t *out_probe) {
    if (!path || !out_probe) return false;
    memset(out_probe, 0, sizeof(*out_probe));

    int fd = open(path, O_RDONLY);
    if (fd < 0) return false;

    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 22) {
        close(fd);
        return false;
    }

    uint64_t file_size = (uint64_t)st.st_size;
    size_t tail_len = file_size < 65557 ? (size_t)file_size : 65557;
    uint8_t *tail = (uint8_t *)malloc(tail_len);
    if (!tail) {
        close(fd);
        return false;
    }

    off_t tail_offset = (off_t)(file_size - tail_len);
    if (!pread_exact(fd, tail, tail_len, tail_offset)) {
        free(tail);
        close(fd);
        return false;
    }

    /* Search backwards for EOCD signature 0x06054b50 */
    ssize_t eocd_pos = -1;
    for (ssize_t i = (ssize_t)tail_len - 22; i >= 0; i--) {
        if (tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
            uint16_t comment_len = rd_le16(tail + i + 20);
            if ((size_t)i + 22 + comment_len == tail_len) {
                eocd_pos = i;
                break;
            }
        }
    }

    if (eocd_pos < 0) {
        free(tail);
        close(fd);
        return false;
    }

    uint64_t cd_entries = rd_le16(tail + eocd_pos + 10);
    uint64_t cd_size = rd_le32(tail + eocd_pos + 12);
    uint64_t cd_offset = rd_le32(tail + eocd_pos + 16);
    uint64_t eocd_abs_offset = (uint64_t)tail_offset + (uint64_t)eocd_pos;

    /* Check ZIP64 EOCD Locator right before EOCD */
    if (eocd_abs_offset >= 20) {
        uint8_t loc[20];
        if (pread_exact(fd, loc, 20, (off_t)(eocd_abs_offset - 20)) &&
            rd_le32(loc) == 0x07064b50) {
            uint64_t z64_eocd_off = rd_le64(loc + 8);
            if (z64_eocd_off + 56 <= file_size) {
                uint8_t z64[56];
                if (pread_exact(fd, z64, 56, (off_t)z64_eocd_off) &&
                    rd_le32(z64) == 0x06064b50) {
                    out_probe->is_zip64 = true;
                    cd_entries = rd_le64(z64 + 32);
                    cd_size = rd_le64(z64 + 40);
                    cd_offset = rd_le64(z64 + 48);
                }
            }
        }
    }

    free(tail);

    if (cd_offset > file_size || cd_size > file_size - cd_offset) {
        close(fd);
        return false;
    }

    out_probe->is_zip = true;
    out_probe->cd_entry_count = cd_entries;

    /* Scan Central Directory entries (bounded to reasonable 64 MiB safety cap for probe) */
    uint64_t pos = cd_offset;
    uint64_t end = cd_offset + cd_size;
    uint64_t scanned = 0;
    uint8_t hdr[46];
    uint8_t stack_buf[4096];

    while (pos + 46 <= end && scanned < 500000) {
        if (!pread_exact(fd, hdr, 46, (off_t)pos)) break;
        if (rd_le32(hdr) != 0x02014b50) break;

        uint16_t flags = rd_le16(hdr + 8);
        uint16_t method = rd_le16(hdr + 10);
        uint16_t name_len = rd_le16(hdr + 28);
        uint16_t extra_len = rd_le16(hdr + 30);
        uint16_t comment_len = rd_le16(hdr + 32);

        uint64_t next_pos = pos + 46 + name_len + extra_len + comment_len;
        if (next_pos > end) break;

        bool is_utf8_flag = (flags & (1U << 11)) != 0;
        bool is_encrypted = (flags & 1U) != 0;
        bool is_strong_enc = (flags & (1U << 6)) != 0;

        /* Read filename & extra field */
        size_t var_len = (size_t)name_len + (size_t)extra_len;
        uint8_t *var_buf = var_len <= sizeof(stack_buf) ? stack_buf : (uint8_t *)malloc(var_len);
        if (!var_buf) break;

        if (var_len > 0 && pread_exact(fd, var_buf, var_len, (off_t)(pos + 46))) {
            const uint8_t *name_bytes = var_buf;
            const uint8_t *extra_bytes = var_buf + name_len;
            bool has_unicode_extra = false;

            /* Inspect extra fields for 0x7075 (Info-ZIP Unicode Path), 0x9901 (WinZip AES), 0x0001 (ZIP64) */
            size_t epos = 0;
            uint8_t aes_strength = 0;
            while (epos + 4 <= extra_len) {
                uint16_t eid = rd_le16(extra_bytes + epos);
                uint16_t esz = rd_le16(extra_bytes + epos + 2);
                if (epos + 4 + esz > extra_len) break;
                if (eid == 0x7075) {
                    has_unicode_extra = true;
                } else if (eid == 0x0001) {
                    out_probe->is_zip64 = true;
                } else if (eid == 0x9901 && esz >= 7) {
                    /* WinZip AES extra data: 2B ver, 2B 'AE', 1B strength (1=128, 2=192, 3=256), 2B method */
                    aes_strength = extra_bytes[epos + 4 + 4];
                }
                epos += 4 + esz;
            }

            if (is_encrypted) {
                out_probe->has_encrypted_entries = true;
                if (is_strong_enc) {
                    out_probe->encryption = QZ_ENCRYPTION_UNSUPPORTED;
                } else if (method == 99) {
                    if (aes_strength == 1) out_probe->encryption = QZ_ENCRYPTION_WINZIP_AES128;
                    else if (aes_strength == 2) out_probe->encryption = QZ_ENCRYPTION_WINZIP_AES192;
                    else if (aes_strength == 3) out_probe->encryption = QZ_ENCRYPTION_WINZIP_AES256;
                    else out_probe->encryption = QZ_ENCRYPTION_UNKNOWN;
                } else if (out_probe->encryption == QZ_ENCRYPTION_NONE) {
                    out_probe->encryption = QZ_ENCRYPTION_ZIPCRYPTO;
                }
            }

            if (!is_utf8_flag && !has_unicode_extra && name_len > 0) {
                bool has_high_byte = false;
                for (size_t k = 0; k < name_len; k++) {
                    if (name_bytes[k] >= 0x80) {
                        has_high_byte = true;
                        break;
                    }
                }
                if (has_high_byte && !is_valid_utf8(name_bytes, name_len)) {
                    out_probe->has_legacy_non_utf8_names = true;
                }
            }
        }

        if (var_buf != stack_buf) free(var_buf);
        pos = next_pos;
        scanned++;
    }

    close(fd);
    return true;
}

static int enable_whitelisted_readers(struct archive *a, uint64_t memlimit_bytes, const char *hdrcharset, const char *passphrase) {
    quickzip_set_decoder_memlimit(memlimit_bytes);

    /* Whitelisted filters only */
    archive_read_support_filter_gzip(a);
    archive_read_support_filter_xz(a);
    archive_read_support_filter_bzip2(a);
    archive_read_support_filter_none(a);

    /* Whitelisted formats only */
    archive_read_support_format_zip(a);
    archive_read_support_format_7zip(a);
    archive_read_support_format_rar(a);
    archive_read_support_format_rar5(a);
    archive_read_support_format_tar(a);
    archive_read_support_format_raw(a);

    char mem_str[32];
    snprintf(mem_str, sizeof(mem_str), "%llu", (unsigned long long)memlimit_bytes);
    archive_read_set_format_option(a, "7zip", "memlimit", mem_str);

    if (hdrcharset && hdrcharset[0] != '\0') {
        int opt_r = archive_read_set_format_option(a, "zip", "hdrcharset", hdrcharset);
        if (opt_r != ARCHIVE_OK && opt_r != ARCHIVE_WARN) {
            return opt_r;
        }
    }

    if (passphrase && passphrase[0] != '\0') {
        archive_read_add_passphrase(a, passphrase);
    }

    return ARCHIVE_OK;
}

static qz_format_kind_t classify_format(int fmt_code, int filter_code) {
    int base = fmt_code & ARCHIVE_FORMAT_BASE_MASK;
    switch (base) {
        case ARCHIVE_FORMAT_ZIP:
            return QZ_FORMAT_ZIP;
        case ARCHIVE_FORMAT_7ZIP:
            return QZ_FORMAT_7ZIP;
        case ARCHIVE_FORMAT_RAR:
            return QZ_FORMAT_RAR4;
        case ARCHIVE_FORMAT_RAR_V5:
            return QZ_FORMAT_RAR5;
        case ARCHIVE_FORMAT_TAR:
            if (filter_code == ARCHIVE_FILTER_GZIP) return QZ_FORMAT_TAR_GZ;
            if (filter_code == ARCHIVE_FILTER_XZ) return QZ_FORMAT_TAR_XZ;
            if (filter_code == ARCHIVE_FILTER_BZIP2) return QZ_FORMAT_TAR_BZ2;
            return QZ_FORMAT_TAR;
        case ARCHIVE_FORMAT_RAW:
            if (filter_code == ARCHIVE_FILTER_GZIP) return QZ_FORMAT_SINGLE_GZ;
            if (filter_code == ARCHIVE_FILTER_XZ) return QZ_FORMAT_SINGLE_XZ;
            if (filter_code == ARCHIVE_FILTER_BZIP2) return QZ_FORMAT_SINGLE_BZ2;
            /* Raw uncompressed regular file is NOT an archive */
            return QZ_FORMAT_UNKNOWN;
        default:
            return QZ_FORMAT_UNKNOWN;
    }
}

const char *qz_libarchive_version(void) {
    return archive_version_string();
}

const char *qz_liblzma_version(void) {
    return lzma_version_string();
}

qz_status_t qz_inspect_file(const char *path, uint64_t memlimit_bytes, qz_inspect_info_t *out_info) {
    ensure_utf8_locale();
    if (!path || !out_info) return QZ_STATUS_ERR_INTERNAL;
    memset(out_info, 0, sizeof(*out_info));

    /* First probe ZIP Central Directory cleanly without decompressing data */
    qz_zip_cd_probe_t zip_probe;
    bool probed_zip = qz_probe_zip_central_directory(path, &zip_probe);

    struct archive *a = archive_read_new();
    if (!a) return QZ_STATUS_ERR_INTERNAL;

    enable_whitelisted_readers(a, memlimit_bytes, NULL, NULL);

    int r = archive_read_open_filename(a, path, 262144);
    if (r != ARCHIVE_OK) {
        qz_status_t st = classify_archive_error(a, r, false, out_info->error_message, sizeof(out_info->error_message));
        archive_read_free(a);
        return st;
    }

    struct archive_entry *entry = NULL;
    r = archive_read_next_header(a, &entry);

    int fmt_code = archive_format(a);
    int filter_code = archive_filter_code(a, 0);
    const char *fmt_name = archive_format_name(a);
    const char *flt_name = archive_filter_name(a, 0);

    if (fmt_name) copy_err(out_info->format_name, sizeof(out_info->format_name), fmt_name);
    if (flt_name) copy_err(out_info->filter_name, sizeof(out_info->filter_name), flt_name);

    qz_format_kind_t kind = classify_format(fmt_code, filter_code);

    /* Handle archives whose headers are encrypted (e.g. RAR4/RAR5/7z encrypted headers) */
    if (r != ARCHIVE_OK && r != ARCHIVE_EOF) {
        qz_status_t st = classify_archive_error(a, r, false, out_info->error_message, sizeof(out_info->error_message));
        int has_enc = archive_read_has_encrypted_entries(a);
        if (has_enc == 1 || contains_ci(out_info->error_message, "encrypt") || contains_ci(out_info->error_message, "passphrase")) {
            out_info->format = kind;
            out_info->has_encrypted_entries = true;
            out_info->has_encrypted_headers = true;
            out_info->encryption = QZ_ENCRYPTION_UNSUPPORTED;
        }
        archive_read_close(a);
        archive_read_free(a);
        return st;
    }

    if (kind == QZ_FORMAT_UNKNOWN) {
        copy_err(out_info->error_message, sizeof(out_info->error_message), "Unsupported or unrecognized archive format");
        archive_read_close(a);
        archive_read_free(a);
        return QZ_STATUS_ERR_UNSUPPORTED;
    }

    out_info->format = kind;
    out_info->is_single_file_stream = (kind == QZ_FORMAT_SINGLE_GZ || kind == QZ_FORMAT_SINGLE_XZ || kind == QZ_FORMAT_SINGLE_BZ2);

    if (kind == QZ_FORMAT_ZIP && probed_zip && zip_probe.is_zip) {
        out_info->is_zip64 = zip_probe.is_zip64;
        out_info->has_legacy_non_utf8_names = zip_probe.has_legacy_non_utf8_names;
        out_info->has_encrypted_entries = zip_probe.has_encrypted_entries;
        out_info->encryption = zip_probe.encryption;
    } else if (!out_info->is_single_file_stream) {
        int has_enc = archive_read_has_encrypted_entries(a);
        bool enc_found = (has_enc == 1 || (entry && archive_entry_is_encrypted(entry)));
        /* For formats like RAR4/RAR5/7z where only some entries are encrypted,
         * scan metadata headers (skipping payload) up to a fast cap. */
        if (!enc_found && (kind == QZ_FORMAT_RAR4 || kind == QZ_FORMAT_RAR5 || kind == QZ_FORMAT_7ZIP)) {
            int scanned = 1;
            while (scanned < 4096) {
                if (archive_read_data_skip(a) != ARCHIVE_OK) break;
                struct archive_entry *next_e = NULL;
                int nr = archive_read_next_header(a, &next_e);
                if (nr != ARCHIVE_OK && nr != ARCHIVE_WARN) break;
                scanned++;
                if (archive_read_has_encrypted_entries(a) == 1 || (next_e && archive_entry_is_encrypted(next_e))) {
                    enc_found = true;
                    break;
                }
            }
        }
        if (enc_found) {
            out_info->has_encrypted_entries = true;
            out_info->encryption = QZ_ENCRYPTION_UNSUPPORTED;
        }
    }

    archive_read_close(a);
    archive_read_free(a);
    return QZ_STATUS_OK;
}

qz_status_t qz_reader_open(
    const char *path,
    const char *hdrcharset,
    const char *passphrase,
    uint64_t memlimit_bytes,
    size_t block_size,
    qz_reader_t **out_reader,
    char *err_buf,
    size_t err_buf_len
) {
    ensure_utf8_locale();
    if (!path || !out_reader) return QZ_STATUS_ERR_INTERNAL;
    *out_reader = NULL;

    struct archive *a = archive_read_new();
    if (!a) return QZ_STATUS_ERR_INTERNAL;

    int opt_r = enable_whitelisted_readers(a, memlimit_bytes, hdrcharset, passphrase);
    if (opt_r != ARCHIVE_OK && opt_r != ARCHIVE_WARN) {
        qz_status_t st = classify_archive_error(a, opt_r, passphrase != NULL, err_buf, err_buf_len);
        archive_read_free(a);
        return st;
    }

    size_t blk = block_size > 0 ? block_size : 262144;
    int r = archive_read_open_filename(a, path, blk);
    if (r != ARCHIVE_OK) {
        qz_status_t st = classify_archive_error(a, r, passphrase != NULL, err_buf, err_buf_len);
        archive_read_free(a);
        return st;
    }

    qz_reader_t *reader = (qz_reader_t *)calloc(1, sizeof(qz_reader_t));
    if (!reader) {
        archive_read_close(a);
        archive_read_free(a);
        return QZ_STATUS_ERR_INTERNAL;
    }
    reader->a = a;
    reader->next_id = 1;
    reader->has_passphrase = (passphrase != NULL && passphrase[0] != '\0');
    *out_reader = reader;
    return QZ_STATUS_OK;
}

qz_status_t qz_reader_next_entry(
    qz_reader_t *reader,
    qz_entry_info_t *out_entry,
    char *err_buf,
    size_t err_buf_len
) {
    if (!reader || !reader->a || !out_entry) return QZ_STATUS_ERR_INTERNAL;
    memset(out_entry, 0, sizeof(*out_entry));

    struct archive_entry *entry = NULL;
    int r = archive_read_next_header(reader->a, &entry);
    if (r == ARCHIVE_EOF) return QZ_STATUS_EOF;
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
        return classify_archive_error(reader->a, r, reader->has_passphrase, err_buf, err_buf_len);
    }

    /* Guard against non-archive plain files matching raw+none */
    int fmt = archive_format(reader->a);
    int flt = archive_filter_code(reader->a, 0);
    qz_format_kind_t kind = classify_format(fmt, flt);
    if (kind == QZ_FORMAT_UNKNOWN) {
        copy_err(err_buf, err_buf_len, "Unsupported or unrecognized archive format");
        return QZ_STATUS_ERR_UNSUPPORTED;
    }
    reader->is_zip = (kind == QZ_FORMAT_ZIP);

    const char *path_utf8 = archive_entry_pathname_utf8(entry);
    if (!path_utf8) {
        path_utf8 = archive_entry_pathname(entry);
    }
    if (!path_utf8) path_utf8 = "";

    out_entry->entry_id = reader->next_id++;
    out_entry->pathname = strdup(path_utf8);
    out_entry->has_size = archive_entry_size_is_set(entry) != 0;
    out_entry->size = out_entry->has_size ? archive_entry_size(entry) : 0;
    out_entry->has_mtime = archive_entry_mtime_is_set(entry) != 0;
    out_entry->mtime_sec = out_entry->has_mtime ? (int64_t)archive_entry_mtime(entry) : 0;
    out_entry->filetype = (uint32_t)archive_entry_filetype(entry);
    out_entry->is_encrypted = archive_entry_is_encrypted(entry) != 0;
    out_entry->has_hardlink = (archive_entry_hardlink(entry) != NULL);
    return QZ_STATUS_OK;
}

void qz_entry_info_dispose(qz_entry_info_t *entry) {
    if (!entry) return;
    free(entry->pathname);
    entry->pathname = NULL;
}

qz_status_t qz_reader_read_data_chunk(
    qz_reader_t *reader,
    void *buffer,
    size_t buffer_len,
    size_t *out_read_bytes,
    char *err_buf,
    size_t err_buf_len
) {
    if (!reader || !reader->a || !buffer || !out_read_bytes) return QZ_STATUS_ERR_INTERNAL;
    *out_read_bytes = 0;

    la_ssize_t n = archive_read_data(reader->a, buffer, buffer_len);
    if (n > 0) {
        *out_read_bytes = (size_t)n;
        return QZ_STATUS_OK;
    }
    if (n == 0) {
        return QZ_STATUS_EOF;
    }
    if (!reader->is_zip && archive_read_has_encrypted_entries(reader->a) == 1) {
        copy_err(err_buf, err_buf_len, "Encrypted entries are not supported for this archive format");
        return QZ_STATUS_ERR_UNSUPPORTED;
    }
    return classify_archive_error(reader->a, (int)n, reader->has_passphrase, err_buf, err_buf_len);
}

qz_status_t qz_reader_skip_data(
    qz_reader_t *reader,
    char *err_buf,
    size_t err_buf_len
) {
    if (!reader || !reader->a) return QZ_STATUS_ERR_INTERNAL;
    int r = archive_read_data_skip(reader->a);
    if (r == ARCHIVE_OK || r == ARCHIVE_WARN) return QZ_STATUS_OK;
    return classify_archive_error(reader->a, r, reader->has_passphrase, err_buf, err_buf_len);
}

void qz_reader_close(qz_reader_t *reader) {
    if (!reader) return;
    if (reader->a) {
        archive_read_close(reader->a);
        archive_read_free(reader->a);
        reader->a = NULL;
    }
    free(reader);
}

qz_status_t qz_writer_open(
    const char *output_path,
    qz_write_format_t format,
    int compression_level,
    bool zip_store_only,
    const char *passphrase,
    qz_write_encryption_t encryption,
    size_t block_size,
    qz_writer_t **out_writer,
    char *err_buf,
    size_t err_buf_len
) {
    ensure_utf8_locale();
    if (!output_path || !out_writer) return QZ_STATUS_ERR_INTERNAL;
    *out_writer = NULL;

    bool wants_encryption = (passphrase != NULL && passphrase[0] != '\0');
    if (wants_encryption && format != QZ_WRITE_FORMAT_ZIP) {
        copy_err(err_buf, err_buf_len, "Password encryption on create is supported for ZIP format only");
        return QZ_STATUS_ERR_UNSUPPORTED;
    }

    struct archive *a = archive_write_new();
    if (!a) return QZ_STATUS_ERR_INTERNAL;

    if (block_size > 0) {
        archive_write_set_bytes_per_block(a, (int)block_size);
    }
    /* Never zero-pad the final block; trailing null bytes break macOS ditto / ZIP EOCD scanning. */
    archive_write_set_bytes_in_last_block(a, 1);

    char level_str[8];
    int clamped_level = compression_level < 0 ? 0 : (compression_level > 9 ? 9 : compression_level);
    snprintf(level_str, sizeof(level_str), "%d", clamped_level);

    int r = ARCHIVE_OK;
    switch (format) {
        case QZ_WRITE_FORMAT_ZIP:
            r = archive_write_set_format_zip(a);
            if (r == ARCHIVE_OK) {
                if (zip_store_only || clamped_level == 0) {
                    r = archive_write_set_format_option(a, "zip", "compression", "store");
                } else {
                    r = archive_write_set_format_option(a, "zip", "compression", "deflate");
                    if (r == ARCHIVE_OK) {
                        r = archive_write_set_format_option(a, "zip", "compression-level", level_str);
                    }
                }
            }
            if (r == ARCHIVE_OK) {
                /* UTF-8 filenames; leave ZIP64 on automatic mode so standard <4GiB ZIPs remain maximally interoperable */
                archive_write_set_format_option(a, "zip", "hdrcharset", "UTF-8");
            }
            if (r == ARCHIVE_OK && wants_encryption) {
                const char *enc_name = (encryption == QZ_WRITE_ENCRYPTION_ZIPCRYPTO) ? "zipcrypt" : "aes256";
                r = archive_write_set_format_option(a, "zip", "encryption", enc_name);
                if (r == ARCHIVE_OK) {
                    r = archive_write_set_passphrase(a, passphrase);
                }
            }
            break;

        case QZ_WRITE_FORMAT_7ZIP:
            r = archive_write_set_format_7zip(a);
            if (r == ARCHIVE_OK) {
                r = archive_write_set_format_option(a, "7zip", "compression", "lzma2");
            }
            if (r == ARCHIVE_OK) {
                r = archive_write_set_format_option(a, "7zip", "compression-level", level_str);
            }
            break;

        case QZ_WRITE_FORMAT_TAR_GZ:
            r = archive_write_set_format_pax_restricted(a);
            if (r == ARCHIVE_OK) {
                r = archive_write_add_filter_gzip(a);
            }
            if (r == ARCHIVE_OK) {
                r = archive_write_set_filter_option(a, "gzip", "compression-level", level_str);
            }
            break;

        default:
            copy_err(err_buf, err_buf_len, "Unsupported output archive format");
            archive_write_free(a);
            return QZ_STATUS_ERR_UNSUPPORTED;
    }

    if (r != ARCHIVE_OK) {
        qz_status_t st = classify_archive_error(a, r, false, err_buf, err_buf_len);
        archive_write_free(a);
        return st;
    }

    r = archive_write_open_filename(a, output_path);
    if (r != ARCHIVE_OK) {
        qz_status_t st = classify_archive_error(a, r, false, err_buf, err_buf_len);
        archive_write_free(a);
        return st;
    }

    qz_writer_t *writer = (qz_writer_t *)calloc(1, sizeof(qz_writer_t));
    if (!writer) {
        archive_write_fail(a);
        archive_write_close(a);
        archive_write_free(a);
        return QZ_STATUS_ERR_INTERNAL;
    }
    writer->a = a;
    writer->format = format;
    writer->default_store = (format == QZ_WRITE_FORMAT_ZIP) && (zip_store_only || clamped_level == 0);
    writer->currently_store = writer->default_store;
    writer->closed = false;
    *out_writer = writer;
    return QZ_STATUS_OK;
}

qz_status_t qz_writer_write_directory(
    qz_writer_t *writer,
    const char *archive_path,
    int64_t mtime_sec,
    uint32_t mode,
    char *err_buf,
    size_t err_buf_len
) {
    if (!writer || !writer->a || !archive_path) return QZ_STATUS_ERR_INTERNAL;

    struct archive_entry *entry = archive_entry_new();
    if (!entry) return QZ_STATUS_ERR_INTERNAL;

    archive_entry_copy_pathname(entry, archive_path);
    archive_entry_set_filetype(entry, AE_IFDIR);
    archive_entry_set_perm(entry, mode ? (mode & 0777) : 0755);
    archive_entry_set_size(entry, 0);
    if (mtime_sec > 0) {
        archive_entry_set_mtime(entry, (time_t)mtime_sec, 0);
    }

    int r = archive_write_header(writer->a, entry);
    archive_entry_free(entry);

    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
        return classify_archive_error(writer->a, r, false, err_buf, err_buf_len);
    }
    return QZ_STATUS_OK;
}

qz_status_t qz_writer_write_file_from_fd(
    qz_writer_t *writer,
    const char *archive_path,
    int source_fd,
    int64_t file_size,
    int64_t mtime_sec,
    uint32_t mode,
    bool force_store_for_entry,
    void *io_buffer,
    size_t io_buffer_size,
    qz_cancel_check_fn cancel_fn,
    void *cancel_ctx,
    qz_progress_fn progress_fn,
    void *progress_ctx,
    uint64_t *out_bytes_written,
    char *err_buf,
    size_t err_buf_len
) {
    if (!writer || !writer->a || !archive_path || !io_buffer || io_buffer_size == 0) {
        return QZ_STATUS_ERR_INTERNAL;
    }
    if (out_bytes_written) *out_bytes_written = 0;

    if (writer->format == QZ_WRITE_FORMAT_ZIP && !writer->default_store) {
        bool want_store = force_store_for_entry;
        if (want_store != writer->currently_store) {
            int cr = want_store
                ? archive_write_zip_set_compression_store(writer->a)
                : archive_write_zip_set_compression_deflate(writer->a);
            if (cr != ARCHIVE_OK) {
                return classify_archive_error(writer->a, cr, false, err_buf, err_buf_len);
            }
            writer->currently_store = want_store;
        }
    }

    struct archive_entry *entry = archive_entry_new();
    if (!entry) return QZ_STATUS_ERR_INTERNAL;

    archive_entry_copy_pathname(entry, archive_path);
    archive_entry_set_filetype(entry, AE_IFREG);
    archive_entry_set_perm(entry, mode ? (mode & 0777) : 0644);
    archive_entry_set_size(entry, file_size);
    if (mtime_sec > 0) {
        archive_entry_set_mtime(entry, (time_t)mtime_sec, 0);
    }

    int r = archive_write_header(writer->a, entry);
    archive_entry_free(entry);
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
        return classify_archive_error(writer->a, r, false, err_buf, err_buf_len);
    }

    uint64_t total_written = 0;
    while (true) {
        if (cancel_fn && cancel_fn(cancel_ctx)) {
            copy_err(err_buf, err_buf_len, "Operation cancelled");
            return QZ_STATUS_ERR_CANCELLED;
        }

        ssize_t nread = read(source_fd, io_buffer, io_buffer_size);
        if (nread < 0) {
            if (errno == EINTR) continue;
            copy_err(err_buf, err_buf_len, strerror(errno));
            return QZ_STATUS_ERR_IO;
        }
        if (nread == 0) break;

        const uint8_t *ptr = (const uint8_t *)io_buffer;
        size_t rem = (size_t)nread;
        while (rem > 0) {
            if (cancel_fn && cancel_fn(cancel_ctx)) {
                copy_err(err_buf, err_buf_len, "Operation cancelled");
                return QZ_STATUS_ERR_CANCELLED;
            }
            la_ssize_t nwritten = archive_write_data(writer->a, ptr, rem);
            if (nwritten < 0) {
                return classify_archive_error(writer->a, (int)nwritten, false, err_buf, err_buf_len);
            }
            ptr += nwritten;
            rem -= (size_t)nwritten;
            total_written += (uint64_t)nwritten;
            if (progress_fn && nwritten > 0) {
                progress_fn((uint64_t)nwritten, progress_ctx);
            }
        }
    }

    if (out_bytes_written) *out_bytes_written = total_written;
    return QZ_STATUS_OK;
}

qz_status_t qz_writer_finish_and_close(
    qz_writer_t *writer,
    char *err_buf,
    size_t err_buf_len
) {
    if (!writer) return QZ_STATUS_ERR_INTERNAL;
    if (writer->closed) {
        free(writer);
        return QZ_STATUS_OK;
    }
    writer->closed = true;

    int r = archive_write_close(writer->a);
    qz_status_t st = QZ_STATUS_OK;
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
        st = classify_archive_error(writer->a, r, false, err_buf, err_buf_len);
    }
    archive_write_free(writer->a);
    writer->a = NULL;
    free(writer);
    return st;
}

void qz_writer_abort_and_close(qz_writer_t *writer) {
    if (!writer) return;
    if (!writer->closed && writer->a) {
        writer->closed = true;
        archive_write_fail(writer->a);
        archive_write_close(writer->a);
        archive_write_free(writer->a);
        writer->a = NULL;
    }
    free(writer);
}
