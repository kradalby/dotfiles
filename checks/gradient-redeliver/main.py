import base64
import datetime
import json
import subprocess
import unittest
from collections.abc import Callable
from typing import NoReturn

from gradient_redeliver import MAX_ATTEMPTS, Body, Delivery, app_token, plan, redeliver

NOW = datetime.datetime(2030, 1, 4, tzinfo=datetime.UTC)


def delivery(
    id: int,
    when: str,
    code: int | None,
    guid: str | None = None,
    event: str = "push",
    repo: int = 1,
    again: bool = False,
) -> Delivery:
    return {
        "id": id,
        "guid": guid or f"guid-{id}",
        "delivered_at": f"2030-01-{when}Z",
        "redelivery": again,
        "status_code": code,
        "event": event,
        "repository_id": repo,
    }


def bodies(refs: dict[int, str]) -> Callable[[int], Body]:
    return lambda id: {
        "ref": refs[id],
        "repository": {"default_branch": "main"},
    }


def unused(id: int) -> NoReturn:
    raise AssertionError(f"asked for the body of {id}")


class Plan(unittest.TestCase):
    def test_delivered_and_later_delivered_are_left_alone(self) -> None:
        deliveries = [
            delivery(1, "03T10:00:00", 200),
            delivery(2, "03T10:00:00", 502, guid="retried"),
            delivery(3, "03T11:00:00", 202, guid="retried", again=True),
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [])

    def test_newest_attempt_of_each_failure_oldest_push_first(self) -> None:
        deliveries = [
            delivery(5, "03T12:00:00", 0, event="check_run"),
            delivery(3, "03T11:00:00", None, guid="a", event="installation", again=True),
            delivery(2, "03T10:00:00", 502, guid="a", event="installation"),
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [3, 5])

    def test_every_commit_of_the_default_branch(self) -> None:
        deliveries = [delivery(1, "03T10:00:00", 502), delivery(2, "03T11:00:00", 502)]
        refs = bodies({1: "refs/heads/main", 2: "refs/heads/main"})
        self.assertEqual(plan(deliveries, refs, NOW), [1, 2])

    def test_only_the_newest_push_of_another_branch(self) -> None:
        deliveries = [
            delivery(1, "03T10:00:00", 502),
            delivery(2, "03T11:00:00", 502),
            delivery(3, "03T12:00:00", 200),
        ]
        refs = bodies(
            {1: "refs/heads/a", 2: "refs/heads/b", 3: "refs/heads/a"},
        )
        self.assertEqual(plan(deliveries, refs, NOW), [2])

    def test_same_branch_name_in_another_repository(self) -> None:
        deliveries = [
            delivery(1, "03T10:00:00", 502),
            delivery(2, "03T11:00:00", 200, repo=2),
        ]
        self.assertEqual(plan(deliveries, bodies({1: "refs/heads/a"}), NOW), [1])

    def test_too_old_or_refused_too_often(self) -> None:
        deliveries = [delivery(1, "01T00:30:00", 502)] + [
            delivery(10 + n, f"03T10:{n:02}:00", 401, guid="refused", again=n > 0)
            for n in range(MAX_ATTEMPTS)
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [])

    def test_without_its_original_a_delivery_is_too_old(self) -> None:
        deliveries = [
            delivery(1, "03T10:00:00", 502),
            # Newer attempt of an older push: it must not replace the one above.
            delivery(2, "03T12:00:00", 401, again=True),
        ]
        refs = bodies({1: "refs/heads/a", 2: "refs/heads/a"})
        self.assertEqual(plan(deliveries, refs, NOW), [1])

    def attempts(self, recovers: datetime.timedelta | None = None) -> list[datetime.timedelta]:
        """Run the timer until long after the window. Return the attempt times."""
        start = NOW
        log = [(start, False)]
        for tick in range(6 * 24 * 7):
            now = start + tick * datetime.timedelta(minutes=10, seconds=3)
            # GitHub lists nothing older than the window.
            listed: list[Delivery] = [
                {
                    **delivery(id, "01T00:00:00", 502, guid="x", event="ping"),
                    "delivered_at": when.strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "redelivery": id > 0,
                    "status_code": 200 if done else 502,
                }
                for id, (when, done) in enumerate(log)
                if now - when < datetime.timedelta(days=3)
            ]
            if plan(listed, unused, now):
                log.append((now, recovers is not None and now - start >= recovers))
        return [when - start for when, _ in log]

    def test_a_refused_delivery_is_given_up_for_good(self) -> None:
        attempts = self.attempts()
        self.assertEqual(len(attempts), MAX_ATTEMPTS)
        self.assertGreater(attempts[-1], datetime.timedelta(hours=18))

    def test_recovers_soon_after_a_long_outage(self) -> None:
        outage = datetime.timedelta(hours=12)
        late = self.attempts(recovers=outage)[-1] - outage
        self.assertGreaterEqual(late, datetime.timedelta(0))
        self.assertLess(late, datetime.timedelta(hours=2, minutes=15))


