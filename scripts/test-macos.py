"""Run XCTest suites in isolation so a stuck AppKit test cannot hide other results."""
import os
import re
import signal
import subprocess
import sys
from pathlib import Path

env = dict(os.environ, NSUnbufferedIO="YES")
listing = subprocess.check_output(["swift", "test", "list", "--skip-build"], text=True, env=env)
names = [t for t in listing.splitlines() if t.startswith("Adby") and "/" in t]
suites = sorted({name.split("/")[0] for name in names if name.startswith("AdbyUITests.")})
if not suites or not any(name.startswith("AdbyCoreTests.") for name in names):
    sys.exit("XCTest list is incomplete")
print(f"Discovered {len(names)} tests in {len(suites)} UI suites and core/agent modules", flush=True)
failed = []
count = 0
skipped = 0
priority = ["AdbyUITests.SourceBrowserTests", "AdbyUITests.ChangesAutoRefreshTests"]
for suite in priority + ["AdbyCoreTests|AdbyAgentKitTests"] + [s for s in suites if s not in priority]:
    pattern = suite if "|" in suite else "^" + re.escape(suite) + "/"
    print("Testing", suite, flush=True)
    process = subprocess.Popen(["swift", "test", "--skip-build", "--filter", pattern],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               start_new_session=True, env=env, text=True, errors="replace")
    try:
        log, _ = process.communicate(timeout=180 if "|" in suite else 60)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        log, _ = process.communicate()
    totals = re.findall(r"Executed (\d+) tests?,", log)
    skipped += len(re.findall(r"Test Case .* skipped \(", log))
    if process.returncode or not totals:
        failed.append(suite)
        print(log[-8000:])
        details = [s for s in log.splitlines() if "error:" in s or "failed (" in s]
        if not details:
            details = [s for s in log.splitlines() if "started." in s][-1:] or [log[-400:]]
        for msg in details[:6]:
            print(f"::error::{suite} exit {process.returncode} {msg[:500]}", flush=True)
    else:
        count += int(totals[-1])
        print(f"Completed {suite}, {totals[-1]} tests", flush=True)
print(f"::notice::Passed suites executed {count} of {len(names)} discovered tests, {skipped} skipped. Failed suites {failed}")
if failed or count != len(names):
    sys.exit(1)
