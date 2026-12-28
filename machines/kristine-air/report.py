"""Report destination-specific backup state without mounting the backup."""

from __future__ import annotations

import base64
import calendar
import datetime
import http.client
import os
import plistlib
import pwd
import socket
import subprocess
import time
from typing import TypedDict

DESTINATION = "7A1439E8-B688-48F0-8C9E-A4052BC51123"
SHARE = "TimeMachineKristine"
HOST = "pushgateway.dalby.ts.net"
ACCOUNT = "kristine-air"


class Destination(TypedDict, total=False):
    DestinationID: str
    LastKnownVolumeName: str
    SnapshotDates: list[object]


class Preferences(TypedDict):
    AutoBackup: int
    Destinations: list[Destination]


def metrics(prefs: Preferences, running: bool, reachable: bool, now: int) -> dict[str, int]:
    target = next((d for d in prefs["Destinations"] if d.get("DestinationID") == DESTINATION), None)
    configured = target is not None and target.get("LastKnownVolumeName") == SHARE
    # Apple plist dates are UTC, even when plistlib returns naive datetime objects.
    dates = [
        calendar.timegm(date.utctimetuple())
        for date in (target or Destination()).get("SnapshotDates", [])
        if isinstance(date, datetime.datetime)
    ]
    latest = max(dates, default=0)
    valid = configured and 0 < latest <= now + 300
    return {
        "last_check_timestamp_seconds": now,
        "automatic_backups_enabled": int(bool(prefs["AutoBackup"])),
        "destination_configured": int(configured),
        "destination_reachable": int(reachable),
        "backup_running": int(running),
        "completion_check_success": int(valid),
        "last_success_timestamp_seconds": latest if valid else 0,
    }


def read(*args: str) -> bytes:
    return subprocess.check_output(args, timeout=15, stderr=subprocess.DEVNULL)


def reachable() -> bool:
    try:
        with socket.create_connection(("core-tjoda.local", 445), timeout=4):
            return True
    except OSError:
        return False


def collect() -> bytes:
    prefs: Preferences = plistlib.loads(
        read("/usr/bin/defaults", "export", "/Library/Preferences/com.apple.TimeMachine", "-")
    )
    status: dict[str, bool] = plistlib.loads(read("/usr/bin/tmutil", "status", "-X"))
    now = int(time.time())
    values = metrics(prefs, status["Running"], reachable(), now)
    # Only explicit, successful manual checks advance these reminders.
    for key in (
        "last_restore_test_timestamp_seconds",
        "last_verification_success_timestamp_seconds",
    ):
        try:
            stamp = int(read("/usr/bin/defaults", "read", "no.fap.timemachine", key))
        except (ValueError, subprocess.CalledProcessError):
            stamp = 0
        values[key] = stamp if 0 < stamp <= now else 0
    return "".join(f"timemachine_{key} {value}\n" for key, value in values.items()).encode()


def main() -> None:
    if pwd.getpwuid(os.getuid()).pw_name != "kristine":
        return
    try:
        password = read(
            "/usr/bin/security", "find-generic-password", "-s", HOST, "-a", ACCOUNT, "-w"
        ).rstrip(b"\n")
    except subprocess.CalledProcessError as error:
        if error.returncode == 44:  # Await Keychain enrollment.
            return
        raise
    if not password:
        raise ValueError("Empty reporting credential")
    token = base64.b64encode(ACCOUNT.encode() + b":" + password).decode()
    conn = http.client.HTTPSConnection(HOST, timeout=15)
    try:
        conn.request(
            "PUT",
            "/timemachine",
            collect(),
            {
                "Authorization": "Basic " + token,
                "Content-Type": "text/plain; version=0.0.4",
            },
        )
        result = conn.getresponse()
        if not 200 <= result.status < 300:
            raise RuntimeError(f"Report rejected ({result.status})")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