class Redeliver(unittest.TestCase):
    deliveries = [
        delivery(1, "03T10:00:00", 502),
        delivery(2, "03T11:00:00", 502),
        delivery(3, "03T12:00:00", 502),
    ]

    def run_with(
        self,
        bad: str | None,
        empty: str | None = None,
        default: str = "main",
        deliveries: list[Delivery] | None = None,
    ) -> tuple[bool, list[str]]:
        posted: list[str] = []

        def call(url: str, method: str = "GET") -> tuple[object, str]:
            path = url.partition("/deliveries/")[2]
            if path == bad:
                raise OSError("422")
            if method == "POST":
                posted.append(path)
                return None, ""
            ref = {"ref": f"refs/heads/{path}"}
            repository = {"repository": {"default_branch": default}}
            if path == empty:
                ref = {}
            return {"request": {"payload": ref | repository}}, ""

        return redeliver(deliveries or self.deliveries, call, NOW), posted

    def test_all_good(self) -> None:
        self.assertEqual(self.run_with(None), (True, ["1/attempts", "2/attempts", "3/attempts"]))

    def test_refused_attempt_does_not_stop_the_others(self) -> None:
        self.assertEqual(self.run_with("1/attempts"), (False, ["2/attempts", "3/attempts"]))

    def test_payload_without_a_ref_does_not_stop_the_others(self) -> None:
        for bad in "123":
            others = [f"{n}/attempts" for n in "123" if n != bad]
            self.assertEqual(self.run_with(None, empty=bad), (False, others))

    def test_unread_payload_holds_back_older_pushes_only(self) -> None:
        # The unread push can be a newer one of the same branch.
        for bad in "123":
            newer = [f"{n}/attempts" for n in "123" if n > bad]
            self.assertEqual(self.run_with(bad), (False, newer))

    def test_unread_payload_does_not_hold_back_the_default_branch(self) -> None:
        self.assertEqual(self.run_with("3", default="1"), (False, ["1/attempts"]))

    def test_unread_payload_does_not_hold_back_another_repository(self) -> None:
        deliveries = [delivery(1, "03T10:00:00", 502), delivery(2, "03T11:00:00", 502, repo=2)]
        self.assertEqual(self.run_with("2", deliveries=deliveries), (False, ["1/attempts"]))


class Token(unittest.TestCase):
    def test_signature(self) -> None:
        subprocess.run(["openssl", "genrsa", "-out", "key", "2048"], check=True)
        subprocess.run(["openssl", "rsa", "-in", "key", "-pubout", "-out", "pub"], check=True)
        unsigned, _, signature = app_token("42", "key").rpartition(".")

        def decode(part: str) -> bytes:
            return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))

        with open("signature", "wb") as file:
            file.write(decode(signature))
        subprocess.run(
            ["openssl", "dgst", "-sha256", "-verify", "pub", "-signature", "signature"],
            input=unsigned.encode(),
            check=True,
        )
        self.assertEqual(json.loads(decode(unsigned.split(".")[1]))["iss"], "42")


if __name__ == "__main__":
    unittest.main()
