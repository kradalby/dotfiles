"""Ask GitHub to send failed webhook deliveries of the Gradient App again."""

import base64
import datetime
import json
import os
import re
import subprocess
import time
import urllib.request

API = "https://api.github.com"
# GitHub refuses to redeliver anything older than three days.
WINDOW = datetime.timedelta(days=3) - datetime.timedelta(hours=1)
# A delivery the server keeps refusing is not a lost one.
MAX_ATTEMPTS = 10


def window_start(now):
    return (now - WINDOW).strftime("%Y-%m-%dT%H:%M:%SZ")


def plan(deliveries, payload, now):
    """Return the ids to redeliver, oldest first.

    `payload` gets the body of a delivery by id. It is one API call each, so it
    is asked only for pushes that can matter.
    """
    attempts = {}
    for delivery in deliveries:
        attempts.setdefault(delivery["guid"], []).append(delivery)
    for group in attempts.values():
        group.sort(key=lambda d: d["delivered_at"])
    groups = sorted(attempts.values(), key=lambda g: g[0]["delivered_at"])

    result = []
    for index, group in enumerate(groups):
        if any(200 <= (d["status_code"] or 0) < 300 for d in group):
            continue
        if len(group) >= MAX_ATTEMPTS or group[0]["delivered_at"] < window_start(now):
            continue
        if group[0]["event"] == "push" and superseded(
            group[0], groups[index + 1 :], payload
        ):
            continue
        result.append(group[-1]["id"])
    return result


def superseded(push, later, payload):
    """Say if a newer push of the same branch exists.

    A late old push would abort the evaluation of the newer one. The default
    branch is different: there each commit needs its own evaluation.
    """
    body = payload(push["id"])
    if body["ref"] == "refs/heads/" + body["repository"]["default_branch"]:
        return False
    return any(
        group[0]["event"] == "push"
        and group[0]["repository_id"] == push["repository_id"]
        and payload(group[0]["id"])["ref"] == body["ref"]
        for group in later
    )


def app_token(app_id, key_file):
    def encode(raw):
        return base64.urlsafe_b64encode(raw).rstrip(b"=")

    now = int(time.time())
    header = {"alg": "RS256", "typ": "JWT"}
    claims = {"iat": now - 60, "exp": now + 540, "iss": app_id}
    unsigned = b".".join(encode(json.dumps(part).encode()) for part in (header, claims))
    signature = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_file],
        input=unsigned,
        stdout=subprocess.PIPE,
        check=True,
    ).stdout
    return (unsigned + b"." + encode(signature)).decode()


def main():
    token = app_token(
        os.environ["GRADIENT_APP_ID"],
        os.path.join(os.environ["CREDENTIALS_DIRECTORY"], "app-key"),
    )

    def call(url, method="GET"):
        request = urllib.request.Request(
            url,
            method=method,
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {token}",
                "X-GitHub-Api-Version": "2022-11-28",
            },
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            body = json.loads(response.read() or b"null")
            return body, response.headers.get("Link", "")

    now = datetime.datetime.now(datetime.timezone.utc)
    deliveries = []
    url = f"{API}/app/hook/deliveries?per_page=100"
    while url:
        page, link = call(url)
        deliveries += page
        if not page or page[-1]["delivered_at"] < window_start(now):
            break
        following = re.search(r'<([^>]+)>; rel="next"', link)
        url = following.group(1) if following else None

    bodies = {}

    def payload(delivery):
        if delivery not in bodies:
            detail, _ = call(f"{API}/app/hook/deliveries/{delivery}")
            bodies[delivery] = detail["request"]["payload"]
        return bodies[delivery]

    for delivery in plan(deliveries, payload, now):
        call(f"{API}/app/hook/deliveries/{delivery}/attempts", method="POST")
        print(f"redelivered {delivery}")


if __name__ == "__main__":
    main()
