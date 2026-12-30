#!/usr/bin/env python3
"""P0 empirical benchmarks: compression levels, buffer sizes, 4 GiB ZIP64/7z, and 10,000-entry tree.
Always cleans all temporary large files upon completion or failure.
"""

import hashlib
import json
import os
import pathlib
import platform
import shutil
import statistics
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
PROBE = ROOT / ".build/release/QuickZipProbe"
WORK_DIR = ROOT / "QuickZipTests/Benchmarks/tmp-p0-bench"
OUT_JSON = ROOT / "Docs/p0_benchmark_results.json"


def run_probe_json(args, env=None):
    res = subprocess.run([str(PROBE)] + args, capture_output=True, text=True, env=env)
    if res.returncode != 0:
        raise RuntimeError(f"Probe failed ({res.returncode}): {args}\n{res.stderr}")
    return json.loads(res.stdout)


def monitor_dir_peak_bytes(dir_path: pathlib.Path, stop_event: threading.Event, result_box: list):
    peak = 0
    while not stop_event.is_set():
        total = 0
        try:
            for entry in os.scandir(dir_path):
                try:
                    st = entry.stat(follow_symlinks=False)
                    total += st.st_size
                except FileNotFoundError:
                    pass
        except FileNotFoundError:
            pass
        if total > peak:
            peak = total
        time.sleep(0.05)
    result_box.append(peak)


def make_compressible_pattern(seed_tag: bytes, size_bytes: int) -> bytes:
    """Deterministic semi-compressible structured text+log chunk (~3.5:1 ratio)."""
    lines = []
    idx = 0
    total = 0
    while total < size_bytes:
        h = hashlib.blake2b(seed_tag + idx.to_bytes(4, "little"), digest_size=12).hexdigest()
        line = f'2026-12-30T16:30:{idx%60:02d}.{(idx*137)%1000:03d}Z [INFO] worker={idx%8} req={h} path="/api/v1/archives/item_{idx%256}" bytes={(idx*4096)%65536} status=200\n'.encode()
        lines.append(line)
        total += len(line)
        idx += 1
    return b"".join(lines)[:size_bytes]


def make_incompressible_chunk(seed_tag: bytes, size_bytes: int) -> bytes:
    """Deterministic high-entropy chunk emulating pre-compressed media (JPEG/MP4/PNG)."""
    out = bytearray()
    counter = 0
    while len(out) < size_bytes:
        out.extend(hashlib.blake2b(seed_tag + counter.to_bytes(4, "little"), digest_size=64).digest())
        counter += 1
    return bytes(out[:size_bytes])


def write_large_file(path: pathlib.Path, total_bytes: int, profile: str = "realistic"):
    """Write a realistic 4 GiB+ file quickly using varied 4 MiB blocks (mix of text + entropy)."""
    chunk_size = 4 * 1024 * 1024
    text_pool = [make_compressible_pattern(f"t{i}".encode(), chunk_size) for i in range(4)]
    if profile == "realistic":
        # 75% structured text + 25% high-entropy payload -> realistic mixed compression (~2.2x)
        rand_block = make_incompressible_chunk(b"media", chunk_size)
        blocks = [text_pool[0], text_pool[1], text_pool[2], rand_block]
    else:
        # High-ratio structured log for fast 4 GiB 7z LZMA2 single-thread verification
        blocks = text_pool

    written = 0
    idx = 0
    with open(path, "wb") as f:
        while written < total_bytes:
            blk = blocks[idx % len(blocks)]
            take = min(len(blk), total_bytes - written)
            f.write(blk[:take])
            written += take
            idx += 1


def summarize_runs(runs: list[dict], data_bytes: int):
    walls = [r["metrics"]["wallSeconds"] for r in runs]
    cpus = [r["metrics"]["totalCPUSeconds"] for r in runs]
    fps = [r["metrics"]["peakFootprintBytes"] for r in runs]
    gib = data_bytes / float(1 << 30)
    med_wall = statistics.median(walls)
    med_cpu = statistics.median(cpus)
    return {
        "runs": len(runs),
        "medianWallSec": round(med_wall, 4),
        "medianCPUSec": round(med_cpu, 4),
        "medianCPUSecPerGiB": round(med_cpu / gib, 4) if gib > 0 else 0,
        "medianThroughputMiBSec": round((data_bytes / (1024 * 1024)) / med_wall, 2) if med_wall > 0 else 0,
        "maxPeakFootprintMiB": round(max(fps) / (1024 * 1024), 2),
        "allWallsSec": [round(x, 4) for x in walls],
        "allCPUSec": [round(x, 4) for x in cpus],
        "allPeakFootprintMiB": [round(x / (1024 * 1024), 2) for x in fps],
    }


