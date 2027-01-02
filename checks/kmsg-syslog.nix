# The kmsg-syslog container on an Incus whose storage pool is on an NVMe disk,
# when that disk drops off the bus. Its records must still leave the host.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "kmsg-syslog";

  nodes.host = {
    virtualisation = {
      memorySize = 2048;
      # The pool's disk is NVMe, like the host this stands for.
      qemu.options = [
        "-drive file=nvme.img,if=none,id=nvme,format=raw"
        "-device nvme,serial=nvme,drive=nvme"
      ];
      incus.enable = true;
    };
    networking.nftables.enable = true;
    # IncusOS confines containers with it.
    security.apparmor.enable = true;
    # The kernel waits this long before it reports a dead disk.
    boot.kernelParams = [ "nvme_core.io_timeout=5" ];
    environment.systemPackages = [ pkgs.pciutils ];
    # Listens in the host's network namespace only.
    systemd.services.sink = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.socat}/bin/socat -u UDP-RECV:514,bind=127.0.0.1 OPEN:/run/sink,creat,append";
    };
  };

  testScript = ''
    import os

    os.makedirs(host.state_dir, exist_ok=True)
    with open(f"{host.state_dir}/nvme.img", "wb") as f:
        f.truncate(1 << 30)

    host.wait_for_unit("sink.service")
    host.wait_for_unit("incus.service")
    host.succeed(
        "mkfs.ext4 -q /dev/nvme0n1 && mkdir /pool && mount /dev/nvme0n1 /pool && mkdir /pool/incus",
        "incus storage create pool dir source=/pool/incus",
        "incus image import ${pkgs.kmsg-syslog.image} --alias kmsg-syslog",
        "incus create kmsg-syslog kmsg-syslog --storage pool"
        " -c security.privileged=true -c raw.lxc=lxc.net.0.type=none"
        " -c environment.KMSG_SYSLOG_ADDR=127.0.0.1:514",
        "incus config device add kmsg-syslog kmsg unix-char source=/dev/kmsg path=/dev/kmsg",
        "incus start kmsg-syslog",
        "echo disk-works >/dev/kmsg",
    )
    host.wait_until_succeeds("grep -aq disk-works /run/sink", timeout=15)
    print(host.succeed("grep -E 'VmRSS|VmLck' /proc/$(incus query /1.0/instances/kmsg-syslog/state | ${pkgs.jq}/bin/jq .pid)/status"))

    with subtest("clean stop and start"):
        host.succeed("timeout 10 incus stop kmsg-syslog", "incus start kmsg-syslog")

    with subtest("the disk drops off the bus"):
        host.succeed("sync; echo 3 >/proc/sys/vm/drop_caches")
        host.execute("(while :; do dd if=/dev/urandom of=/pool/f bs=1M count=4 conv=fsync; sleep 1; done) >/dev/null 2>&1 &")
        host.succeed("sleep 1; setpci -s $(lspci -D | awk '/Non-Volatile/{print $1}') COMMAND=0")
        host.wait_until_succeeds("grep -aq 'nvme nvme0: I/O .*timeout' /run/sink", timeout=50)

    with subtest("a burst larger than the kernel's buffer"):
        # The serial console would slow the burst down.
        host.succeed("dmesg -n 1; for i in $(seq 20000); do echo \"burst $i\"; done >/dev/kmsg; echo after-burst >/dev/kmsg")
        host.wait_until_succeeds("grep -aq after-burst /run/sink", timeout=15)
  '';
}
