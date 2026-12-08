{ pkgs, inputs }:
# Every host gets its own post-quantum age identity, because age refuses to mix
# PQ and classic recipients and SSH host keys can only be classic recipients.
# Proves the key appears before agenix decrypts, survives re-activation (a new
# key would orphan every secret encrypted to the old one), and that agenix
# still tries the SSH keys while secrets are mid-migration.
let
  key = "/etc/age/host-pq.key";
in
pkgs.testers.runNixOSTest {
  name = "age-pq";

  nodes.machine = {
    imports = [
      inputs.agenix.nixosModules.age
      ../common/age-pq.nix
    ];
    services.openssh.enable = true;
    # No secrets here, so force agenix on to exercise the activation ordering.
    age.enable = true;
    environment.systemPackages = [ pkgs.age ];
  };

  testScript =
    { nodes, ... }:
    let
      paths = nodes.machine.age.identityPaths;
    in
    assert builtins.head paths == key;
    assert builtins.elem "/etc/ssh/ssh_host_ed25519_key" paths;
    ''
      machine.wait_for_unit("multi-user.target")

      assert machine.succeed("stat -c %a:%U ${key}").strip() == "600:root"
      pub = machine.succeed("age-keygen -y ${key}").strip()
      assert pub.startswith("age1pq1"), pub
      assert machine.succeed("cat /etc/age/host-pq.pub").strip() == pub

      machine.succeed("/run/current-system/activate")
      assert machine.succeed("age-keygen -y ${key}").strip() == pub, "key was replaced"

      machine.succeed(f"echo pq | age -r {pub} -o /tmp/pq.age")
      assert machine.succeed("age -d -i ${key} /tmp/pq.age").strip() == "pq"
    '';
}
