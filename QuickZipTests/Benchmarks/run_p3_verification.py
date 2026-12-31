#!/usr/bin/env python3
"""P3 Release candidate verification harness against the real signed sandboxed Release/Quick-zip.app."""

import json
import os
import pathlib
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP_BUNDLE = ROOT / "Release/Quick-zip.app"
APP_BIN = APP_BUNDLE / "Contents/MacOS/Quick-zip"
SANDBOX_TMP = pathlib.Path.home() / "Library/Containers/com.altair.quickzip/Data/tmp"
DOCS_DIR = ROOT / "Docs"


def parse_ps_cputime_seconds(pid: int) -> float:
    out = subprocess.check_output(["ps", "-o", "cputime=", "-p", str(pid)], text=True).strip()
    # Format: MM:SS.hh or H:MM:SS.hh
    parts = out.split(":")
    if len(parts) == 2:
        return int(parts[0]) * 60.0 + float(parts[1])
    if len(parts) == 3:
        return int(parts[0]) * 3600.0 + int(parts[1]) * 60.0 + float(parts[2])
    return 0.0


def measure_footprint_mib(pid: int) -> float:
    res = subprocess.run(["/usr/bin/footprint", "--pid", str(pid)], capture_output=True, text=True)
    # Match e.g. "phys_footprint: 39 MB" or "phys_footprint: 40128 KB"
    for line in res.stdout.splitlines():
        m = re.search(r"phys_footprint:\s*([0-9.]+)\s*(KB|MB|GB|B)", line, re.I)
        if m:
            val = float(m.group(1))
            unit = m.group(2).upper()
            if unit == "KB":
                return val / 1024.0
            if unit == "MB":
                return val
            if unit == "GB":
                return val * 1024.0
            return val / (1024.0 * 1024.0)
    return -1.0


def extract_p3_json(stdout_text: str) -> dict:
    m = re.search(r"P3_RESULT_BEGIN\s*(\{.*?\})\s*P3_RESULT_END", stdout_text, re.S)
    if not m:
        raise RuntimeError(f"Missing P3_RESULT block in output:\n{stdout_text[-1000:]}")
    return json.loads(m.group(1))


