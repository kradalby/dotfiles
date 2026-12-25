"""Send mail through the public path, read it back, stamp each direction that worked.

A failed direction keeps its old stamp and the alert goes by age, so only a bug
fails the unit.
"""

import contextlib
import imaplib
import os
import re
import smtplib
import ssl
import sys
import time
import uuid
from collections.abc import Callable, Generator
from email.mime.text import MIMEText
from email.utils import formatdate, make_msgid
from pathlib import Path
from typing import NamedTuple

PREFIX = "Mail round trip"
METRIC = "mail_roundtrip_last_success_timestamp_seconds"
WAIT = 600
ERRORS = (OSError, imaplib.IMAP4.error)
TLS = ssl.create_default_context()


class Mailbox(NamedTuple):
    address: str
    password: str
    smtp: str
    imap: str


def mailbox(prefix: str) -> Mailbox:
    names = ("ADDRESS", "PASSWORD", "SMTP", "IMAP")
    return Mailbox(*(os.environ[f"{prefix}_{name}"] for name in names))


@contextlib.contextmanager
def inbox(box: Mailbox) -> Generator[imaplib.IMAP4_SSL]:
    with imaplib.IMAP4_SSL(box.imap, ssl_context=TLS, timeout=60) as imap:
        imap.login(box.address, box.password)
        yield imap


def sweep(imap: imaplib.IMAP4_SSL, subject: str) -> bool:
    """Delete every probe message, late ones too. Was this subject among them?"""
    found = False
    # All folders: a filter may put the message in junk, and it still arrived.
    for line in imap.list()[1]:
        folder = re.search(rb'\) (?:"[^"]*"|NIL) (.+)$', line) if isinstance(line, bytes) else None
        if folder is None or imap.select(folder[1].decode())[0] != "OK":
            continue
        for number in imap.search(None, "SUBJECT", f'"{PREFIX}"')[1][0].split():
            header = imap.fetch(number.decode(), "(BODY.PEEK[HEADER.FIELDS (SUBJECT)])")[1][0]
            if not isinstance(header, tuple):
                continue
            # The search matches words; never delete on that alone.
            text = header[1].decode(errors="replace").partition(":")[2].strip()
            if text.startswith(f"{PREFIX} "):
                found = found or text == subject
                imap.store(number.decode(), "+FLAGS", r"(\Deleted)")
        imap.expunge()
    return found


def message(sender: str, to: str) -> MIMEText:
    msg = MIMEText("Automatic delivery test. It is deleted after it is read.\n")
    msg["From"] = sender
    msg["To"] = to
    msg["Date"] = formatdate()
    msg["Message-ID"] = make_msgid(domain=sender.partition("@")[2])
    msg["Subject"] = f"{PREFIX} {int(time.time())} {uuid.uuid4().hex}"
    return msg


def to_mx(ours: Mailbox) -> str:
    """As a stranger's server does: port 25, no login."""
    helo = os.environ["HELO"]
    msg = message(f"mail-roundtrip@{helo}", ours.address)
    with smtplib.SMTP(ours.smtp, 25, local_hostname=helo, timeout=60) as smtp:
        smtp.starttls(context=TLS)
        # The empty sender: a failure never makes a bounce.
        smtp.send_message(msg, from_addr="")
    return str(msg["Subject"])


def submit(sender: Mailbox, to: Mailbox) -> str:
    msg = message(sender.address, to.address)
    with smtplib.SMTP_SSL(sender.smtp, 465, context=TLS, timeout=60) as smtp:
        smtp.login(sender.address, sender.password)
        smtp.send_message(msg)
    return str(msg["Subject"])


def arrives(imap: imaplib.IMAP4_SSL, send: Callable[[], str]) -> bool:
    subject = send()
    deadline = time.monotonic() + WAIT
    while not sweep(imap, subject):
        if time.monotonic() > deadline:
            return False
        time.sleep(5)
    return True


def stamp(leg: str, *, ok: bool) -> None:
    out = Path(os.environ["TEXTFILE_DIR"]) / f"mail-roundtrip-{leg}.prom"
    # Zero until the first success, so a leg that never worked has an age too.
    if ok or not out.exists():
        tmp = out.with_suffix(".tmp")
        tmp.write_text(f'{METRIC}{{leg="{leg}"}} {int(time.time()) if ok else 0}\n')
        tmp.chmod(0o644)
        tmp.replace(out)


def main() -> None:
    ours = mailbox("PROBE")
    theirs = mailbox("EXTERNAL") if "EXTERNAL_ADDRESS" in os.environ else None
    legs: dict[str, tuple[Mailbox, Callable[[], str]]] = {"mx": (ours, lambda: to_mx(ours))}
    if theirs:
        legs["out"] = (theirs, lambda: submit(ours, theirs))
        legs["in"] = (ours, lambda: submit(theirs, ours))

    refused = False
    for leg, (reader, send) in legs.items():
        ok = False
        try:
            # Stalwart bans an address, for every service, after 100 wrong logins in a day.
            if refused:
                raise PermissionError("skipped after a refused login")
            # Log in before sending: nothing is sent that cannot be deleted.
            with inbox(reader) as imap:
                ok = arrives(imap, send)
            print(f"{leg}: {'arrived' if ok else 'did not arrive in time'}")
        except ERRORS as err:
            refused = refused or isinstance(err, imaplib.IMAP4.error)
            print(f"{leg}: {type(err).__name__}: {err}", file=sys.stderr)
        stamp(leg, ok=ok)


if __name__ == "__main__":
    main()