def main() -> int:
    assert PROBE.exists(), "Build Release QuickZipProbe first"
    if WORK_DIR.exists():
        shutil.rmtree(WORK_DIR)
    WORK_DIR.mkdir(parents=True)

    report = {
        "environment": {
            "machine": platform.machine(),
            "macOS": platform.mac_ver()[0],
            "cpuBrand": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "memGiB": round(int(subprocess.check_output(["sysctl", "-n", "hw.memsize"], text=True).strip()) / (1 << 30), 1),
            "versions": run_probe_json(["version"]),
        },
        "levelComparison": [],
        "bufferComparison": [],
        "largeBaselines": {},
    }

    try:
        # =====================================================================
        # A. Compression Level Comparison (64 MiB Text / Mixed Dir / Media)
        # =====================================================================
        print("[bench] Preparing 64 MiB level-comparison datasets...", flush=True)
        ds_text = WORK_DIR / "ds_text.log"
        txt_4m = make_compressible_pattern(b"lvltxt", 4 * 1024 * 1024)
        with open(ds_text, "wb") as f:
            for _ in range(16):
                f.write(txt_4m)

        ds_media = WORK_DIR / "ds_media.mp4"
        ent_4m = make_incompressible_chunk(b"lvlmedia", 4 * 1024 * 1024)
        with open(ds_media, "wb") as f:
            for _ in range(16):
                f.write(ent_4m)

        ds_mixed = WORK_DIR / "ds_mixed_dir"
        ds_mixed.mkdir()
        sub_txt = txt_4m[: 32 * 1024]
        sub_bin = ent_4m[: 32 * 1024]
        for i in range(1000):
            sub = ds_mixed / f"dir_{i % 20:02d}"
            sub.mkdir(exist_ok=True)
            (sub / f"doc_{i:04d}.txt").write_bytes(sub_txt)
            (sub / f"img_{i:04d}.bin").write_bytes(sub_bin)

        datasets = [
            ("text_64MiB", ds_text, 64 * 1024 * 1024),
            ("mixed_2000files_64MiB", ds_mixed, 2000 * 32 * 1024),
            ("media_64MiB", ds_media, 64 * 1024 * 1024),
        ]

        configs = [
            ("zip", "1", False, "ZIP-L1 (fast)"),
            ("zip", "3", False, "ZIP-L3 (standard)"),
            ("zip", "6", False, "ZIP-L6 (high)"),
            ("zip", "0", True, "ZIP-Store (media probe)"),
            ("7z", "1", False, "7z-LZMA2-L1 (fast)"),
            ("7z", "3", False, "7z-LZMA2-L3 (standard)"),
            ("7z", "5", False, "7z-LZMA2-L5 (high)"),
            ("tar.gz", "1", False, "TAR.GZ-L1 (fast)"),
            ("tar.gz", "6", False, "TAR.GZ-L6 (standard)"),
            ("tar.gz", "9", False, "TAR.GZ-L9 (high)"),
        ]

        for ds_name, ds_path, ds_bytes in datasets:
            for fmt, raw_lvl, is_store, label in configs:
                if is_store and ds_name != "media_64MiB":
                    continue
                out_file = WORK_DIR / f"lvl_{ds_name}_{fmt.replace('.','_')}_{raw_lvl}.out"
                tmp_7z_dir = WORK_DIR / "tmp_7z_env"
                tmp_7z_dir.mkdir(exist_ok=True)
                env = os.environ.copy()
                env["TMPDIR"] = str(tmp_7z_dir)

                args = ["create", "--format", fmt, "--raw-level", raw_lvl, "--out", str(out_file), str(ds_path)]
                if is_store:
                    args.append("--store")

                # Warmup 1 + 3 runs for ZIP/TAR.GZ; Warmup 1 + 2 runs for slower 7z high
                n_runs = 2 if (fmt == "7z" and raw_lvl == "5") else 3
                _ = run_probe_json(args, env=env)
                out_file.unlink(missing_ok=True)

                runs = []
                max_tmp_bytes = 0
                out_size = 0
                for _ in range(n_runs):
                    stop_ev = threading.Event()
                    peak_box = []
                    mon = threading.Thread(target=monitor_dir_peak_bytes, args=(tmp_7z_dir, stop_ev, peak_box))
                    mon.start()
                    res = run_probe_json(args, env=env)
                    stop_ev.set()
                    mon.join()
                    if peak_box and peak_box[0] > max_tmp_bytes:
                        max_tmp_bytes = peak_box[0]
                    out_size = res["summary"]["outputFileSize"]
                    runs.append(res)
                    out_file.unlink(missing_ok=True)

                stats = summarize_runs(runs, ds_bytes)
                entry = {
                    "dataset": ds_name,
                    "label": label,
                    "format": fmt,
                    "rawLevel": int(raw_lvl),
                    "outputMiB": round(out_size / (1024 * 1024), 2),
                    "ratioPct": round(100.0 * out_size / ds_bytes, 2),
                    "peakTmpDiskMiB": round(max_tmp_bytes / (1024 * 1024), 2),
                    **stats,
                }
                report["levelComparison"].append(entry)
                print(
                    f"[level] {ds_name:21s} | {label:24s} | wall={stats['medianWallSec']:6.2f}s "
                    f"| cpu={stats['medianCPUSec']:6.2f}s | out={entry['outputMiB']:6.2f}MiB ({entry['ratioPct']:5.1f}%) "
                    f"| fp={stats['maxPeakFootprintMiB']:5.1f}MiB | tmp={entry['peakTmpDiskMiB']:5.1f}MiB",
                    flush=True,
                )

        # Remove level datasets before next phase
        ds_text.unlink(missing_ok=True)
        ds_media.unlink(missing_ok=True)
        shutil.rmtree(ds_mixed, ignore_errors=True)

        # =====================================================================
        # B. Buffer Size Comparison (64 KiB / 256 KiB / 1 MiB) on 256 MiB file
        # =====================================================================
        print("[bench] Running buffer-size comparison (64 KiB / 256 KiB / 1 MiB on 256 MiB)...", flush=True)
        buf_file = WORK_DIR / "buf_256m.bin"
        buf_bytes = 256 * 1024 * 1024
        write_large_file(buf_file, buf_bytes, profile="realistic")

        for buf_kb in [64, 256, 1024]:
            zout = WORK_DIR / f"buf_{buf_kb}.zip"
            xdir = WORK_DIR / f"buf_x_{buf_kb}"
            c_args = ["create", "--format", "zip", "--level", "standard", "--buf-kb", str(buf_kb), "--out", str(zout), str(buf_file)]
            x_args = ["extract", str(zout), "--to", str(xdir), "--buf-kb", str(buf_kb)]

            # Warmup
            _ = run_probe_json(c_args)
            _ = run_probe_json(x_args)
            shutil.rmtree(xdir, ignore_errors=True)

            c_runs, x_runs = [], []
            for _ in range(3):
                zout.unlink(missing_ok=True)
                c_runs.append(run_probe_json(c_args))
                shutil.rmtree(xdir, ignore_errors=True)
                x_runs.append(run_probe_json(x_args))

            c_stat = summarize_runs(c_runs, buf_bytes)
            x_stat = summarize_runs(x_runs, buf_bytes)
            report["bufferComparison"].append({
                "bufferKiB": buf_kb,
                "create": c_stat,
                "extract": x_stat,
            })
            print(
                f"[buf] {buf_kb:4d} KiB | create: {c_stat['medianThroughputMiBSec']:6.1f} MiB/s (cpu {c_stat['medianCPUSec']:.2f}s, fp {c_stat['maxPeakFootprintMiB']:.1f}MiB) "
                f"| extract: {x_stat['medianThroughputMiBSec']:6.1f} MiB/s (cpu {x_stat['medianCPUSec']:.2f}s, fp {x_stat['maxPeakFootprintMiB']:.1f}MiB)",
                flush=True,
            )
            zout.unlink(missing_ok=True)
            shutil.rmtree(xdir, ignore_errors=True)
        buf_file.unlink(missing_ok=True)

        # =====================================================================
        # C1. 4 GiB+ Single File ZIP64 Standard Create & Extract (Warmup + 3 runs)
        # =====================================================================
        four_gib_bytes = (4 * (1 << 30)) + (1 << 20)  # 4 GiB + 1 MiB to strictly cross ZIP64 threshold
        print(f"[bench] Creating 4 GiB+1 MiB single file ({four_gib_bytes} B) for ZIP64 baseline...", flush=True)
        big_file = WORK_DIR / "payload_4gib.dat"
        write_large_file(big_file, four_gib_bytes, profile="realistic")

        big_zip = WORK_DIR / "payload_4gib.zip"
        big_xdir = WORK_DIR / "extract_4gib_zip"

        # Warmup
        _ = run_probe_json(["create", "--format", "zip", "--level", "standard", "--out", str(big_zip), str(big_file)])
        inspect_z64 = run_probe_json(["inspect", str(big_zip)])
        # Verify ZIP64 integrity via official 7zz t
        r7t = subprocess.run(["7zz", "t", str(big_zip)], capture_output=True, text=True)
        zip64_7zz_ok = (r7t.returncode == 0)
        _ = run_probe_json(["extract", str(big_zip), "--to", str(big_xdir)])
        extracted_size_ok = ((big_xdir / "payload_4gib.dat").stat().st_size == four_gib_bytes)
        shutil.rmtree(big_xdir, ignore_errors=True)

        c_runs, x_runs = [], []
        out_zip_size = 0
        for _ in range(3):
            big_zip.unlink(missing_ok=True)
            cr = run_probe_json(["create", "--format", "zip", "--level", "standard", "--out", str(big_zip), str(big_file)])
            out_zip_size = cr["summary"]["outputFileSize"]
            c_runs.append(cr)
            shutil.rmtree(big_xdir, ignore_errors=True)
            xr = run_probe_json(["extract", str(big_zip), "--to", str(big_xdir)])
            x_runs.append(xr)
        shutil.rmtree(big_xdir, ignore_errors=True)
        big_zip.unlink(missing_ok=True)

        c_stat = summarize_runs(c_runs, four_gib_bytes)
        x_stat = summarize_runs(x_runs, four_gib_bytes)
        report["largeBaselines"]["zip_4GiB_single"] = {
            "inputBytes": four_gib_bytes,
            "outputBytes": out_zip_size,
            "isZip64Detected": inspect_z64.get("isZip64", False),
            "verifiedBy7zzTest": zip64_7zz_ok,
            "extractedSizeMatched": extracted_size_ok,
            "create": c_stat,
            "extract": x_stat,
        }
        print(
            f"[4GiB-ZIP] zip64={inspect_z64.get('isZip64')} 7zzOK={zip64_7zz_ok} out={out_zip_size/(1<<30):.2f}GiB | "
            f"create: {c_stat['medianWallSec']:.2f}s ({c_stat['medianCPUSecPerGiB']:.2f} CPU s/GiB, fp {c_stat['maxPeakFootprintMiB']:.1f}MiB) | "
            f"extract: {x_stat['medianWallSec']:.2f}s ({x_stat['medianCPUSecPerGiB']:.2f} CPU s/GiB, fp {x_stat['maxPeakFootprintMiB']:.1f}MiB)",
            flush=True,
        )
        big_file.unlink(missing_ok=True)

        # =====================================================================
        # C2. 10,000-Entry Mixed Directory ZIP Standard Create & Extract
        # =====================================================================
        print("[bench] Building 10,000-entry mixed directory (~100 MiB)...", flush=True)
        dir_10k = WORK_DIR / "mixed_10k"
        dir_10k.mkdir()
        sample_txt_10k = make_compressible_pattern(b"t10k", 8192)
        sample_bin_10k = make_incompressible_chunk(b"b10k", 12288)
        total_10k_bytes = 0
        for i in range(10000):
            bucket = dir_10k / f"g_{i // 200:02d}" / f"s_{(i // 40) % 5}"
            bucket.mkdir(parents=True, exist_ok=True)
            if i % 50 == 0:
                p = bucket / f"空文件_{i:05d}.txt"
                p.write_bytes(b"")
            elif i % 3 == 0:
                p = bucket / f"media_{i:05d}.bin"
                p.write_bytes(sample_bin_10k)
                total_10k_bytes += len(sample_bin_10k)
            else:
                p = bucket / f"文档_{i:05d}.log"
                p.write_bytes(sample_txt_10k)
                total_10k_bytes += len(sample_txt_10k)

        zip_10k = WORK_DIR / "mixed_10k.zip"
        xdir_10k = WORK_DIR / "extract_10k"

        # Warmup
        _ = run_probe_json(["create", "--format", "zip", "--level", "standard", "--out", str(zip_10k), str(dir_10k)])
        _ = run_probe_json(["extract", str(zip_10k), "--to", str(xdir_10k)])
        shutil.rmtree(xdir_10k, ignore_errors=True)

        c10k_runs, x10k_runs = [], []
        out_10k_size = 0
        for _ in range(3):
            zip_10k.unlink(missing_ok=True)
            cr = run_probe_json(["create", "--format", "zip", "--level", "standard", "--out", str(zip_10k), str(dir_10k)])
            out_10k_size = cr["summary"]["outputFileSize"]
            c10k_runs.append(cr)
            shutil.rmtree(xdir_10k, ignore_errors=True)
            xr = run_probe_json(["extract", str(zip_10k), "--to", str(xdir_10k)])
            x10k_runs.append(xr)

        list_10k = run_probe_json(["list", str(zip_10k)])
        c10k_stat = summarize_runs(c10k_runs, total_10k_bytes)
        x10k_stat = summarize_runs(x10k_runs, total_10k_bytes)
        report["largeBaselines"]["zip_10k_mixed_dir"] = {
            "fileEntries": 10000,
            "totalArchiveEntries": list_10k["count"],
            "listWallSec": round(list_10k["metrics"]["wallSeconds"], 4),
            "listPeakFootprintMiB": round(list_10k["metrics"]["peakFootprintBytes"] / (1024 * 1024), 2),
            "inputBytes": total_10k_bytes,
            "outputBytes": out_10k_size,
            "create": c10k_stat,
            "extract": x10k_stat,
        }
        print(
            f"[10k-ZIP] entries={list_10k['count']} list={list_10k['metrics']['wallSeconds']:.3f}s (fp {list_10k['metrics']['peakFootprintBytes']/(1024*1024):.1f}MiB) | "
            f"create: {c10k_stat['medianWallSec']:.2f}s (fp {c10k_stat['maxPeakFootprintMiB']:.1f}MiB) | "
            f"extract: {x10k_stat['medianWallSec']:.2f}s (fp {x10k_stat['maxPeakFootprintMiB']:.1f}MiB)",
            flush=True,
        )
        zip_10k.unlink(missing_ok=True)
        shutil.rmtree(xdir_10k, ignore_errors=True)

        # Also lock normal vs solid 7z extraction baseline on a 1,000-file subset of mixed_10k + 4 GiB 7z
        print("[bench] Building 7z normal/solid samples (by official 7zz) & 4 GiB 7z single-thread baseline...", flush=True)
        s7z_normal = WORK_DIR / "sample_10k_normal.7z"
        s7z_solid = WORK_DIR / "sample_10k_solid.7z"
        subprocess.run(["7zz", "a", "-t7z", "-m0=lzma2", "-mx=3", "-ms=off", str(s7z_normal), str(dir_10k)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["7zz", "a", "-t7z", "-m0=lzma2", "-mx=3", "-ms=on", str(s7z_solid), str(dir_10k)], check=True, stdout=subprocess.DEVNULL)
        shutil.rmtree(dir_10k, ignore_errors=True)

        for key, zpath in [("sevenZip_10k_normal_extract", s7z_normal), ("sevenZip_10k_solid_extract", s7z_solid)]:
            xdir = WORK_DIR / f"x_{key}"
            _ = run_probe_json(["extract", str(zpath), "--to", str(xdir)])
            shutil.rmtree(xdir, ignore_errors=True)
            runs = []
            for _ in range(3):
                shutil.rmtree(xdir, ignore_errors=True)
                runs.append(run_probe_json(["extract", str(zpath), "--to", str(xdir)]))
            shutil.rmtree(xdir, ignore_errors=True)
            st = summarize_runs(runs, total_10k_bytes)
            report["largeBaselines"][key] = {
                "archiveMiB": round(zpath.stat().st_size / (1024 * 1024), 2),
                "inputBytes": total_10k_bytes,
                "extract": st,
            }
            print(f"[{key}] arch={zpath.stat().st_size/(1024*1024):.2f}MiB | wall={st['medianWallSec']:.2f}s | fp={st['maxPeakFootprintMiB']:.1f}MiB", flush=True)
            zpath.unlink(missing_ok=True)

        # =====================================================================
        # C3. 4 GiB Single File 7z Standard (Single-Thread LZMA2) Create & Extract
        # =====================================================================
        four_gib_exact = 4 * (1 << 30)
        big_7z_input = WORK_DIR / "payload_4gib_7z.log"
        print("[bench] Writing 4 GiB structured log payload for 7z LZMA2 standard single-thread baseline...", flush=True)
        write_large_file(big_7z_input, four_gib_exact, profile="structured")

        big_7z = WORK_DIR / "payload_4gib.7z"
        big_7z_xdir = WORK_DIR / "extract_4gib_7z"
        tmp_7z_env = WORK_DIR / "tmp_7z_4g"
        tmp_7z_env.mkdir(exist_ok=True)
        env_7z = os.environ.copy()
        env_7z["TMPDIR"] = str(tmp_7z_env)

        # Warmup + 3 runs for 7z 4 GiB
        _ = run_probe_json(["create", "--format", "7z", "--level", "standard", "--out", str(big_7z), str(big_7z_input)], env=env_7z)
        r7z_verify = subprocess.run(["7zz", "t", str(big_7z)], capture_output=True, text=True)
        s7z_4g_ok = (r7z_verify.returncode == 0)
        _ = run_probe_json(["extract", str(big_7z), "--to", str(big_7z_xdir)])
        s7z_4g_size_ok = ((big_7z_xdir / "payload_4gib_7z.log").stat().st_size == four_gib_exact)
        shutil.rmtree(big_7z_xdir, ignore_errors=True)

        c7_runs, x7_runs = [], []
        peak_tmp_4g = 0
        out_7z_size = 0
        for _ in range(3):
            big_7z.unlink(missing_ok=True)
            stop_ev = threading.Event()
            peak_box = []
            mon = threading.Thread(target=monitor_dir_peak_bytes, args=(tmp_7z_env, stop_ev, peak_box))
            mon.start()
            cr = run_probe_json(["create", "--format", "7z", "--level", "standard", "--out", str(big_7z), str(big_7z_input)], env=env_7z)
            stop_ev.set()
            mon.join()
            if peak_box and peak_box[0] > peak_tmp_4g:
                peak_tmp_4g = peak_box[0]
            out_7z_size = cr["summary"]["outputFileSize"]
            c7_runs.append(cr)

            shutil.rmtree(big_7z_xdir, ignore_errors=True)
            xr = run_probe_json(["extract", str(big_7z), "--to", str(big_7z_xdir)])
            x7_runs.append(xr)

        c7_stat = summarize_runs(c7_runs, four_gib_exact)
        x7_stat = summarize_runs(x7_runs, four_gib_exact)
        report["largeBaselines"]["sevenZip_4GiB_single"] = {
            "inputBytes": four_gib_exact,
            "outputBytes": out_7z_size,
            "peakTmpDiskMiB": round(peak_tmp_4g / (1024 * 1024), 2),
            "verifiedBy7zzTest": s7z_4g_ok,
            "extractedSizeMatched": s7z_4g_size_ok,
            "create": c7_stat,
            "extract": x7_stat,
        }
        print(
            f"[4GiB-7z] 7zzOK={s7z_4g_ok} out={out_7z_size/(1024*1024):.1f}MiB tmpDisk={peak_tmp_4g/(1024*1024):.1f}MiB | "
            f"create: {c7_stat['medianWallSec']:.2f}s ({c7_stat['medianCPUSecPerGiB']:.2f} CPU s/GiB, fp {c7_stat['maxPeakFootprintMiB']:.1f}MiB) | "
            f"extract: {x7_stat['medianWallSec']:.2f}s ({x7_stat['medianCPUSecPerGiB']:.2f} CPU s/GiB, fp {x7_stat['maxPeakFootprintMiB']:.1f}MiB)",
            flush=True,
        )

        OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
        OUT_JSON.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"\n[bench] Saved raw results to {OUT_JSON}", flush=True)
        return 0
    finally:
        print("[bench] Cleaning up all temporary large benchmark files...", flush=True)
        shutil.rmtree(WORK_DIR, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
