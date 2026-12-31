"""Ask GitHub to send failed webhook deliveries of the Gradient App again."""

import base64
import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.request
from collections.abc import Callable
from typing import Protocol, TypedDict, cast

API = "https://api.github.com"
# GitHub refuses to redeliver anything older than three days.
WINDOW = datetime.timedelta(days=3) - datetime.timedelta(hours=1)
# A delivery the server keeps refusing is not a lost one. The waits double up to
# the longest, so all attempts together outlast an outage of many hours, and a
# push does not wait long after the end of it.
MAX_ATTEMPTS = 15
FIRST_WAIT = datetime.timedelta(minutes=5)
LONGEST_WAIT = datetime.timedelta(hours=2)


class Delivery(TypedDict):
    id: int
    guid: str
    delivered_at: str
    redelivery: bool
    status_code: int | None
    event: str
    repository_id: int


class Repository(TypedDict):
    default_branch: str


class Body(TypedDict):
    ref: str
    repository: Repository


class Request(TypedDict):
    payload: Body


class Detail(TypedDict):
    request: Request


class Call(Protocol):
    def __call__(self, url: str, method: str = "GET") -> tuple[object, str]:
        """Return the decoded response body and the Link header."""
        ...


class UnreadError(Exception):
    """GitHub did not give the body of a delivery this time."""


type Payload = Callable[[int], Body | None]


def window_start(now: datetime.datetime) -> str:
    return (now - WINDOW).strftime("%Y-%m-%dT%H:%M:%SZ")


def waits(group: list[Delivery], now: datetime.datetime) -> bool:
    """Say if it is too early for the next attempt."""
    wait = min(FIRST_WAIT * 2 ** (len(group) - 1), LONGEST_WAIT)
    return now - datetime.datetime.fromisoformat(group[-1]["delivered_at"]) < wait


def plan(deliveries: list[Delivery], payload: Payload, now: datetime.datetime) -> list[int]:
    """Return the ids to redeliver, oldest first.

    `payload` gets the body of a delivery by id, or None if that is not the body
    of a push. It raises UnreadError if it could not read it. It is one API call
    each, so it is asked only for pushes that can matter.
    """
    attempts: dict[str, list[Delivery]] = {}
    for delivery in deliveries:
        attempts.setdefault(delivery["guid"], []).append(delivery)
    for group in attempts.values():
        group.sort(key=lambda d: d["delivered_at"])
    # Without its original a delivery is older than the window. Its attempts can
    # no longer be counted, and its place among the other pushes is not known.
    groups = sorted(
        (g for g in attempts.values() if not g[0]["redelivery"]),
        key=lambda g: g[0]["delivered_at"],
    )

    result: list[int] = []
    for index, group in enumerate(groups):
        if any(200 <= (d["status_code"] or 0) < 300 for d in group):
            continue
        if len(group) >= MAX_ATTEMPTS or group[0]["delivered_at"] < window_start(now):
            continue
        if waits(group, now):
            continue
        if group[0]["event"] == "push":
            try:
                body = payload(group[0]["id"])
                if body is None or superseded(group[0], body, groups[index + 1 :], payload):
                    continue
            except UnreadError:
                # A newer push of the branch may exist. The next run asks again.
                continue
        result.append(group[-1]["id"])
    return result


def superseded(push: Delivery, body: Body, later: list[list[Delivery]], payload: Payload) -> bool:
    """Say if a newer push of the same branch exists.

    A late old push would abort the evaluation of the newer one. The default
    branch is different: there each commit needs its own evaluation. A later push
    whose body has no ref does not count, or it would hold back all others.
    """
    if body["ref"] == "refs/heads/" + body["repository"]["default_branch"]:
        return False
    return any(
        group[0]["event"] == "push"
        and group[0]["repository_id"] == push["repository_id"]
        and (payload(group[0]["id"]) or {}).get("ref") == body["ref"]
        for group in later
    )


def redeliver(deliveries: list[Delivery], call: Call, now: datetime.datetime) -> bool:
    """Redeliver what `plan` picks. Return False if a delivery had an error.

    One bad delivery must not stop the others, whatever is wrong with it.
    """
    ok = True
    bodies: dict[int, Body | UnreadError | None] = {}

    def read(delivery: int) -> Body | UnreadError | None:
        nonlocal ok
        try:
            detail, _ = call(f"{API}/app/hook/deliveries/{delivery}")
        except Exception as error:
            print(f"not read {delivery}: {error!r}", file=sys.stderr)
            ok = False
            return UnreadError(delivery)
        try:
            body = cast(Detail, detail)["request"]["payload"]
            # `plan` needs both, so miss them here.
            _ = body["ref"], body["repository"]["default_branch"]
            return body
        except Exception as error:
            print(f"no push in {delivery}: {error!r}", file=sys.stderr)
            ok = False
            return None

    def payload(delivery: int) -> Body | None:
        if delivery not in bodies:
            bodies[delivery] = read(delivery)
        body = bodies[delivery]
        if isinstance(body, UnreadError):
            raise body
        return body

    for delivery in plan(deliveries, payload, now):
        try:
            call(f"{API}/app/hook/deliveries/{delivery}/attempts", method="POST")
            print(f"redelivered {delivery}")
        except Exception as error:
            # GitHub records no attempt for a refused request, so it does not
            # count toward MAX_ATTEMPTS. Every run tries again and fails, and the
            # unit alerts, until the delivery leaves the window. Accepted.
            print(f"not redelivered {delivery}: {error!r}", file=sys.stderr)
            ok = False
    return ok


def app_token(app_id: str, key_file: str) -> str:
    def encode(raw: bytes) -> bytes:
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


def main() -> None:
    token = app_token(
        os.environ["GRADIENT_APP_ID"],
        os.path.join(os.environ["CREDENTIALS_DIRECTORY"], "app-key"),
    )

    def call(url: str, method: str = "GET") -> tuple[object, str]:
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
            body: object = json.loads(response.read() or b"null")
            return body, response.headers.get("Link", "")

    now = datetime.datetime.now(datetime.UTC)
    deliveries: list[Delivery] = []
    url = f"{API}/app/hook/deliveries?per_page=100"
    while url:
        body, link = call(url)
        page = cast(list[Delivery], body)
        deliveries += page
        if not page or page[-1]["delivered_at"] < window_start(now):
            break
        following = re.search(r'<([^>]+)>; rel="next"', link)
        url = following.group(1) if following else None

    if not redeliver(deliveries, call, now):
        sys.exit(1)


if __name__ == "__main__":
    main()
