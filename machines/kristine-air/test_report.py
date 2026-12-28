from datetime import datetime
from unittest.mock import patch

import report

target: report.Destination = {
    "DestinationID": report.DESTINATION,
    "LastKnownVolumeName": report.SHARE,
    "SnapshotDates": [datetime(2024, 1, 1), datetime(2023, 1, 1)],
}
other: report.Destination = {
    "DestinationID": "other",
    "LastKnownVolumeName": report.SHARE,
    "SnapshotDates": [datetime(2025, 1, 1)],
}
prefs: report.Preferences = {"AutoBackup": 1, "Destinations": [other, target]}
now = 1767225600
away = report.metrics(prefs, False, False, now)
assert away["last_success_timestamp_seconds"] == 1704067200
assert not away["destination_reachable"]
assert away["completion_check_success"]
assert report.metrics(prefs, True, True, now)["backup_running"]
target["SnapshotDates"] = [datetime(2030, 1, 1)]
assert not report.metrics(prefs, True, True, now)["completion_check_success"]
target["SnapshotDates"] = ["bad date"]
assert not report.metrics(prefs, False, True, now)["completion_check_success"]
prefs["Destinations"] = [other]
prefs["AutoBackup"] = 0
missing = report.metrics(prefs, False, True, now)
assert not missing["automatic_backups_enabled"]
assert not missing["destination_configured"]
assert not missing["last_success_timestamp_seconds"]

with (
    patch("report.pwd.getpwuid") as account,
    patch("report.read", return_value=b"fixture"),
    patch("report.collect", return_value=b"timemachine_backup_running 0\n"),
    patch("report.http.client.HTTPSConnection") as https,
):
    account.return_value.pw_name = "kristine"
    conn = https.return_value
    conn.getresponse.return_value.status = 200
    report.main()
    assert conn.request.call_args.args[:2] == ("PUT", "/timemachine")
    assert conn.request.call_args.args[3]["Authorization"].startswith("Basic ")
    conn.getresponse.return_value.status = 401
    try:
        report.main()
    except RuntimeError as error:
        assert "401" in str(error)
    else:
        raise AssertionError("Rejected report counted as success")
