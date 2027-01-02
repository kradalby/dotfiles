# Every machines/* directory has a row in machines/README.md.
{ pkgs, lib }:
let
  table = builtins.readFile ../machines/README.md;
  hosts = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../machines)
  );
  missing = lib.filter (host: !(lib.hasInfix "\n| [`${host}`](${host}) " table)) hosts;
in
assert lib.assertMsg (
  missing == [ ]
) "No row in machines/README.md for: ${lib.concatStringsSep ", " missing}";
pkgs.runCommand "host-table" { } "touch $out"