def stage_idle():
    print("[p3:idle] Launching cold Release Quick-zip.app (30s settle + undisturbed 60s CPU/footprint sampling)...", flush=True)
    proc = subprocess.Popen([str(APP_BIN)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(30)
        assert proc.poll() is None, "App exited unexpectedly during 30s settle"

        fp_start = measure_footprint_mib(proc.pid)
        # Allow 2s for footprint attach overhead to clear before starting 60s undisturbed CPU window
        time.sleep(2)
        t0 = time.monotonic()
        cpu0 = parse_ps_cputime_seconds(proc.pid)
        time.sleep(60.0)
        t1 = time.monotonic()
        cpu1 = parse_ps_cputime_seconds(proc.pid)
        fp_end = measure_footprint_mib(proc.pid)
        avg_cpu_pct = ((cpu1 - cpu0) / max(1.0, t1 - t0)) * 100.0
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()

    fp_samples = [round(x, 2) for x in (fp_start, fp_end) if x > 0]
    cold_report = {
        "settleSeconds": 30,
        "sampleSeconds": 60,
        "avgCPUPct": round(avg_cpu_pct, 4),
        "startFootprintMiB": round(fp_start, 2),
        "endFootprintMiB": round(fp_end, 2),
        "maxFootprintMiB": round(max(fp_samples), 2) if fp_samples else -1,
    }
    print(f"[p3:idle] Cold undisturbed 60s idle: avgCPU={cold_report['avgCPUPct']:.4f}%, startFP={cold_report['startFootprintMiB']} MiB, endFP={cold_report['endFootprintMiB']} MiB", flush=True)

    print("[p3:idle] Running archive open -> close -> miniaturize/restore lifecycle check...", flush=True)
    res = subprocess.run([str(APP_BIN), "--p3-driver", "idle-lifecycle"], capture_output=True, text=True, timeout=90)
    lifecycle = extract_p3_json(res.stdout)
    print(f"[p3:idle] Post-close restored idle: {lifecycle}", flush=True)

    out = {"coldIdle60s": cold_report, "postCloseRestoredIdle": lifecycle}
    (DOCS_DIR / "p3_idle_results.json").write_text(json.dumps(out, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def stage_perf(skip_7z_4g: bool = False):
    print(f"[p3:perf] Running in-app Release performance suite (include 7z 4GiB = {not skip_7z_4g})...", flush=True)
    args = [str(APP_BIN), "--p3-driver", "perf-suite"]
    if skip_7z_4g:
        args.append("--skip-7z-4g")
    res = subprocess.run(args, capture_output=True, text=True, timeout=2400)
    data = extract_p3_json(res.stdout)
    (DOCS_DIR / "p3_perf_results.json").write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print("[p3:perf] Saved Docs/p3_perf_results.json", flush=True)
    print(json.dumps(data, indent=2, ensure_ascii=False), flush=True)


def stage_hitch():
    print("[p3:hitch] Running in-process CADisplayLink frame cadence & hitch telemetry under active ZIP workload...", flush=True)
    res = subprocess.run(
        [str(APP_BIN), "--p3-driver", "ui-hitch", "--duration", "11"],
        capture_output=True,
        text=True,
        timeout=60,
    )
    app_info = extract_p3_json(res.stdout)
    dev_status = subprocess.run(["DevToolsSecurity", "-status"], capture_output=True, text=True).stdout.strip()
    report = {
        "method": "in-process NSWindow CADisplayLink frame cadence telemetry (11s continuous scroll + 2x search + NewArchiveSheet under active ZIP high compression)",
        "devToolsSecurityStatus": dev_status,
        "xctraceNote": "Developer mode is disabled on this host, so headless xctrace kdebug recording requires interactive admin authorization; CADisplayLink telemetry directly measured real AppKit/SwiftUI VSync cadence.",
        **app_info,
    }
    (DOCS_DIR / "p3_hitch_results.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[p3:hitch] Result: {json.dumps(report, ensure_ascii=False)}", flush=True)


def stage_shots(out_dir: pathlib.Path):
    print(f"[p3:shots] Rendering real Release Quick-zip.app window snapshots into {out_dir}...", flush=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    sync_rel = "p3_shots_export"
    sync_abs = SANDBOX_TMP / sync_rel
    shutil.rmtree(sync_abs, ignore_errors=True)

    subprocess.run(
        [str(APP_BIN), "--p3-driver", "screenshots", "--out-dir", sync_rel],
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    copied = []
    for name in ["live_light_glass.png", "live_dark_browse.png", "live_new_sheet.png"]:
        src = sync_abs / name
        if src.exists():
            dst = out_dir / name
            shutil.copy2(src, dst)
            copied.append(dst)
            print(f"[p3:shots] Exported {dst.name} ({dst.stat().st_size} B)", flush=True)
    shutil.rmtree(sync_abs, ignore_errors=True)
    print(f"[p3:shots] Exported {len(copied)}/3 screenshots", flush=True)


def stage_leak30(batches: int = 2, rounds: int = 30, settle_sec: int = 30):
    print(f"[p3:leak30] Running same-process 3 warmup + {batches}x{rounds} mixed rounds (settle={settle_sec}s) under /usr/bin/leaks --atExit...", flush=True)
    lk = subprocess.run(
        [
            "/usr/bin/leaks", "--atExit", "--",
            str(APP_BIN),
            "--p3-driver", "leak-30",
            "--batches", str(batches),
            "--rounds", str(rounds),
            "--settle-sec", str(settle_sec),
        ],
        capture_output=True,
        text=True,
        timeout=(batches * (rounds * 5 + settle_sec * 4) + 180),
    )
    combined = lk.stdout + "\n" + lk.stderr
    app_report = extract_p3_json(combined)
    summary_line = ""
    leaks_count = -1
    leaks_bytes = -1
    for line in combined.splitlines():
        if "total leaked bytes" in line:
            summary_line = line.strip()
            m = re.search(r":\s*(\d+)\s+leaks?\s+for\s+(\d+)\s+total leaked bytes", summary_line)
            if m:
                leaks_count = int(m.group(1))
                leaks_bytes = int(m.group(2))
    app_report["leaksAtExit"] = {
        "exitCode": lk.returncode,
        "summary": summary_line,
        "leakCount": leaks_count,
        "leakedBytes": leaks_bytes,
    }
    (DOCS_DIR / "p3_leak30_results.json").write_text(json.dumps(app_report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[p3:leak30] /usr/bin/leaks --atExit -> {summary_line}", flush=True)
    print(json.dumps(app_report, indent=2, ensure_ascii=False), flush=True)


def main() -> int:
    assert APP_BIN.exists(), f"Missing Release app binary: {APP_BIN}"
    DOCS_DIR.mkdir(parents=True, exist_ok=True)
    stage = sys.argv[1] if len(sys.argv) > 1 else "idle"
    if stage == "idle":
        stage_idle()
    elif stage == "perf":
        stage_perf(skip_7z_4g=("--skip-7z-4g" in sys.argv))
    elif stage == "hitch":
        stage_hitch()
    elif stage == "shots":
        out = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else (DOCS_DIR / "shots")
        stage_shots(out)
    elif stage == "leak30":
        stage_leak30()
    else:
        print(f"Unknown stage: {stage}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
