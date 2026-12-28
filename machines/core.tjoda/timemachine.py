# pyright: strict
"""Print the newest retained network snapshot completion, independent of client polling."""

import datetime as dt
import plistlib
import sys
import time

# The bundle is client-writable. Bound input even if it is not a regular plist.
limit = 4 * 1024 * 1024
data = sys.stdin.buffer.read(limit + 1)
if len(data) > limit:
    sys.exit("Snapshot history exceeds size limit")

history: dict[str, list[dict[str, object]]] = plistlib.loads(data, aware_datetime=True)
now = time.time()
latest = 0
for snapshot in history["Snapshots"]:
    date = snapshot.get("com.apple.backupd.SnapshotCompletionDate")
    if date is None:
        continue
    if not isinstance(date, dt.datetime) or not 0 < date.timestamp() <= now + 300:
        sys.exit("Invalid snapshot completion date")
    latest = max(latest, int(date.timestamp()))

if not latest:
    sys.exit("No completed snapshots")

print(latest)
