#!/usr/bin/env python3
"""Extract clean, non-sensitive RAR4 & RAR5 fixtures from the locked libarchive source tarball."""

import binascii
import hashlib
import pathlib
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
TARBALL = ROOT / "Vendor/src-cache/libarchive-3.8.12.tar.xz"
OUT_DIR = ROOT / "QuickZipTests/Fixtures/rar"

# Curated non-sensitive test archives from libarchive 3.8.12 test suite
SELECTED = [
    ("test_read_format_rar_multi_lzss_blocks.rar.uu", "rar4_regular_lzss.rar", "RAR4 regular-file-only multi-LZSS sample"),
    ("test_read_format_rar_compress_normal.rar.uu", "rar4_normal.rar", "RAR4 normal compression sample (contains symlink)"),
    ("test_read_format_rar_compress_best.rar.uu", "rar4_best.rar", "RAR4 best compression sample (contains symlink)"),
    ("test_read_format_rar.rar.uu", "rar4_with_symlink.rar", "RAR4 sample containing symlink (tests selective extract & symlink refusal)"),
    ("test_read_format_rar_unicode.rar.uu", "rar4_unicode.rar", "RAR4 unicode filename sample (also contains symlink)"),
    ("test_read_format_rar_encryption_data.rar.uu", "rar4_encrypted_data.rar", "RAR4 encrypted data unsupported-variant probe"),
    ("test_read_format_rar_encryption_header.rar.uu", "rar4_encrypted_headers.rar", "RAR4 encrypted headers unsupported-variant probe"),
    ("test_read_format_rar5_blake2.rar.uu", "rar5_blake2.rar", "RAR5 standard sample with BLAKE2"),
    ("test_read_format_rar5_compressed.rar.uu", "rar5_compressed.rar", "RAR5 compressed file sample"),
    ("test_read_format_rar5_solid.rar.uu", "rar5_solid.rar", "RAR5 solid archive sample"),
    ("test_read_format_rar5_encrypted.rar.uu", "rar5_encrypted.rar", "RAR5 encrypted data unsupported-variant probe"),
    ("test_read_format_rar5_encrypted_filenames.rar.uu", "rar5_encrypted_headers.rar", "RAR5 encrypted headers unsupported-variant probe"),
]


def decode_uu(raw_text: str) -> bytes:
    out = bytearray()
    in_body = False
    for line in raw_text.splitlines():
        if line.startswith("begin "):
            in_body = True
            continue
        if not in_body:
            continue
        if line.strip() == "end":
            break
        if not line or line == "`":
            continue
        out.extend(binascii.a2b_uu(line))
    return bytes(out)


def main() -> int:
    if not TARBALL.exists():
        print(f"Missing tarball: {TARBALL}", file=sys.stderr)
        return 1

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    records = []

    with tarfile.open(TARBALL, mode="r:xz") as tf:
        members = {pathlib.Path(m.name).name: m for m in tf.getmembers() if m.name.endswith(".uu")}
        for src_name, dst_name, desc in SELECTED:
            if src_name not in members:
                print(f"[warn] not found in tarball: {src_name}")
                continue
            raw_text = tf.extractfile(members[src_name]).read().decode("ascii")
            data = decode_uu(raw_text)
            dst_path = OUT_DIR / dst_name
            dst_path.write_bytes(data)
            sha = hashlib.sha256(data).hexdigest()
            records.append((dst_name, src_name, len(data), sha, desc))
            print(f"[ok] {dst_name} ({len(data)} B) <- {src_name}")

    sources_md = OUT_DIR / "SOURCES.md"
    lines = [
        "# RAR4 / RAR5 Test Fixtures",
        "",
        "Extracted deterministically from official `libarchive 3.8.12` open-source test fixtures (`libarchive/test/*.uu`).",
        "",
        "| Fixture | Upstream Source | Size (B) | SHA-256 | Purpose |",
        "| --- | --- | ---: | --- | --- |",
    ]
    for dst_name, src_name, size, sha, desc in records:
        lines.append(f"| `{dst_name}` | `libarchive-3.8.12/libarchive/test/{src_name}` | {size} | `{sha[:16]}...` | {desc} |")
    sources_md.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
