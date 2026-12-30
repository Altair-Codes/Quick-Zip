#!/usr/bin/env python3
"""P0 format matrix, password, legacy encoding, and decoder memlimit verification."""

import hashlib
import json
import os
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
PROBE = ROOT / ".build/release/QuickZipProbe"
FIXTURES = ROOT / "QuickZipTests/Fixtures"


def sha256_file(p: pathlib.Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def run_cmd(cmd, check=True):
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


def run_probe(args):
    res = subprocess.run([str(PROBE)] + args, capture_output=True, text=True)
    return res.returncode, res.stdout.strip(), res.stderr.strip()


def make_legacy_zip(out_path: pathlib.Path, files: list[tuple[bytes, bytes]]):
    """Build a standard PKZIP file with GPBF=0 (no UTF-8 flag, no 0x7075 extra) to emulate legacy Windows ZIP."""
    local_parts = bytearray()
    central_parts = bytearray()
    for name_bytes, content in files:
        crc = zlib.crc32(content) & 0xFFFFFFFF
        comp = zlib.compress(content)[2:-4]  # raw deflate
        offset = len(local_parts)
        # Local file header
        local_parts += struct.pack(
            "<IHHHHHIIIHH",
            0x04034B50, 20, 0, 8, 0, 0x5421, crc, len(comp), len(content), len(name_bytes), 0
        )
        local_parts += name_bytes
        local_parts += comp
        # Central directory header
        central_parts += struct.pack(
            "<IHHHHHHIIIHHHHHII",
            0x02014B50, 20, 20, 0, 8, 0, 0x5421, crc, len(comp), len(content),
            len(name_bytes), 0, 0, 0, 0, 0, offset
        )
        central_parts += name_bytes
    cd_offset = len(local_parts)
    eocd = struct.pack(
        "<IHHHHIIH",
        0x06054B50, 0, 0, len(files), len(files), len(central_parts), cd_offset, 0
    )
    out_path.write_bytes(bytes(local_parts) + bytes(central_parts) + eocd)


def main() -> int:
    assert PROBE.exists(), f"Build Release QuickZipProbe first: {PROBE}"
    results = []

    def record(case_id: str, passed: bool, detail: str):
        results.append({"case": case_id, "passed": passed, "detail": detail})
        status = "PASS" if passed else "FAIL"
        print(f"[{status}] {case_id}: {detail}")

    # Create permanent non-sensitive legacy encoding fixtures
    FIXTURES.mkdir(parents=True, exist_ok=True)
    gbk_name = "财务报表/2026年度汇总.txt"
    gbk_payload = "Quick-zip GBK 中文测试内容 2026\n".encode("utf-8")
    gbk_zip = FIXTURES / "legacy_gbk.zip"
    make_legacy_zip(gbk_zip, [(gbk_name.encode("gbk"), gbk_payload)])

    sjis_name = "資料/設計メモ.txt"
    sjis_payload = "Quick-zip Shift-JIS テスト\n".encode("utf-8")
    sjis_zip = FIXTURES / "legacy_sjis.zip"
    make_legacy_zip(sjis_zip, [(sjis_name.encode("cp932"), sjis_payload)])

    with tempfile.TemporaryDirectory(prefix="qz_p0_matrix_") as td:
        tmp = pathlib.Path(td)

        # Build rich sample tree: Chinese/Japanese/Emoji/spaces/empty file/empty dir/dotfiles + macOS metadata
        src_tree = tmp / "sample_tree"
        (src_tree / "文档 目录").mkdir(parents=True)
        (src_tree / "empty_dir").mkdir()
        (src_tree / "__MACOSX").mkdir()
        (src_tree / ".DS_Store").write_bytes(b"macos-meta-ds-store")
        (src_tree / "__MACOSX/._ghost").write_bytes(b"macos-meta-ghost")
        (src_tree / ".gitignore").write_text("*.tmp\n", encoding="utf-8")
        (src_tree / "empty.txt").write_bytes(b"")
        (src_tree / "文档 目录/说明 日本語 🚀.txt").write_text("Hello 便捷 zip! " * 200, encoding="utf-8")
        (src_tree / "binary.bin").write_bytes(os.urandom(128 * 1024))

        expected_hashes = {
            "sample_tree/.gitignore": sha256_file(src_tree / ".gitignore"),
            "sample_tree/empty.txt": sha256_file(src_tree / "empty.txt"),
            "sample_tree/文档 目录/说明 日本語 🚀.txt": sha256_file(src_tree / "文档 目录/说明 日本語 🚀.txt"),
            "sample_tree/binary.bin": sha256_file(src_tree / "binary.bin"),
        }

        # 1. ZIP create -> verify with 7zz + macOS unzip + metadata filtering
        created_zip = tmp / "created.zip"
        rc, out, err = run_probe(["create", "--format", "zip", "--level", "standard", "--out", str(created_zip), str(src_tree)])
        if rc == 0:
            # Verify with 7zz
            out_7z_un = tmp / "unzip_by_7zz"
            r7 = run_cmd(["7zz", "x", "-y", f"-o{out_7z_un}", str(created_zip)], check=False)
            # Verify with macOS ditto
            out_ditto = tmp / "unzip_by_ditto"
            rd = run_cmd(["ditto", "-x", "-k", str(created_zip), str(out_ditto)], check=False)
            ok = (r7.returncode == 0 and rd.returncode == 0)
            for rel, h in expected_hashes.items():
                ok = ok and (out_7z_un / rel).exists() and sha256_file(out_7z_un / rel) == h
                ok = ok and (out_ditto / rel).exists() and sha256_file(out_ditto / rel) == h
            # Verify empty_dir preserved, .DS_Store & __MACOSX filtered, .gitignore preserved
            ok = ok and (out_7z_un / "sample_tree/empty_dir").is_dir()
            ok = ok and not (out_7z_un / "sample_tree/.DS_Store").exists()
            ok = ok and not (out_7z_un / "sample_tree/__MACOSX").exists()
            record("ZIP_CREATE_INTEROP", ok, "Created UTF-8 ZIP verified by 7zz + macOS ditto, empty dir & .gitignore kept, .DS_Store/__MACOSX filtered")
        else:
            record("ZIP_CREATE_INTEROP", False, err)

        # 2. ZIP read from macOS ditto & 7zz (inspect + list + extract selected + extract all)
        ditto_zip = tmp / "from_ditto.zip"
        run_cmd(["ditto", "-c", "-k", "--keepParent", str(src_tree), str(ditto_zip)])
        rc_i, out_i, err_i = run_probe(["inspect", str(ditto_zip)])
        rc_l, out_l, err_l = run_probe(["list", str(ditto_zip)])
        if rc_i == 0 and rc_l == 0:
            entries = json.loads(out_l)["entries"]
            target_entry = next((e for e in entries if e["path"].endswith("binary.bin")), None)
            sel_dir = tmp / "sel_zip"
            rc_s, _, err_s = run_probe(["extract", str(ditto_zip), "--to", str(sel_dir), "--ids", str(target_entry["id"])])
            all_dir = tmp / "all_zip"
            rc_a, _, err_a = run_probe(["extract", str(ditto_zip), "--to", str(all_dir)])
            ok = (
                rc_s == 0 and rc_a == 0
                and sha256_file(sel_dir / target_entry["path"]) == expected_hashes["sample_tree/binary.bin"]
                and sha256_file(all_dir / "sample_tree/文档 目录/说明 日本語 🚀.txt") == expected_hashes["sample_tree/文档 目录/说明 日本語 🚀.txt"]
            )
            record("ZIP_READ_SELECTED_AND_ALL", ok, f"entries={len(entries)}, selected+all SHA-256 matched")
        else:
            record("ZIP_READ_SELECTED_AND_ALL", False, f"{err_i} {err_l}")

        # 3. ZIP passwords: ZipCrypto, WinZip AES-128, WinZip AES-256
        pw_src = tmp / "secret_doc.txt"
        pw_src.write_text("Confidential payload for password interop verification 12345!\n" * 50, encoding="utf-8")
        pw_hash = sha256_file(pw_src)
        pw = "QuickZip#2026!"

        for label, mem_flag, expected_enc in [
            ("ZIP_PWD_ZIPCRYPTO", "ZipCrypto", "zipCrypto"),
            ("ZIP_PWD_AES128", "AES128", "winZipAES128"),
            ("ZIP_PWD_AES256", "AES256", "winZipAES256"),
        ]:
            enc_zip = tmp / f"{label.lower()}.zip"
            run_cmd(["7zz", "a", "-tzip", f"-mem={mem_flag}", f"-p{pw}", str(enc_zip), str(pw_src)])
            rc_i, out_i, err_i = run_probe(["inspect", str(enc_zip)])
            info = json.loads(out_i) if rc_i == 0 else {}
            rc_nopw, _, err_nopw = run_probe(["extract", str(enc_zip), "--to", str(tmp / f"out_{label}_nopw")])
            rc_badpw, _, err_badpw = run_probe(["extract", str(enc_zip), "--to", str(tmp / f"out_{label}_bad"), "--password", "WrongPass999"])
            ok_dir = tmp / f"out_{label}_ok"
            rc_okpw, _, err_okpw = run_probe(["extract", str(enc_zip), "--to", str(ok_dir), "--password", pw])

            hash_ok = (rc_okpw == 0 and (ok_dir / "secret_doc.txt").exists() and sha256_file(ok_dir / "secret_doc.txt") == pw_hash)
            passed = (
                rc_i == 0
                and info.get("encryption") == expected_enc
                and info.get("hasEncryptedEntries") is True
                and rc_nopw != 0 and "PasswordRequired" in err_nopw
                and rc_badpw != 0 and ("PasswordIncorrectOrCorrupt" in err_badpw or "CorruptedArchive" in err_badpw)
                and hash_ok
            )
            record(label, passed, f"enc={info.get('encryption')}, noPw={err_nopw[:45]}, badPw={err_badpw[:55]}, okHash={hash_ok}")

        # 4. Legacy non-UTF8 ZIP (GBK & Shift-JIS)
        for label, zpath, enc_opt, expected_rel, expected_bytes in [
            ("ZIP_LEGACY_GBK", gbk_zip, "gbk", gbk_name, gbk_payload),
            ("ZIP_LEGACY_SJIS", sjis_zip, "shiftJIS", sjis_name, sjis_payload),
        ]:
            rc_i, out_i, _ = run_probe(["inspect", str(zpath)])
            info = json.loads(out_i) if rc_i == 0 else {}
            rc_l, out_l, err_l = run_probe(["list", str(zpath), "--encoding", enc_opt])
            entries = json.loads(out_l)["entries"] if rc_l == 0 else []
            out_dir = tmp / f"out_{label}"
            rc_x, _, err_x = run_probe(["extract", str(zpath), "--to", str(out_dir), "--encoding", enc_opt])
            extracted_file = out_dir / expected_rel
            ok = (
                info.get("hasLegacyNonUTF8Names") is True
                and len(entries) == 1 and entries[0]["path"] == expected_rel
                and rc_x == 0 and extracted_file.exists() and extracted_file.read_bytes() == expected_bytes
            )
            record(label, ok, f"detectedLegacy={info.get('hasLegacyNonUTF8Names')}, decodedPath={entries[0]['path'] if entries else 'N/A'}")

        # 5. 7z: create -> 7zz verify; read normal + solid 7z created by 7zz; encrypted 7z rejection
        created_7z = tmp / "created.7z"
        rc_c7, _, err_c7 = run_probe(["create", "--format", "7z", "--level", "standard", "--out", str(created_7z), str(src_tree)])
        if rc_c7 == 0:
            out_7z_chk = tmp / "un7z_by_7zz"
            r7t = run_cmd(["7zz", "t", str(created_7z)], check=False)
            r7x = run_cmd(["7zz", "x", "-y", f"-o{out_7z_chk}", str(created_7z)], check=False)
            ok = (r7t.returncode == 0 and r7x.returncode == 0)
            for rel, h in expected_hashes.items():
                ok = ok and (out_7z_chk / rel).exists() and sha256_file(out_7z_chk / rel) == h
            record("7Z_CREATE_INTEROP", ok, "Created LZMA2 7z verified by official 7zz t & x, SHA-256 matched")
        else:
            record("7Z_CREATE_INTEROP", False, err_c7)

        for label, solid_flag in [("7Z_READ_NORMAL_LZMA2", "-ms=off"), ("7Z_READ_SOLID_LZMA2", "-ms=on")]:
            s7z = tmp / f"{label.lower()}.7z"
            run_cmd(["7zz", "a", "-t7z", "-m0=lzma2", "-mx=5", solid_flag, str(s7z), str(src_tree)])
            rc_l, out_l, err_l = run_probe(["list", str(s7z)])
            entries = json.loads(out_l)["entries"] if rc_l == 0 else []
            bin_entry = next((e for e in entries if e["path"].endswith("binary.bin")), None)
            sel_out = tmp / f"out_{label}_sel"
            all_out = tmp / f"out_{label}_all"
            rc_s, _, err_s = run_probe(["extract", str(s7z), "--to", str(sel_out), "--ids", str(bin_entry["id"])])
            rc_a, _, err_a = run_probe(["extract", str(s7z), "--to", str(all_out)])
            ok = (
                rc_s == 0 and rc_a == 0
                and sha256_file(sel_out / bin_entry["path"]) == expected_hashes["sample_tree/binary.bin"]
                and sha256_file(all_out / "sample_tree/文档 目录/说明 日本語 🚀.txt") == expected_hashes["sample_tree/文档 目录/说明 日本語 🚀.txt"]
            )
            record(label, ok, f"entries={len(entries)}, selected+all SHA-256 matched ({solid_flag})")

        # Encrypted 7z data & encrypted headers
        enc_7z_data = tmp / "enc_data.7z"
        run_cmd(["7zz", "a", "-t7z", "-pSecret123", str(enc_7z_data), str(pw_src)])
        rc_i1, out_i1, err_i1 = run_probe(["inspect", str(enc_7z_data)])
        rc_x1, _, err_x1 = run_probe(["extract", str(enc_7z_data), "--to", str(tmp / "out_enc7z_1")])
        enc_7z_hdr = tmp / "enc_hdr.7z"
        run_cmd(["7zz", "a", "-t7z", "-pSecret123", "-mhe=on", str(enc_7z_hdr), str(pw_src)])
        rc_i2, out_i2, err_i2 = run_probe(["inspect", str(enc_7z_hdr)])
        i1 = json.loads(out_i1) if rc_i1 == 0 else {}
        i2 = json.loads(out_i2) if rc_i2 == 0 else {}
        record(
            "7Z_ENCRYPTED_REJECTED_CLEANLY",
            (rc_x1 != 0 and i1.get("hasEncryptedEntries") is True and i2.get("hasEncryptedHeaders") is True),
            f"dataEnc={i1.get('encryption')}, hdrEnc={i2.get('hasEncryptedHeaders')}, extractErr={err_x1[:60]}"
        )

        # 6. 7z & XZ decoder memory budget enforcement BEFORE allocation
        # Use a large highly-compressible payload so 7zz actually writes the requested 256m / 64m dictionary!
        mem_payload_small = tmp / "mem_input_small.bin"
        mem_payload_small.write_bytes(b"QuickZipMemSmallPattern0123456789ABCDEF\n" * 50000)  # ~2 MB
        mem_small_hash = sha256_file(mem_payload_small)

        mem_payload_big = tmp / "mem_input_big.bin"
        block_1m = (b"QuickZipHighCompressBlock-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ\n" * 18000)[: (1 << 20)]
        assert len(block_1m) == (1 << 20)
        with open(mem_payload_big, "wb") as f:
            for _ in range(260):  # Exact 260 MiB -> forces 7zz to emit true 256 MiB LZMA2 dictionary
                f.write(block_1m)
        mem_big_size = mem_payload_big.stat().st_size

        small_dict_7z = tmp / "dict_16m.7z"
        big_dict_7z = tmp / "dict_256m.7z"
        run_cmd(["7zz", "a", "-t7z", "-m0=lzma2:d=16m", "-mx=1", str(small_dict_7z), str(mem_payload_small)])
        run_cmd(["7zz", "a", "-t7z", "-m0=lzma2:d=256m", "-mx=1", str(big_dict_7z), str(mem_payload_big)])
        slt_out = run_cmd(["7zz", "l", "-slt", str(big_dict_7z)]).stdout
        assert "LZMA2:256m" in slt_out or "LZMA2:28" in slt_out, f"Unexpected 7z dict method:\n{slt_out}"

        rc_small, out_small, err_small = run_probe(["extract", str(small_dict_7z), "--to", str(tmp / "out_d16"), "--memlimit-mb", "128"])
        rc_big_deny, _, err_big_deny = run_probe(["extract", str(big_dict_7z), "--to", str(tmp / "out_d256_deny"), "--memlimit-mb", "128", "--discard"])
        rc_big_allow, out_big_allow, err_big_allow = run_probe(["extract", str(big_dict_7z), "--to", str(tmp / "out_d256_ok"), "--memlimit-mb", "320", "--discard"])

        # Measure rejected footprint accurately via /usr/bin/time -l to prove pre-allocation rejection
        deny_time = subprocess.run(
            ["/usr/bin/time", "-l", str(PROBE), "extract", str(big_dict_7z), "--to", str(tmp / "out_d256_deny2"), "--memlimit-mb", "128", "--discard"],
            capture_output=True, text=True
        )
        deny_peak_mb = -1.0
        for line in deny_time.stderr.splitlines():
            if "peak memory footprint" in line:
                deny_peak_mb = int(line.strip().split()[0]) / (1024 * 1024)

        allow_fp_mb = json.loads(out_big_allow)["metrics"]["peakFootprintBytes"] / (1024 * 1024) if rc_big_allow == 0 else -1
        allow_bytes = json.loads(out_big_allow)["summary"]["totalBytesWritten"] if rc_big_allow == 0 else 0
        ok_mem_7z = (
            rc_small == 0 and sha256_file(tmp / "out_d16/mem_input_small.bin") == mem_small_hash
            and rc_big_deny != 0 and "MemoryBudgetExceeded" in err_big_deny
            and 0 < deny_peak_mb < 32.0
            and rc_big_allow == 0 and allow_bytes == mem_big_size
        )
        record(
            "7Z_MEMLIMIT_PREALLOC_GUARD",
            ok_mem_7z,
            f"d=16m@128M:OK, d=256m@128M:REJECTED(peak={deny_peak_mb:.1f} MiB, err={err_big_deny[:55]}), d=256m@320M:OK(peak={allow_fp_mb:.1f} MiB, 260 MiB decoded)"
        )

        # XZ filter memlimit check: create true 64 MiB dict xz stream using Python lzma
        import lzma as pylzma
        big_xz = tmp / "mem_input_small.bin.xz"
        xz_filters = [{"id": pylzma.FILTER_LZMA2, "dict_size": 64 * 1024 * 1024, "preset": 1}]
        with open(big_xz, "wb") as f:
            f.write(pylzma.compress(mem_payload_small.read_bytes(), format=pylzma.FORMAT_XZ, filters=xz_filters))
        rc_xz_deny, _, err_xz_deny = run_probe(["extract", str(big_xz), "--to", str(tmp / "out_xz_deny"), "--memlimit-mb", "16"])
        rc_xz_ok, _, err_xz_ok = run_probe(["extract", str(big_xz), "--to", str(tmp / "out_xz_ok"), "--memlimit-mb", "128"])
        ok_xz_mem = (
            rc_xz_deny != 0 and "MemoryBudgetExceeded" in err_xz_deny
            and rc_xz_ok == 0 and sha256_file(tmp / "out_xz_ok/mem_input_small.bin") == mem_small_hash
        )
        record("XZ_MEMLIMIT_PREALLOC_GUARD", ok_xz_mem, f"xz d=64m@16M:REJECTED({err_xz_deny[:55]}), @128M:OK")

        # 7. RAR4 & RAR5 fixtures (from official libarchive 3.8.12 test suite)
        rar_dir = FIXTURES / "rar"
        for rar_name, expect_fmt, mode in [
            ("rar4_regular_lzss.rar", "rar4", "full"),
            ("rar4_normal.rar", "rar4", "symlink_guard_and_selective"),
            ("rar4_best.rar", "rar4", "symlink_guard_and_selective"),
            ("rar4_with_symlink.rar", "rar4", "symlink_guard_and_selective"),
            ("rar4_unicode.rar", "rar4", "unicode_list_and_selective"),
            ("rar4_encrypted_data.rar", "rar4", "encrypted_reject"),
            ("rar4_encrypted_headers.rar", "rar4", "encrypted_reject"),
            ("rar5_blake2.rar", "rar5", "full"),
            ("rar5_compressed.rar", "rar5", "full"),
            ("rar5_solid.rar", "rar5", "full"),
            ("rar5_encrypted.rar", "rar5", "encrypted_reject"),
            ("rar5_encrypted_headers.rar", "rar5", "encrypted_reject"),
        ]:
            rf = rar_dir / rar_name
            rc_i, out_i, err_i = run_probe(["inspect", str(rf)])
            info = json.loads(out_i) if rc_i == 0 else {}
            if mode == "full":
                rc_l, out_l, err_l = run_probe(["list", str(rf)])
                entries = json.loads(out_l)["entries"] if rc_l == 0 else []
                rc_x, out_x, err_x = run_probe(["extract", str(rf), "--to", str(tmp / f"out_{rar_name}")])
                ok = (rc_i == 0 and info.get("format") == expect_fmt and rc_l == 0 and len(entries) > 0 and rc_x == 0)
                record(f"RAR_{rar_name}", ok, f"fmt={info.get('format')}, entries={len(entries)}, extract=OK")
            elif mode in ("symlink_guard_and_selective", "unicode_list_and_selective"):
                rc_l, out_l, err_l = run_probe(["list", str(rf)])
                entries = json.loads(out_l)["entries"] if rc_l == 0 else []
                # Full extract must refuse symlink; selective extract of regular files must succeed
                rc_all, _, err_all = run_probe(["extract", str(rf), "--to", str(tmp / f"out_{rar_name}_all")])
                reg_ids = [str(e["id"]) for e in entries if e["kind"] == "file"]
                rc_sel, _, err_sel = run_probe(["extract", str(rf), "--to", str(tmp / f"out_{rar_name}_sel"), "--ids", ",".join(reg_ids)])
                non_empty_paths = all(bool(e["path"]) for e in entries)
                ok = (
                    rc_i == 0 and info.get("format") == expect_fmt
                    and non_empty_paths
                    and rc_all != 0 and "UnsafeEntry" in err_all
                    and rc_sel == 0
                )
                record(f"RAR_{rar_name}", ok, f"fmt={info.get('format')}, entries={len(entries)}, allPathsDecoded={non_empty_paths}, symlinkBlocked=True, selectiveOK={rc_sel == 0}")
            else:
                rc_x, _, err_x = run_probe(["extract", str(rf), "--to", str(tmp / f"out_{rar_name}")])
                ok = (info.get("format") == expect_fmt and info.get("hasEncryptedEntries") is True and rc_x != 0 and "UnsupportedFormat" in err_x)
                record(f"RAR_{rar_name}", ok, f"fmt={info.get('format')}, encrypted={info.get('hasEncryptedEntries')}, err={err_x[:55]}")

        # 8. TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2 & single-file GZ / XZ / BZ2
        created_tgz = tmp / "created.tar.gz"
        rc_ctgz, _, err_ctgz = run_probe(["create", "--format", "tar.gz", "--level", "standard", "--out", str(created_tgz), str(src_tree)])
        out_bsdtar = tmp / "untgz_by_bsdtar"
        out_bsdtar.mkdir()
        r_bt = run_cmd(["bsdtar", "-xzf", str(created_tgz), "-C", str(out_bsdtar)], check=False)
        ok_tgz_create = (rc_ctgz == 0 and r_bt.returncode == 0 and all(sha256_file(out_bsdtar / rel) == h for rel, h in expected_hashes.items()))
        record("TAR_GZ_CREATE_INTEROP", ok_tgz_create, "Created TAR.GZ verified by macOS bsdtar -xzf, SHA-256 matched")

        for label, ext, flag, expect_fmt in [
            ("TAR_PLAIN", "test.tar", "-cf", "tar"),
            ("TAR_GZ", "test.tar.gz", "-czf", "tar.gz"),
            ("TAR_TGZ", "test.tgz", "-czf", "tar.gz"),
            ("TAR_XZ", "test.tar.xz", "-cJf", "tar.xz"),
            ("TAR_BZ2", "test.tar.bz2", "-cjf", "tar.bz2"),
        ]:
            tf = tmp / ext
            run_cmd(["bsdtar", flag, str(tf), "-C", str(tmp), "sample_tree"])
            rc_i, out_i, _ = run_probe(["inspect", str(tf)])
            info = json.loads(out_i) if rc_i == 0 else {}
            rc_x, _, err_x = run_probe(["extract", str(tf), "--to", str(tmp / f"out_{label}")])
            ok = (
                rc_i == 0 and info.get("format") == expect_fmt and rc_x == 0
                and sha256_file(tmp / f"out_{label}/sample_tree/binary.bin") == expected_hashes["sample_tree/binary.bin"]
            )
            record(label, ok, f"fmt={info.get('format')}, extract=OK")

        # Single file GZ / XZ / BZ2
        single_src = tmp / "report.log"
        single_src.write_text("Line 1: Quick-zip single stream test\n" * 1000, encoding="utf-8")
        single_hash = sha256_file(single_src)
        for label, suffix, expect_fmt in [
            ("SINGLE_GZ", ".gz", "gz"),
            ("SINGLE_XZ", ".xz", "xz"),
            ("SINGLE_BZ2", ".bz2", "bz2"),
        ]:
            sf = tmp / f"report.log{suffix}"
            if suffix == ".gz":
                with open(single_src, "rb") as fin, open(sf, "wb") as fout:
                    subprocess.run(["gzip", "-c"], stdin=fin, stdout=fout, check=True)
            elif suffix == ".xz":
                sf.write_bytes(pylzma.compress(single_src.read_bytes(), format=pylzma.FORMAT_XZ))
            else:
                with open(single_src, "rb") as fin, open(sf, "wb") as fout:
                    subprocess.run(["bzip2", "-c"], stdin=fin, stdout=fout, check=True)
            rc_i, out_i, _ = run_probe(["inspect", str(sf)])
            info = json.loads(out_i) if rc_i == 0 else {}
            out_dir = tmp / f"out_{label}"
            rc_x, _, err_x = run_probe(["extract", str(sf), "--to", str(out_dir)])
            out_file = out_dir / "report.log"
            ok = (
                rc_i == 0 and info.get("format") == expect_fmt and info.get("isSingleFileStream") is True
                and info.get("suggestedSingleFileName") == "report.log"
                and rc_x == 0 and out_file.exists() and sha256_file(out_file) == single_hash
            )
            record(label, ok, f"fmt={info.get('format')}, suggested={info.get('suggestedSingleFileName')}, shaOK={ok}")

        # 9. Content vs extension mismatch & plain non-archive rejection
        disguised_7z = tmp / "actually_7z.zip"
        shutil.copy2(created_7z, disguised_7z)
        rc_m1, out_m1, _ = run_probe(["inspect", str(disguised_7z)])
        m1 = json.loads(out_m1) if rc_m1 == 0 else {}

        fake_zip = tmp / "plain_text.zip"
        fake_zip.write_text("This is definitely NOT an archive, just plain UTF-8 text.\n", encoding="utf-8")
        rc_m2, _, err_m2 = run_probe(["inspect", str(fake_zip)])
        record(
            "CONTENT_DETECTION_MISMATCH_AND_PLAIN_REJECT",
            (rc_m1 == 0 and m1.get("format") == "7z" and rc_m2 != 0 and "UnsupportedFormat" in err_m2),
            f"7z-named-.zip -> {m1.get('format')}, plain-text-.zip -> rejected({err_m2[:45]})"
        )

    passed_cnt = sum(1 for r in results if r["passed"])
    total_cnt = len(results)
    print(f"\n=== P0 MATRIX SUMMARY: {passed_cnt}/{total_cnt} PASSED ===")
    out_json = ROOT / "Docs/p0_matrix_results.json"
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(results, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return 0 if passed_cnt == total_cnt else 1


if __name__ == "__main__":
    raise SystemExit(main())
