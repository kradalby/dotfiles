import base64
import datetime
import json
import subprocess
import unittest

from gradient_redeliver import MAX_ATTEMPTS, app_token, plan

NOW = datetime.datetime(2030, 1, 4, tzinfo=datetime.timezone.utc)


def delivery(id, when, code, guid=None, event="push", repo=1):
    return {
        "id": id,
        "guid": guid or f"guid-{id}",
        "delivered_at": f"2030-01-{when}Z",
        "status_code": code,
        "event": event,
        "repository_id": repo,
    }


def bodies(refs):
    return lambda id: {
        "ref": refs[id],
        "repository": {"default_branch": "main"},
    }


def unused(id):
    raise AssertionError(f"asked for the body of {id}")


class Plan(unittest.TestCase):
    def test_delivered_and_later_delivered_are_left_alone(self):
        deliveries = [
            delivery(1, "03T10:00:00", 200),
            delivery(2, "03T10:00:00", 502, guid="retried"),
            delivery(3, "03T11:00:00", 202, guid="retried"),
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [])

    def test_newest_attempt_of_each_failure_oldest_push_first(self):
        deliveries = [
            delivery(5, "03T12:00:00", 0, event="check_run"),
            delivery(3, "03T11:00:00", None, guid="a", event="installation"),
            delivery(2, "03T10:00:00", 502, guid="a", event="installation"),
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [3, 5])

    def test_every_commit_of_the_default_branch(self):
        deliveries = [delivery(1, "03T10:00:00", 502), delivery(2, "03T11:00:00", 502)]
        refs = bodies({1: "refs/heads/main", 2: "refs/heads/main"})
        self.assertEqual(plan(deliveries, refs, NOW), [1, 2])

    def test_only_the_newest_push_of_another_branch(self):
        deliveries = [
            delivery(1, "03T10:00:00", 502),
            delivery(2, "03T11:00:00", 502),
            delivery(3, "03T12:00:00", 200),
        ]
        refs = bodies(
            {1: "refs/heads/a", 2: "refs/heads/b", 3: "refs/heads/a"},
        )
        self.assertEqual(plan(deliveries, refs, NOW), [2])

    def test_same_branch_name_in_another_repository(self):
        deliveries = [
            delivery(1, "03T10:00:00", 502),
            delivery(2, "03T11:00:00", 200, repo=2),
        ]
        self.assertEqual(plan(deliveries, bodies({1: "refs/heads/a"}), NOW), [1])

    def test_too_old_or_refused_too_often(self):
        deliveries = [delivery(1, "01T00:30:00", 502)] + [
            delivery(10 + n, f"03T10:{n:02}:00", 401, guid="refused")
            for n in range(MAX_ATTEMPTS)
        ]
        self.assertEqual(plan(deliveries, unused, NOW), [])


class Token(unittest.TestCase):
    def test_signature(self):
        subprocess.run(["openssl", "genrsa", "-out", "key", "2048"], check=True)
        subprocess.run(
            ["openssl", "rsa", "-in", "key", "-pubout", "-out", "pub"], check=True
        )
        unsigned, _, signature = app_token("42", "key").rpartition(".")

        def decode(part):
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
