# Splits a Go style listen address for apps and firewall rules that take the
# host and port apart. As in Go, an empty host means every address.
{ lib }:
addr:
let
  parts = builtins.match "(\\[([^]]+)]|[^]:[]*):([0-9]+)" addr;
  host = lib.elemAt parts 0;
  bracketed = lib.elemAt parts 1;
in
if parts == null then
  throw "listenAddr: want host:port, got \"${addr}\""
else
  {
    host =
      if bracketed != null then
        bracketed
      else if host == "" then
        "::"
      else
        host;
    port = lib.toIntBase10 (lib.elemAt parts 2);
  }
