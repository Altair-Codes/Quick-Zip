# RAR4 / RAR5 Test Fixtures

Extracted deterministically from official `libarchive 3.8.12` open-source test fixtures (`libarchive/test/*.uu`).

| Fixture | Upstream Source | Size (B) | SHA-256 | Purpose |
| --- | --- | ---: | --- | --- |
| `rar4_regular_lzss.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_multi_lzss_blocks.rar.uu` | 19842 | `2325935860091493...` | RAR4 regular-file-only multi-LZSS sample |
| `rar4_normal.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_compress_normal.rar.uu` | 14617 | `7d32e2ef511d0ade...` | RAR4 normal compression sample (contains symlink) |
| `rar4_best.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_compress_best.rar.uu` | 12186 | `7005b3c6e169ae55...` | RAR4 best compression sample (contains symlink) |
| `rar4_with_symlink.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar.rar.uu` | 336 | `d421b86f6290aefa...` | RAR4 sample containing symlink (tests selective extract & symlink refusal) |
| `rar4_unicode.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_unicode.rar.uu` | 666 | `3dc3d2a8f3f6cbfe...` | RAR4 unicode filename sample (also contains symlink) |
| `rar4_encrypted_data.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_encryption_data.rar.uu` | 185 | `84ba9afcf0673aab...` | RAR4 encrypted data unsupported-variant probe |
| `rar4_encrypted_headers.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar_encryption_header.rar.uu` | 220 | `67fa99d6f1d07d6d...` | RAR4 encrypted headers unsupported-variant probe |
| `rar5_blake2.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar5_blake2.rar.uu` | 642 | `e2889c7498cb8065...` | RAR5 standard sample with BLAKE2 |
| `rar5_compressed.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar5_compressed.rar.uu` | 436 | `68f9d7e2662cd5bc...` | RAR5 compressed file sample |
| `rar5_solid.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar5_solid.rar.uu` | 1050 | `1149dda288494ab6...` | RAR5 solid archive sample |
| `rar5_encrypted.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar5_encrypted.rar.uu` | 391 | `72b69a1d5f575751...` | RAR5 encrypted data unsupported-variant probe |
| `rar5_encrypted_headers.rar` | `libarchive-3.8.12/libarchive/test/test_read_format_rar5_encrypted_filenames.rar.uu` | 718 | `b2b98004c9cbf4f2...` | RAR5 encrypted headers unsupported-variant probe |
