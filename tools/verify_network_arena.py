"""Run the local two-player arena; --visual opens both clients, --manual keeps them playable."""
from __future__ import annotations
import argparse
import json
from pathlib import Path
import subprocess
import time


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True)
    parser.add_argument("--port", type=int, default=17936)
    parser.add_argument("--visual", action="store_true")
    parser.add_argument("--manual", action="store_true", help="WASD/Space/F8; Ctrl+C closes all three processes")
    args = parser.parse_args()
    if not 1024 <= args.port <= 65535:
        parser.error("port must be 1024..65535")
    root = Path(__file__).resolve().parents[1]
    output = root / ".cache" / ("network-arena-manual" if args.manual else "network-arena-visual" if args.visual else "network-arena")
    output.mkdir(parents=True, exist_ok=True)
    processes = []
    results = []
    try:
        for name, role in [("server", "server"), ("client1", "client"), ("client2", "client")]:
            path = output / f"{name}.log"
            log = path.open("w", encoding="utf-8")
            command = [args.godot, "--path", str(root)]
            if role == "server" or not (args.visual or args.manual):
                command.append("--headless")
            else:
                command += ["--resolution", "900x600", "--position", "20,80" if name == "client1" else "940,80"]
            command += ["res://scenes/network/network_arena.tscn", "--", role, str(args.port)]
            if not args.manual:
                command.append("--auto")
            try:
                proc = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
            except Exception:
                log.close()
                raise
            processes.append((name, role, proc, log, path))
            if role == "server":
                time.sleep(1.5)
        deadline = time.monotonic() + 50
        if args.manual:
            print("Manual arena running. WASD / Space / F8. Ctrl+C to close all processes.", flush=True)
        while any(proc.poll() is None for _, _, proc, _, _ in processes):
            if any(proc.poll() not in (None, 0) for _, _, proc, _, _ in processes):
                break
            if args.manual and any(proc.poll() is not None for _, _, proc, _, _ in processes):
                break
            if not args.manual and time.monotonic() >= deadline:
                break
            time.sleep(0.1)
        for name, role, proc, log, path in processes:
            timed_out = proc.poll() is None
            if timed_out:
                proc.kill()
            code = proc.wait()
            log.close()
            text = path.read_text(encoding="utf-8", errors="replace")
            errors = [line for line in text.splitlines() if "ERROR:" in line or "ARENA_FAIL" in line]
            passed = code == 0 and not timed_out and not errors and f"ARENA_PASS {role}" in text
            if role == "server":
                passed = passed and "ARENA_SERVER_REPORT" in text
            results.append({"process": name, "exit_code": code, "passed": passed, "terminated": timed_out, "errors": errors, "log": str(path)})
            print(f"{name}: {'PASS' if passed else 'FAIL'} (exit {code})")
            for line in text.splitlines():
                if line.startswith("ARENA_") or "ERROR:" in line:
                    print(line)
    except KeyboardInterrupt:
        return 0 if args.manual else 1
    finally:
        for _, _, proc, log, _ in processes:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            log.close()
    summary = {"scope": "local static-world movement/jump/collision, input validation, rollback correction and visual interpolation; no formal admission/AOI/dynamic collision/weak-network/capacity validation", "visual": args.visual, "results": results}
    (output / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 0 if len(results) == 3 and all(r["passed"] for r in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
