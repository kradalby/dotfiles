# core.ldn

NUC 13 in Leiden running IncusOS, so not a flake host. Tailnet name and incus
remote: `core-ldn`. Guests: `dev.ldn`, `home.ldn`, `storage.ldn`, `ts1p.ldn`.

One Samsung 990 PRO 2TB holds the OS, its journal and every guest's root disk,
with no mirror. When it drops off the bus, all of it stops at once.

## Logs

IncusOS hosts send syslog to Loki on `core.oracldn`. How to read it, and who can:
[`loki.md`](../core.oracldn/loki.md). A new sender needs a line in
[`metadata/remote-syslog.nix`](../../metadata/remote-syslog.nix), and `tag:incus`
for the grant.

Turn it on for a host; the address is core.oracldn on the tailnet, and IncusOS
takes no name. This replaces the host's whole logging config:

```sh
incus query -X PUT core-ldn:/os/1.0/system/logging \
  -d '{"config":{"syslog":{"address":"100.74.41.5:514","protocol":"udp","log_format":"rfc5424"}}}'
```

Turn it off: the same call with `{"config":{}}`.

**It does not record the boot disk dying.** journald waits for the dead disk, and
both IncusOS options, `syslog` and `journal_upload`, read from journald. In a VM
whose NVMe controller was killed, neither sent one `nvme` line. Syslog does help
with a panic, OOM or hang while the disk still works.

### Kernel log without the disk

[`kmsg-syslog`](../../pkgs/kmsg-syslog) fills that gap: one program, locked in
RAM, that reads `/dev/kmsg` and sends it to the same place. IncusOS runs nothing
but Incus guests, so it is a container. It is privileged and uses the host's
network, because the guests' network may be gone by then. In
`checks.x86_64-linux.kmsg-syslog` it still sends after its own disk is dead.

```sh
nix build .#nixosConfigurations.dev-ldn.pkgs.kmsg-syslog.image
incus image import result core-ldn: --alias kmsg-syslog
incus create core-ldn:kmsg-syslog core-ldn:kmsg-syslog --no-profiles --storage local \
  -c security.privileged=true -c boot.autostart=true \
  -c raw.lxc=lxc.net.0.type=none -c environment.KMSG_SYSLOG_ADDR=100.74.41.5:514
incus config device add core-ldn:kmsg-syslog kmsg unix-char source=/dev/kmsg path=/dev/kmsg
incus start core-ldn:kmsg-syslog
```

It sends the whole kernel buffer when it starts, so Loki shows those lines at the
start time. The number in front of each line is the time since boot. With syslog
on as well, each kernel line arrives twice.

Remove it: `incus delete --force core-ldn:kmsg-syslog`.

## SSD firmware update

Goal: `8B2QJXD7` or newer. `7B2QJXD7` fixes "intermittent non-recognition and blue
screen", `8B2QJXD7` "read-operation stability", in
[Samsung's words](https://semiconductor.samsung.com/consumer-storage/support/tools/).
Look there for a newer one first.

Every guest is down for the duration. Plan on no way back to older firmware, and
a power cut while it writes can kill the drive. Work from a Mac: `dev.ldn` is a
guest here.

### Prepare

1. Check that the last restic runs of the guests are good.
2. Save the recovery keys off this host. They print in the clear, so not in an
   agent's session:

   ```sh
   incus admin os system security show core-ldn:
   ```

3. Build the boot image. In a UEFI VM the ISO as it is did not boot, neither as a
   USB disk nor as a CD; its files on a FAT32 partition did.

   ```sh
   nix shell nixpkgs#mtools nixpkgs#gptfdisk nixpkgs#libarchive
   curl -fLO https://download.semiconductor.samsung.com/resources/software-resources/Samsung_SSD_990_PRO_8B2QJXD7.iso
   echo 'f05508f3228960fc1501fe5a27d3a826377332afc8c021aac44487c8fd1c93d5  Samsung_SSD_990_PRO_8B2QJXD7.iso' | shasum -a 256 -c
   mkdir iso && bsdtar -xf Samsung_SSD_990_PRO_8B2QJXD7.iso -C iso EFI boot bzImage initrd && chmod -R u+w iso
   truncate -s 128M 990pro.img
   sgdisk -n 1:2048:0 -t 1:ef00 990pro.img
   mformat -i 990pro.img@@1M -F -v SAMSUNG ::
   mcopy -i 990pro.img@@1M -s iso/EFI iso/boot iso/bzImage iso/initrd ::
   ```

   The checksum is of the file used to test these steps, not one from Samsung.

4. Upload `990pro.img` to the NanoKVM and mount it as USB mass storage, not CD-ROM.
   Or write it to a USB stick. Not yet tried on this NUC: have a stick and someone
   at the machine as the fallback.

### Flash

1. Power off from IncusOS, then power on and press F2.
2. Turn Secure Boot **off**. Only turn off enforcement: do not clear, reset or
   restore keys. Samsung's loader is signed by Microsoft, and this machine trusts
   only the IncusOS keys.
3. F10, boot the USB device. Do not let IncusOS boot now: the TPM releases the disk
   key only with Secure Boot on.
4. The updater must list serial `S6Z2NJ0W200939A`. If it does not, change nothing
   and go to step 6. Else confirm, and keep power on until it says it is done.
5. Shut down and pull the power for 30 seconds. The new firmware starts on a power
   cycle; a reboot can be too little.
6. F2, turn Secure Boot **on** again, remove the USB image, boot.

Asked for a recovery key? The Secure Boot state is not what it was. Check that it is
on. If it is, type the key (US keyboard layout, with the dashes), then run
`incus admin os system security tpm-rebind core-ldn:`.

### Check

```sh
incus query core-ldn:/os/1.0/system/resources | jq -r '.storage.disks[] | [.model, .serial, .firmware_version] | @tsv'
incus query core-ldn:/os/1.0/system/security | jq '.state | {secure_boot_enabled, system_state_is_trusted, tpm_status}'
incus query core-ldn:/os/1.0/system/storage | jq -r '.config.pools[] | [.name, .state] | @tsv'
incus list core-ldn:
```
