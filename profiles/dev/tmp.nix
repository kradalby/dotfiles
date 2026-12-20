{ lib, ... }:
{
  # Keep build scratch off RAM and swap. systemd-tmpfiles ages /tmp daily.
  boot.tmp.useTmpfs = lib.mkForce false;
}
