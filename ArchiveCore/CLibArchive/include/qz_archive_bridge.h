#ifndef QZ_ARCHIVE_BRIDGE_H
#define QZ_ARCHIVE_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Decoder memory budget hooks compiled into vendored libarchive 3.8.12 */
uint64_t quickzip_get_decoder_memlimit(void);
void quickzip_set_decoder_memlimit(uint64_t limit_bytes);

typedef enum {
    QZ_FORMAT_UNKNOWN = 0,
    QZ_FORMAT_ZIP = 1,
    QZ_FORMAT_7ZIP = 2,
    QZ_FORMAT_RAR4 = 3,
    QZ_FORMAT_RAR5 = 4,
    QZ_FORMAT_TAR = 5,
    QZ_FORMAT_TAR_GZ = 6,
    QZ_FORMAT_TAR_XZ = 7,
    QZ_FORMAT_TAR_BZ2 = 8,
    QZ_FORMAT_SINGLE_GZ = 9,
    QZ_FORMAT_SINGLE_XZ = 10,
    QZ_FORMAT_SINGLE_BZ2 = 11
} qz_format_kind_t;

typedef enum {
    QZ_ENCRYPTION_NONE = 0,
    QZ_ENCRYPTION_ZIPCRYPTO = 1,
    QZ_ENCRYPTION_WINZIP_AES128 = 2,
    QZ_ENCRYPTION_WINZIP_AES192 = 3,
    QZ_ENCRYPTION_WINZIP_AES256 = 4,
    QZ_ENCRYPTION_UNSUPPORTED = 5,
    QZ_ENCRYPTION_UNKNOWN = 6
} qz_encryption_kind_t;

typedef enum {
    QZ_WRITE_FORMAT_ZIP = 1,
    QZ_WRITE_FORMAT_7ZIP = 2,
    QZ_WRITE_FORMAT_TAR_GZ = 3
} qz_write_format_t;

typedef enum {
    QZ_WRITE_ENCRYPTION_NONE = 0,
    QZ_WRITE_ENCRYPTION_ZIPCRYPTO = 1,
    QZ_WRITE_ENCRYPTION_AES256 = 2
} qz_write_encryption_t;

typedef enum {
    QZ_STATUS_OK = 0,
    QZ_STATUS_EOF = 1,
    QZ_STATUS_ERR_OPEN = -1,
    QZ_STATUS_ERR_UNSUPPORTED = -2,
    QZ_STATUS_ERR_PASSWORD_REQUIRED = -3,
    QZ_STATUS_ERR_PASSWORD_OR_CORRUPT = -4,
    QZ_STATUS_ERR_MEMORY_LIMIT = -5,
    QZ_STATUS_ERR_CORRUPT = -6,
    QZ_STATUS_ERR_CANCELLED = -7,
    QZ_STATUS_ERR_IO = -8,
    QZ_STATUS_ERR_INTERNAL = -9,
    QZ_STATUS_ERR_CHECKSUM = -10
} qz_status_t;

typedef struct {
    qz_format_kind_t format;
    qz_encryption_kind_t encryption;
    bool is_single_file_stream;
    bool has_encrypted_entries;
    bool has_encrypted_headers;
    bool has_legacy_non_utf8_names;
    bool is_zip64;
    char format_name[64];
    char filter_name[64];
    char error_message[256];
} qz_inspect_info_t;

typedef struct {
    uint64_t entry_id;
    char *pathname;
    int64_t size;
    bool has_size;
    int64_t mtime_sec;
    bool has_mtime;
    uint32_t filetype; /* POSIX S_IFMT bits: S_IFREG, S_IFDIR, S_IFLNK, ... */
    bool is_encrypted;
    bool has_hardlink;
} qz_entry_info_t;

typedef struct qz_reader qz_reader_t;
typedef struct qz_writer qz_writer_t;

typedef bool (*qz_cancel_check_fn)(void *ctx);
typedef void (*qz_progress_fn)(uint64_t delta_bytes, void *ctx);

const char *qz_libarchive_version(void);
const char *qz_liblzma_version(void);

/* Lightweight ZIP central directory metadata probe (non-UTF8 & encryption detection). */
typedef struct {
    bool is_zip;
    bool is_zip64;
    bool has_encrypted_entries;
    bool has_legacy_non_utf8_names;
    qz_encryption_kind_t encryption;
    uint64_t cd_entry_count;
} qz_zip_cd_probe_t;

bool qz_probe_zip_central_directory(const char *path, qz_zip_cd_probe_t *out_probe);

/* High-level inspect */
qz_status_t qz_inspect_file(const char *path, uint64_t memlimit_bytes, qz_inspect_info_t *out_info);

/* Streaming Reader */
qz_status_t qz_reader_open(
    const char *path,
    const char *hdrcharset,      /* NULL or e.g. "GBK", "CP437", "SHIFT_JIS", "UTF-8" */
    const char *passphrase,      /* NULL if none */
    uint64_t memlimit_bytes,
    size_t block_size,
    qz_reader_t **out_reader,
    char *err_buf,
    size_t err_buf_len
);

qz_status_t qz_reader_next_entry(
    qz_reader_t *reader,
    qz_entry_info_t *out_entry,
    char *err_buf,
    size_t err_buf_len
);

void qz_entry_info_dispose(qz_entry_info_t *entry);

/* Reads next chunk of current entry data into caller buffer; sets out_read_bytes = 0 on EOF. */
qz_status_t qz_reader_read_data_chunk(
    qz_reader_t *reader,
    void *buffer,
    size_t buffer_len,
    size_t *out_read_bytes,
    char *err_buf,
    size_t err_buf_len
);

qz_status_t qz_reader_skip_data(
    qz_reader_t *reader,
    char *err_buf,
    size_t err_buf_len
);

void qz_reader_close(qz_reader_t *reader);

/* Streaming Writer */
qz_status_t qz_writer_open(
    const char *output_path,
    qz_write_format_t format,
    int compression_level,   /* 0..9 */
    bool zip_store_only,     /* For ZIP: use store instead of deflate for current archive if true */
    const char *passphrase,  /* NULL or empty for unencrypted; ZIP supports ZipCrypto / AES-256 */
    qz_write_encryption_t encryption,
    size_t block_size,
    qz_writer_t **out_writer,
    char *err_buf,
    size_t err_buf_len
);

qz_status_t qz_writer_write_directory(
    qz_writer_t *writer,
    const char *archive_path,
    int64_t mtime_sec,
    uint32_t mode,
    char *err_buf,
    size_t err_buf_len
);

qz_status_t qz_writer_write_file_from_fd(
    qz_writer_t *writer,
    const char *archive_path,
    int source_fd,
    int64_t file_size,
    int64_t mtime_sec,
    uint32_t mode,
    bool force_store_for_entry, /* ZIP only: per-entry store override for pre-compressed media in fast mode */
    void *io_buffer,
    size_t io_buffer_size,
    qz_cancel_check_fn cancel_fn,
    void *cancel_ctx,
    qz_progress_fn progress_fn,
    void *progress_ctx,
    uint64_t *out_bytes_written,
    char *err_buf,
    size_t err_buf_len
);

qz_status_t qz_writer_finish_and_close(
    qz_writer_t *writer,
    char *err_buf,
    size_t err_buf_len
);

void qz_writer_abort_and_close(qz_writer_t *writer);

#ifdef __cplusplus
}
#endif

#endif /* QZ_ARCHIVE_BRIDGE_H */
