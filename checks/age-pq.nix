{ pkgs, inputs }:
# Every host gets its own post-quantum age identity, because age refuses to mix
# PQ and classic recipients and SSH host keys can only be classic recipients.
# Proves that agenix decrypts with both kinds of key while secrets are
# mid-migration, and that a key is never silently replaced (a new one would
# orphan every secret encrypted to the old one).
let
  key = "/etc/age/host-pq.key";
  pub = "/etc/age/host-pq.pub";
in
pkgs.testers.runNixOSTest {
  name = "age-pq";

  nodes.machine = {
    imports = [
      inputs.agenix.nixosModules.age
      ../common/age-pq.nix
    ];
    services.openssh.enable = true;
    environment.systemPackages = [ pkgs.age ];
    # Encrypted by the test itself: the host's keys only exist after first boot.
    age.secrets.pq.file = "/var/lib/fixtures/pq.age";
    age.secrets.classic.file = "/var/lib/fixtures/classic.age";
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_file("/etc/ssh/ssh_host_ed25519_key.pub")

    assert machine.succeed("stat -c %a:%U ${key}").strip() == "600:root"
    assert machine.succeed("stat -c %a ${pub}").strip() == "644"
    pub = machine.succeed("cat ${pub}").strip()
    assert pub.startswith("age1pq1"), pub
    assert machine.succeed("age-keygen -y ${key}").strip() == pub

    machine.succeed("mkdir -p /var/lib/fixtures")
    machine.succeed("echo pq | age -R ${pub} -o /var/lib/fixtures/pq.age")
    machine.succeed("echo classic | age -R /etc/ssh/ssh_host_ed25519_key.pub -o /var/lib/fixtures/classic.age")

    machine.shutdown()
    machine.wait_for_unit("multi-user.target")
    assert machine.succeed("cat ${pub}").strip() == pub, "key was replaced"
    assert machine.succeed("cat /run/agenix/pq").strip() == "pq"
    assert machine.succeed("cat /run/agenix/classic").strip() == "classic"

    machine.succeed("/run/current-system/activate")
    machine.succeed("rm ${key}")
    machine.fail("/run/current-system/activate")
    machine.fail("test -e ${key}")
  '';
}
