{ pkgs }:
# This repo is public, so every secret must be locked with a post-quantum key:
# the rules allow no other recipient, and the files match the rules (a changed
# rule does nothing until the file is rekeyed).
let
  inherit (pkgs) lib;
  rules = import ../secrets/secrets.nix;

  # Hosts that were out of reach when the fleet moved off SSH keys. Only ever
  # shrinks: a new host brings a post-quantum key (secrets/README.md).
  pending = [
    "ldn-wifi.age" # rpi5.ldn, parked
    "restic-storage-bassan-token.age" # storage.bassan
  ];

  classic = lib.filter (f: !lib.all (lib.hasPrefix "age1pq1") rules.${f}.publicKeys) (
    lib.attrNames rules
  );
  want = lib.concatMapStrings (f: "${f} ${toString (lib.length rules.${f}.publicKeys)}\n") (
    lib.subtractLists pending (lib.attrNames rules)
  );
in
assert lib.assertMsg (lib.subtractLists pending classic == [ ])
  "secrets with an SSH recipient, see secrets/README.md: ${toString (lib.subtractLists pending classic)}";
assert lib.assertMsg (lib.subtractLists classic pending == [ ])
  "no longer pending, remove from checks/secrets-pq.nix: ${toString (lib.subtractLists classic pending)}";
pkgs.runCommand "secrets-pq" { } ''
  fail=0
  while read -r file recipients; do
    # Stanzas end at the "---" MAC line; "-grease" ones are random padding.
    kinds=$(sed -n '/^--- /q; s/^-> //p' ${../secrets}/"$file" | cut -d' ' -f1 | grep -av -e '-grease$' || true)
    if [ "$(sort -u <<<"$kinds")" != mlkem768x25519 ] || [ "$(wc -l <<<"$kinds")" != "$recipients" ]; then
      echo "$file: want $recipients post-quantum recipients, run age-rekey; has:" $kinds >&2
      fail=1
    fi
  done <${pkgs.writeText "want" want}
  [ $fail = 0 ] && touch $out
''
