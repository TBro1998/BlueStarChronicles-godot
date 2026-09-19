"""Run the netfox local three-process smoke test; not a capacity/physics test."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import time


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, help="Godot executable path")
    parser.add_argument("--port", type=int, default=17935)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    output = project / ".cache" / "netfox-verification"
    output.mkdir(parents=True, exist_ok=True)
    processes = []
    results = []
    try:
        for name, role in [("server", "server"), ("client1", "client"), ("client2", "client")]:
            log_path = output / f"{name}.log"
            log = log_path.open("w", encoding="utf-8")
            try:
                proc = subprocess.Popen(
                    [args.godot, "--headless", "--path", str(project),
                     "res://tools/verify_netfox.tscn", "--", role, str(args.port)],
                    cwd=project, stdout=log, stderr=subprocess.STDOUT,
                )
            except Exception:
                log.close()
                raise
            processes.append((name, role, proc, log, log_path))
            if role == "server":
                time.sleep(1.5)
        for name, role, proc, log, log_path in processes:
            timed_out = False
            try:
                code = proc.wait(timeout=35)
            except subprocess.TimeoutExpired:
                timed_out = True
                proc.kill()
                code = proc.wait()
            log.close()
            text = log_path.read_text(encoding="utf-8", errors="replace")
            errors = [line for line in text.splitlines()
                      if "ERROR:" in line or "NETFOX_FAIL" in line]
            passed = code == 0 and not timed_out and not errors and f"NETFOX_PASS {role}" in text
            if role == "server":
                passed = passed and "NETFOX_SERVER_PASS" in text
            results.append({"process": name, "exit_code": code, "passed": passed,
                            "timed_out": timed_out, "errors": errors, "log": str(log_path)})
            print(f"{name}: {'PASS' if passed else 'FAIL'} (exit {code})")
            for line in text.splitlines():
                if line.startswith("NETFOX_") or "ERROR:" in line:
                    print(line)
    finally:
        for _, _, proc, log, _ in processes:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            log.close()
    summary = {"scope": "local ENet/state sync/rollback-state smoke; no input/physics/AOI/weak-network test",
               "results": results}
    (output / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 0 if len(results) == 3 and all(item["passed"] for item in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
