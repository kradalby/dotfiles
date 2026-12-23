{ pkgs, lib }:
let
  split = import ../lib/listen-addr.nix { inherit lib; };
  is =
    addr: host: port:
    split addr == {
      inherit host port;
    };
  rejected = addr: !(builtins.tryEval (split addr)).success;
in
assert is "127.0.0.1:80" "127.0.0.1" 80;
assert is "localhost:9080" "localhost" 9080;
assert is ":8085" "::" 8085;
assert is "[::]:9080" "::" 9080;
assert is "[fd00::1]:9080" "fd00::1" 9080;
assert lib.all rejected [
  "8085"
  "127.0.0.1"
  "127.0.0.1:"
  "::1:80"
  "[]:80"
];
pkgs.runCommand "listen-addr-check" { } "touch $out"
