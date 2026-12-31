# mail.giga with its own network, storage and Stalwart modules. `net` plays
# gw.giga on dmz, the provider router on wan, a tailnet peer on a NIC named
# tailscale0, and the internet behind them. It also runs mcp.giga's mail servers.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  admin = "Adm-7hQz!pLw2nXv";
  boss = "Bss-4kTr#mZq8yWe";
  user = "Usr-9pLd#vRx3cJn";
  metrics = "Mtr-5cVb-nHy2jWq";
  # On mail itself: net has no tailnet name to offer.
  setec = "http://127.0.0.1:8200";
  zfsKey = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
  acme = "${pkgs.path}/nixos/tests/common/acme/server";
in
pkgs.testers.runNixOSTest {
  name = "mail-giga";
  node.specialArgs = { inherit inputs; };

  nodes.mail =
    { pkgs, ... }:
    {
      imports = [
        ../../common/firewall.nix
        ../../common/network.nix
        ../../machines/mail.giga/network.nix
        ../../machines/mail.giga/restic.nix
        ../../machines/mail.giga/storage.nix
        ../../machines/mail.giga/stalwart.nix
        ../../modules/restic-jobs.nix
        ../../modules/restic-jobs-linux.nix
        ../../modules/zfs-setec.nix
      ];
      # agenix stand-in.
      options.age.secrets = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };

      config = {
        age.secrets.stalwart-admin.path = "${pkgs.writeText "admin" admin}";
        age.secrets.stalwart-metrics.path = "${pkgs.writeText "metrics" metrics}";
        # A wrong key leaves the community edition running.
        age.secrets.stalwart-license.path = "${pkgs.writeText "license" "not-a-key"}";
        age.secrets.stalwart-anthropic-key.path = "${pkgs.writeText "anthropic" "not-a-key"}";
        age.secrets.restic-mail-giga-token.path = "${pkgs.writeText "restic" "vm-test"}";

        systemd.services.setec = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            # To refuse from boot on: /run does not last over a reboot.
            ExecStartPre = "-${pkgs.coreutils}/bin/cp /var/lib/setec-mode /run/setec-mode";
            ExecStart = import ../setec-stand-in.nix {
              inherit pkgs;
              name = "stalwart/giga/zfs-key";
              keys = [ zfsKey ];
              port = 8200;
            };
          };
        };
        systemd.services."zfs-key-rpool-data-stalwart".environment.SETEC_SERVER = setec;

        services.restic.jobs.tjoda.repository = "/srv/repo";
        # Only by hand, so the test decides when they run.
        systemd.timers =
          lib.genAttrs
            [
              "sanoid"
              "sanoid-exporter"
              "restic-backups-tjoda"
              "restic-backups-ldn"
              "restic-backups-jotta"
              "restic-prune-jotta"
            ]
            (_: {
              enable = false;
            });

        # Real MACs, so the host's own .link files name the NICs.
        virtualisation.vlans = lib.mkForce [ ];
        virtualisation.qemu.networkingOptions = lib.mkForce [ ];
        virtualisation.qemu.options = [
          "-device virtio-net-pci,netdev=dmz,mac=10:66:6a:69:30:13"
          ''-netdev vde,id=dmz,sock="$QEMU_VDE_SOCKET_1"''
          "-device virtio-net-pci,netdev=wan,mac=10:66:6a:69:00:13"
          ''-netdev vde,id=wan,sock="$QEMU_VDE_SOCKET_2"''
          "-device virtio-net-pci,netdev=ts,mac=52:54:00:00:03:02"
          ''-netdev vde,id=ts,sock="$QEMU_VDE_SOCKET_3"''
        ];
        systemd.network.links."10-ts" = {
          matchConfig.MACAddress = "52:54:00:00:03:02";
          linkConfig.Name = "tailscale0";
        };
        systemd.network.networks."40-ts" = {
          matchConfig.Name = "tailscale0";
          address = [ "100.64.0.2/10" ];
          linkConfig.RequiredForOnline = "no";
        };

        virtualisation.memorySize = 2048;
        virtualisation.emptyDiskImages = [ 1024 ];
        boot.supportedFilesystems = [ "zfs" ];
        networking.hostId = "8e7a1c00";
        # The test disk has no by-id name.
        boot.zfs.devNodes = "/dev";

        # Test VMs replace fileSystems; keep the host's mount.
        virtualisation.fileSystems."/var/lib/stalwart" =
          (import ../../machines/mail.giga/storage.nix { }).fileSystems."/var/lib/stalwart";
        # No tailnet here: one service address and a throwaway pair.
        services.tailscale.package = pkgs.writeShellScriptBin "tailscale" ''
          case "$1" in
            status) echo '{"Self":{"CapMap":{"service-host":[{"svc:stalwart":["100.64.0.3"]}]}}}' ;;
            # cert --cert-file C --key-file K NAME
            cert) [ -e "$3" ] || ${lib.getExe pkgs.openssl} req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
              -nodes -days 30 -subj "/CN=$6" -addext "subjectAltName=DNS:$6" -keyout "$5" -out "$3" ;;
          esac
        '';
        # Pebble on net stands in for Let's Encrypt.
        security.pki.certificateFiles = [ "${acme}/ca.cert.pem" ];
        networking.hosts."185.243.216.1" = [ "acme.test" ];
        services.stalwart.provision = {
          objects.AcmeProvider.objects.letsencrypt.directory = lib.mkForce "https://acme.test/dir";
          # The first order fails while 443 is closed.
          singletons.TaskManager.strategy = {
            "@type" = "FixedDelay";
            delay = 5000;
          };
        };
        # The only names in this internet.
        services.unbound.settings.server = {
          local-zone = [ ''"." static'' ];
          local-data = [
            ''"example.org. MX 10 mx.example.org."''
            ''"mx.example.org. A 203.0.113.10"''
            ''"mx.example.org. AAAA 2001:db8::10"''
            # A domain still at its old provider, throughout.
            ''"dalby.cc. MX 10 mx.example.org."''
          ];
        };
        # The runtime admin the README describes, limited to the tailnet.
        services.stalwart.provision.objects.Account = {
          match = [ "name" ];
          objects.boss = {
            "@type" = "User";
            name = "boss";
            domainId = "#pilot";
            roles."@type" = "Admin";
            credentials = [
              {
                "@type" = "Password";
                secret = boss;
                allowedIps = [
                  "100.64.0.0/10"
                  "fd7a:115c:a1e0::/48"
                ];
              }
            ];
          };
          objects.user = {
            "@type" = "User";
            name = "user";
            domainId = "#pilot";
            credentials = [
              {
                "@type" = "Password";
                secret = user;
              }
            ];
            aliases = [
              {
                name = "moving";
                domainId = "#dalby";
              }
            ];
          };
        };
        # Pinned here and in `moved`, so the test does not depend on what has moved on the host.
        services.stalwart.provision.objects.Domain.objects.dalby = {
          enable = lib.mkForce false;
          certificateManagement = lib.mkForce { "@type" = "Manual"; };
        };

        specialisation.public.configuration.mail.publicListeners = true;
        specialisation.direct.configuration.mail = {
          publicListeners = true;
          inboundSmtp = true;
        };
        specialisation.moved.configuration = {
          mail = {
            publicListeners = true;
            inboundSmtp = true;
          };
          services.stalwart.provision.objects.Domain.objects.dalby = {
            enable = lib.mkOverride 40 true;
            certificateManagement = lib.mkOverride 40 {
              "@type" = "Automatic";
              acmeProviderId = "#letsencrypt";
              subjectAlternativeNames = [
                "autoconfig"
                "autodiscover"
              ];
            };
          };
        };
        environment.systemPackages = [
          pkgs.socat
        ];
      };
    };

  nodes.net =
    { pkgs, ... }:
    {
      imports = [
        acme
        ../../machines/mcp.giga/mail-mcp.nix
      ];
      # agenix stand-in.
      options.age.secrets = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
      config = {
        age.secrets = lib.genAttrs [ "mail-mcp" "mail-write-mcp" ] (name: {
          file = lib.mkForce pkgs.emptyFile;
          path = "/run/${name}.env";
        });
        virtualisation.vlans = [
          1
          2
          3
        ];
        networking = {
          hostName = lib.mkForce "net";
          useNetworkd = true;
          firewall.enable = false;
          # The stand-in for the tailnet service; the module names the real one.
          hosts."100.109.91.206" = lib.mkForce [ ];
          hosts."185.243.216.96" = [
            "mail.kradalby.no"
            "autoconfig.headscale.no"
            "autodiscover.headscale.no"
            "autoconfig.dalby.cc"
            "autodiscover.dalby.cc"
          ];
          interfaces.eth1.ipv4.addresses = [
            {
              address = "10.60.30.1";
              prefixLength = 24;
            }
          ];
          interfaces.eth1.ipv6.addresses = [
            {
              address = "2a03:94e0:200d:30::1";
              prefixLength = 64;
            }
          ];
          interfaces.eth2.ipv4.addresses = [
            {
              address = "185.243.216.1";
              prefixLength = 24;
            }
          ];
          interfaces.eth2.ipv6.addresses = [
            {
              address = "2a03:94e0:ffff:185:243:216:0:1";
              prefixLength = 118;
            }
          ];
          interfaces.eth3.ipv4.addresses = [
            {
              address = "100.64.0.1";
              prefixLength = 10;
            }
          ];
        };
        boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;
        # The internet.
        systemd.network.netdevs.inet.netdevConfig = {
          Kind = "dummy";
          Name = "inet";
        };
        systemd.network.networks.inet = {
          matchConfig.Name = "inet";
          address = [
            "203.0.113.10/32"
            "2001:db8::10/128"
          ];
        };
        # Incus serves dmz leases and the IPv6 default route.
        services.dnsmasq = {
          enable = true;
          resolveLocalQueries = false;
          settings = {
            port = 0;
            interface = "eth1";
            bind-interfaces = true;
            dhcp-range = [
              "10.60.30.100,10.60.30.200,1h"
              "2a03:94e0:200d:30::100,2a03:94e0:200d:30::1ff,64,1h"
            ];
            dhcp-host = "10:66:6a:69:30:13,10.60.30.19,[2a03:94e0:200d:30::13]";
            dhcp-option = "option:router,10.60.30.1";
            enable-ra = true;
          };
        };
        systemd.services = {
          # Started when the test has made their keys.
          mail-mcp.wantedBy = lib.mkForce [ ];
          mail-write-mcp.wantedBy = lib.mkForce [ ];
          # The far mail server: logs the caller and what it sends.
          sink = {
            conflicts = [ "echo-25.service" ];
            serviceConfig.ExecStart = "${pkgs.socat}/bin/socat TCP4-LISTEN:25,fork,reuseaddr EXEC:${pkgs.writeShellScript "sink" ''
              echo "peer $SOCAT_PEERADDR" >>/tmp/sink
              echo "220 mx.example.org"
              data=
              while read -r line; do
                line=''${line%$'\r'}
                echo "$line" >>/tmp/sink
                case "$data$line" in
                  DATA) data=1; echo "354 go" ;;
                  1.) data=; echo "250 ok" ;;
                  1*) ;;
                  QUIT) echo "221 bye"; exit ;;
                  *) echo "250 ok" ;;
                esac
              done
            ''}";
          };
        }
        # Answers with the caller's address.
        // lib.genAttrs [ "echo-25" "echo-80" ] (name: {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${pkgs.socat}/bin/socat TCP6-LISTEN:${lib.removePrefix "echo-" name},ipv6only=0,fork,reuseaddr EXEC:${pkgs.writeShellScript "peer" "echo $SOCAT_PEERADDR"}";
        });
        environment.systemPackages = [
          pkgs.curl
          pkgs.netcat
          pkgs.python3
        ];
      };
    };

  testScript = ''
    import ipaddress
    import json
    import re
    from shlex import quote
    from urllib.parse import parse_qs, urlencode, urlsplit

    PUBLIC, TAILNET = "mail.kradalby.no", "stalwart.dalby.ts.net"
    WAN4, DMZ4, SVC4 = "185.243.216.96", "10.60.30.19", "100.64.0.3"
    WAN_NET = "185.243.216.1"
    WAN6, DMZ6 = "2a03:94e0:ffff:185:243:216:0:96", "2a03:94e0:200d:30::13"

    def seen(target, port, opts=""):
        """Our address as net saw it."""
        out = mail.succeed(f"echo | socat -T2 -t2 - TCP:{target}:{port},connect-timeout=2{opts}")
        ip = ipaddress.IPv6Address(out.strip().strip("[]"))
        return str(ip.ipv4_mapped or ip)

    def ports(open_on_wan):
        for port in (25, 443, 465, 993):
            for ip in (WAN4, WAN6, DMZ4, DMZ6):
                probe = f"nc -z -w2 {ip} {port}"
                if ip in (WAN4, WAN6) and port in open_on_wan:
                    net.succeed(probe)
                else:
                    net.fail(probe)

    def switch(name):
        top = "/run/booted-system" + (f"/specialisation/{name}" if name else "")
        mail.succeed(f"{top}/bin/switch-to-configuration test")

    def login(ip, user, pw):
        return net.succeed(
            f"curl -sk -o /dev/null -w '%{{http_code}}' -u '{user}:{pw}' https://{ip}/jmap/session"
        ).strip()

    ADMIN = f"https://{PUBLIC}/admin"

    def weblogin(ip, user, pw, client=f"{ADMIN}/oauth-client.json", redirect=f"{ADMIN}/oauth/callback", **extra):
        """The web login form's request, on the public name at the given address."""
        query = urlencode({
            "response_type": "code",
            "client_id": client,
            "redirect_uri": redirect,
            "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            "code_challenge_method": "S256",
            "state": "vm",
            **extra,
        })
        body = json.dumps({"type": "authCode", "accountName": user, "accountSecret": pw, "query": query, "consent": True})
        return json.loads(net.succeed(
            f"curl -sk --resolve {PUBLIC}:443:{ip} -H 'Content-Type: application/json' -d {quote(body)} https://{PUBLIC}/api/auth"
        ))

    def smtp(url, sender, rcpt, opts=""):
        """One message through curl; the SMTP dialogue."""
        return net.execute(
            f"curl -skv --max-time 60 {opts} --mail-from {sender} --mail-rcpt {rcpt} -T /tmp/mail {url}/mx.example.org 2>&1"
        )

    start_all()
    for unit in ("dnsmasq", "echo-25", "echo-80"):
        net.wait_for_unit(f"{unit}.service")
    # Not multi-user.target: the key unit holds that until the store exists.
    mail.wait_for_unit("network-online.target")
    mail.wait_for_unit("unbound.service")

    with subtest("network: NICs named by MAC, both families out through wan"):
        mail.wait_until_succeeds(f"ip -4 addr show dev dmz | grep -q {DMZ4}/24")
        mail.wait_until_succeeds(f"ip -6 addr show dev dmz | grep -q {DMZ6}/128")
        mail.succeed(f"ip -4 addr show dev wan | grep -q {WAN4}/24")
        assert seen("203.0.113.10", 80) == WAN4
        assert seen("[2001:db8::10]", 80) == WAN6
        # dmz still works for anything but mail.
        assert seen("203.0.113.10", 80, ",so-bindtodevice=dmz") == DMZ4
        assert seen("[2001:db8::10]", 80, ",so-bindtodevice=dmz") == DMZ6

    with subtest("network: TCP 25 leaves through wan only, on both families"):
        assert seen("203.0.113.10", 25) == WAN4
        assert seen("[2001:db8::10]", 25) == WAN6
        for target in ("203.0.113.10", "[2001:db8::10]"):
            mail.fail(f"echo | socat -T2 - TCP:{target}:25,connect-timeout=2,so-bindtodevice=dmz")

    with subtest("storage: Stalwart does not start without the dataset"):
        mail.fail("systemctl is-active stalwart.service")
        mail.succeed("systemctl show -P Requires stalwart.service | grep -q var-lib-stalwart.mount")
        mail.succeed('test -z "$(find /var/lib/stalwart -type f)"')

    with subtest("storage: on the dataset, Stalwart starts and provisions"):
        mail.succeed(
            # It would find the key loaded between the next steps.
            "systemctl stop zfs-key-rpool-data-stalwart",
            "zpool create -O mountpoint=none rpool /dev/vdb",
            "zfs create -o canmount=off -o mountpoint=none rpool/data",
            "echo ${zfsKey} | zfs create -u -o encryption=aes-256-gcm -o keyformat=hex -o keylocation=prompt"
            " -o canmount=noauto -o mountpoint=/var/lib/stalwart rpool/data/stalwart",
            "zfs unload-key rpool/data/stalwart",
        )
        mail.succeed("systemctl start stalwart-provision.service")
        mail.succeed("findmnt -no SOURCE /var/lib/stalwart | grep -qx rpool/data/stalwart")
        mail.succeed("test -n \"$(find /var/lib/stalwart/db -type f)\"")
        # Listener changes bind on the next start.
        mail.succeed("systemctl restart stalwart.service", "systemctl start stalwart-provision.service")
        for port in (25, 443, 465, 993):
            mail.wait_until_succeeds(f"ss -Htlnp 'sport = :{port}' | grep -q stalwart")
        mail.fail("ss -Htln 'sport = :8080' | grep -v '\\[::1\\]:8080' | grep -q .")

    with subtest("switches: public ports closed when off, opened by each switch"):
        ports(())
        switch("public")
        ports((443, 465, 993))
        switch("direct")
        ports((25, 443, 465, 993))

    with subtest("admin: login works from the tailnet, fails from the public side"):
        assert login(SVC4, "boss@headscale.no", "${boss}") == "200"
        assert login(WAN4, "boss@headscale.no", "${boss}") in ("401", "403")
        # Control: a wrong password fails from the tailnet too.
        assert login(SVC4, "boss@headscale.no", "wrong") != "200"

    with subtest("certificates: ACME for the public name, Tailscale's for the service name"):
        for name, ip, issuer in ((PUBLIC, WAN4, "Pebble"), (TAILNET, SVC4, TAILNET)):
            get = f"curl -skv --resolve {name}:443:{ip} https://{name}/.well-known/oauth-authorization-server 2>&1"
            net.wait_until_succeeds(f"{get} | grep 'issuer: CN={issuer}'", timeout=120)
            out = net.succeed(get)
            assert f'"authorization_endpoint":"https://{PUBLIC}/' in out, out

    with subtest("autoconfig: both client names are on the certificate and give our ports"):
        net.succeed("curl -sSk https://localhost:15000/roots/0 -o /tmp/root.pem")
        get = "curl -sSf --cacert /tmp/root.pem"
        out = net.succeed(f"{get} 'https://autoconfig.headscale.no/mail/config-v1.1.xml?emailaddress=boss@headscale.no'")
        assert f"<hostname>{PUBLIC}</hostname>" in out, out
        assert "<port>993</port>" in out and "<port>465</port>" in out, out
        assert "pop3" not in out, out
        net.succeed(f"{get} -o /dev/null https://autodiscover.headscale.no/")

    with subtest("exchange: address and password find the server, and a normal user gets in"):
        me, login_as = "user@headscale.no", "-u 'user@headscale.no:${user}'"
        ews, eas = f"https://{PUBLIC}/EWS/Exchange.asmx", f"https://{PUBLIC}/Microsoft-Server-ActiveSync"
        found = "https://autodiscover.headscale.no/autodiscover/autodiscover"
        for proto, url in (("Ews", ews), ("ActiveSync", eas)):
            out = json.loads(net.succeed(f"{get} '{found}.json?Email={me}&Protocol={proto}'"))
            assert out["Url"] == url, out

        schema = "http://schemas.microsoft.com/exchange/autodiscover"
        for kind, answer, url in (
            ("outlook", "outlook/responseschema/2006a", ews),
            ("mobilesync", "mobilesync/responseschema/2006", eas),
        ):
            body = (
                f'<Autodiscover xmlns="{schema}/{kind}/requestschema/2006"><Request><EMailAddress>{me}</EMailAddress>'
                f"<AcceptableResponseSchema>{schema}/{answer}</AcceptableResponseSchema></Request></Autodiscover>"
            )
            out = net.succeed(f"{get} {login_as} -H 'Content-Type: text/xml' -d {quote(body)} {found}.xml")
            assert url in out, out

        out = net.succeed(f"{get} {login_as} -X OPTIONS -D - {eas}")
        assert "16.1" in out, out
        body = (
            '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"'
            ' xmlns:t="http://schemas.microsoft.com/exchange/services/2006/types"'
            ' xmlns="http://schemas.microsoft.com/exchange/services/2006/messages"><s:Body>'
            "<GetFolder><FolderShape><t:BaseShape>Default</t:BaseShape></FolderShape>"
            '<FolderIds><t:DistinguishedFolderId Id="inbox"/></FolderIds></GetFolder></s:Body></s:Envelope>'
        )
        call = f"--cacert /tmp/root.pem -H 'Content-Type: text/xml' -d {quote(body)} {ews}"
        out = net.succeed(f"curl -sSf {login_as} {call}")
        assert "NoError" in out and "Inbox" in out, out

        # No password, and the tailnet-only admin from the public side.
        status = "curl -sS -o /dev/null -w '%{http_code}'"
        assert net.succeed(f"{status} {call}") == "401"
        assert net.succeed(f"{status} --cacert /tmp/root.pem -X POST {eas}") == "401"
        assert net.succeed(f"{status} -u 'boss@headscale.no:${boss}' {call}") in ("401", "403")

    with subtest("web login: the public name admits the tailnet-only admin over the tailnet alone"):
        assert weblogin(SVC4, "boss@headscale.no", "${boss}")["type"] == "authenticated"
        assert weblogin(WAN4, "boss@headscale.no", "${boss}")["type"] == "failure"

    with subtest("web apps: webmail and Stalwart's own pages load, from the store"):
        # An unknown path answers with the app's index page, so check the type too.
        page = f"{get} -w '%{{http_code}} %{{content_type}}' https://{PUBLIC}"
        for path, kind, text in (
            ("/webmail/", "text/html", '<base href="/webmail/"'),
            ("/webmail/_next/lite/boot.js", "application/javascript", ""),
            ("/admin/", "text/html", '<base href="/admin/"'),
            ("/account/", "text/html", '<base href="/account/"'),
        ):
            out = net.succeed(page + path)
            assert text in out and out.endswith(f"200 {kind}"), out[-300:]
        logs = mail.succeed("journalctl -u stalwart -o json --output-fields=MESSAGE,URL,REASON")
        urls = [e["URL"] for e in map(json.loads, logs.splitlines()) if e["MESSAGE"] == "Application resource updated"]
        assert any("bulwark" in u for u in urls) and all(u.startswith("file:///nix/store/") for u in urls), urls
        assert "github.com" not in logs, logs

    with subtest("webmail: a normal user logs in, for mail, calendars, contacts and files only"):
        webmail = f"https://{PUBLIC}/webmail/"
        scope = "openid offline_access " + " ".join(
            f"urn:ietf:params:oauth:scope:{s}" for s in ("mail", "contacts", "calendars", "files")
        )
        ask = {"client": "bulwark-webmail", "scope": scope}
        for redirect in ("https://example.org/", f"{webmail}other"):
            out = weblogin(WAN4, "user@headscale.no", "${user}", redirect=redirect, **ask)
            assert out["type"] == "invalid", out
        out = weblogin(WAN4, "user@headscale.no", "wrong", redirect=webmail, **ask)
        assert out["type"] == "failure", out
        out = weblogin(WAN4, "user@headscale.no", "${user}", redirect=webmail, **ask)
        assert out["type"] == "authenticated" and out["location"].startswith(f"{webmail}?"), out

        def token(**form):
            """A grant from the token endpoint, as a public client."""
            data = quote(urlencode({"client_id": "bulwark-webmail", **form}))
            return json.loads(net.succeed(f"{get} -d {data} https://{PUBLIC}/auth/token"))

        code = parse_qs(urlsplit(out["location"]).query)["code"][0]
        verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        out = token(grant_type="authorization_code", code=code, redirect_uri=webmail, code_verifier=verifier)
        out = token(grant_type="refresh_token", refresh_token=out["refresh_token"])
        for auth, answer in ((f"--oauth2-bearer '{out['access_token']}'", "error"), (login_as, "x:AppPassword/get")):
            session = json.loads(net.succeed(f"{get} -L {auth} https://{PUBLIC}/.well-known/jmap"))
            assert session["username"] == "user@headscale.no", session
            body = json.dumps({
                "using": ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"],
                "methodCalls": [["x:AppPassword/get", {
                    "accountId": session["primaryAccounts"]["urn:ietf:params:jmap:mail"], "ids": None,
                }, "0"]],
            })
            # The webmail's token does not reach the account's credentials.
            res = net.succeed(f"{get} {auth} -H 'Content-Type: application/json' -d {quote(body)} https://{PUBLIC}/jmap/")
            assert json.loads(res)["methodResponses"][0][0] == answer, res

    # The permission sets in machines/mcp.giga/mail-mcp.md.
    with subtest("agent keys: read, or also flag, move, draft and send; never delete for good or widen access"):
        using = ["urn:ietf:params:jmap:" + c for c in ("core", "mail", "submission", "vacationresponse", "sieve")]

        def jmap(auth, method, ip=SVC4, **args):
            """One JMAP call as the user; the status alone when it is not 200."""
            body = json.dumps({"using": [*using, "urn:stalwart:jmap"], "methodCalls": [[method, args, "0"]]})
            out = net.succeed(
                f"curl -sk -w '\n%{{http_code}}' --resolve {PUBLIC}:443:{ip} {auth}"
                f" -H 'Content-Type: application/json' -d {quote(body)} https://{PUBLIC}/jmap/"
            )
            body, status = out.rsplit("\n", 1)
            return json.loads(body)["methodResponses"][0] if status == "200" else status

        session = json.loads(net.succeed(f"{get} -L {login_as} https://{PUBLIC}/.well-known/jmap"))
        mine = {"accountId": session["primaryAccounts"]["urn:ietf:params:jmap:mail"]}
        may_read = [
            "authenticate", "jmapMailboxGet", "jmapMailboxQuery", "jmapEmailGet",
            "jmapEmailQuery", "jmapThreadGet", "jmapSearchSnippetGet",
        ]
        may_write = [
            *may_read, "jmapEmailCreate", "jmapEmailUpdate", "jmapIdentityGet",
            "jmapEmailSubmissionCreate", "emailSend",
        ]

        def key(permissions, ip="100.64.0.1"):
            out = jmap(login_as, "x:ApiKey/set", create={"k": {
                "description": "agent",
                "allowedIps": {ip: True},
                "permissions": {"@type": "Replace", "permissions": dict.fromkeys(permissions, True)},
            }})
            return out[1]["created"]["k"]["secret"]

        def bearer(*args):
            return f"--oauth2-bearer '{key(*args)}'"

        read, write = bearer(may_read), bearer(may_write)
        boxes = {b["role"]: b["id"] for b in jmap(login_as, "Mailbox/get", **mine, ids=None)[1]["list"]}
        draft = {
            "mailboxIds": {boxes["drafts"]: True},
            "subject": "agent",
            "bodyValues": {"b": {"value": "hello"}},
            "textBody": [{"partId": "b", "type": "text/plain"}],
        }

        def done(out):
            return bool(out[1].get("updated"))

        out = jmap(write, "Email/set", **mine, create={"m": draft})
        assert out[1].get("created"), out
        mail_id = out[1]["created"]["m"]["id"]
        flag = {mail_id: {"keywords/$flagged": True}}
        move = {mail_id: {f"mailboxIds/{boxes['trash']}": True, f"mailboxIds/{boxes['drafts']}": None}}

        for auth in (read, write):
            out = jmap(auth, "Email/get", **mine, ids=[mail_id], properties=["subject"])
            assert out[1]["list"][0]["subject"] == "agent", out
        for change in (flag, move):
            out = jmap(read, "Email/set", **mine, update=change)
            assert not done(out), out
            out = jmap(write, "Email/set", **mine, update=change)
            assert done(out), out

        # The user's own login gets past each of these, so a refusal is the key's.
        more = {"create": {"k": {"description": "more", "permissions": {"@type": "Inherit"}}}}
        submit = {"EmailSubmission/set": {**mine, "create": {"s": {"emailId": mail_id, "identityId": "none"}}}}
        refused = {
            "VacationResponse/set": {**mine, "update": {"singleton": {"isEnabled": False}}},
            "Mailbox/set": {**mine, "create": {"b": {"name": "agent"}}},
            "SieveScript/get": {**mine, "ids": None},
            "x:ApiKey/set": more,
            "x:AppPassword/set": more,
            "Email/set": {**mine, "destroy": [mail_id]},
        }
        for auth, allowed, calls in (
            (read, False, submit | refused),
            (write, True, submit),
            (write, False, refused),
            (login_as, True, submit | refused),
        ):
            for method, args in calls.items():
                out = jmap(auth, method, **args)
                assert ("not authorized" not in str(out)) == allowed, (method, out)

        elsewhere = bearer(may_read, "100.64.0.9")
        assert jmap(elsewhere, "Mailbox/get", **mine, ids=None) in ("401", "403")
        assert jmap(read, "Mailbox/get", WAN4, **mine, ids=None) in ("401", "403")

        # An account may hold only a few keys; the calls above are done with theirs.
        used = [k["id"] for k in jmap(login_as, "x:ApiKey/get", ids=None)[1]["list"]]
        out = jmap(login_as, "x:ApiKey/set", destroy=used)
        assert not out[1].get("notDestroyed"), out
        read_token, write_token = key(may_read, WAN_NET), key(may_write, WAN_NET)

        # The production units, on the public name, whose certificate jmap-mcp checks.
        ports_of = {"mail-mcp": 63488, "mail-write-mcp": 63487}

        def serve(unit, token):
            """Start mcp.giga's unit with this key."""
            env = f"JMAP_MCP_TOKEN={token}\nSSL_CERT_FILE=/run/root.pem\n"
            net.succeed(f"printf %s {quote(env)} >/run/{unit}.env", f"systemctl restart {unit}.service")
            net.wait_for_open_port(ports_of[unit], "127.0.0.1")

        def rpc(unit, method, **params):
            """One MCP request in its own session, as the hub makes it."""
            post = (
                f"curl -sS --max-time 60 http://127.0.0.1:{ports_of[unit]}/mcp -H 'Content-Type: application/json'"
                " -H 'Accept: application/json, text/event-stream'"
            )
            hello = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "vm", "version": "0"},
            }}
            head = net.succeed(f"{post} -D - -o /dev/null -d {quote(json.dumps(hello))}")
            session = re.search(r"(?im)^mcp-session-id: *(\S+)", head)
            assert session, head
            post += f" -H 'Mcp-Session-Id: {session[1]}'"
            net.succeed(f"{post} -d {quote(json.dumps({'jsonrpc': '2.0', 'method': 'notifications/initialized'}))}")
            out = net.succeed(f"{post} -d {quote(json.dumps({'jsonrpc': '2.0', 'id': 2, 'method': method, 'params': params}))}")
            lines = [line.removeprefix("data: ") for line in out.splitlines()]
            return next(m for m in (json.loads(line) for line in lines if line.startswith("{")) if m.get("id") == 2)

        def tool(unit, name, **args):
            return rpc(unit, "tools/call", name=name, arguments=args)

        def failed(out):
            return "error" in out or bool(out["result"].get("isError"))

        def flagged():
            return "$flagged" in str(jmap(login_as, "Email/get", **mine, ids=[mail_id], properties=["keywords"])[1]["list"])

        net.succeed("cp /tmp/root.pem /run/root.pem", "chmod 644 /run/root.pem")
        serve("mail-write-mcp", write_token)
        # The owner's login has deleted the first one.
        mail_id = jmap(login_as, "Email/set", **mine, create={"m": draft})[1]["created"]["m"]["id"]
        for want in (True, False):
            out = tool("mail-write-mcp", "update_emails", ids=[mail_id], flagged=want)
            assert not failed(out) and flagged() == want, out

        # Read-only by its key and by its flag: the second key could write.
        writes = {
            "update_emails": {"ids": [mail_id], "flagged": True},
            "move_emails": {"ids": [mail_id], "mailbox": "inbox"},
            "delete_emails": {"ids": [mail_id]},
            "create_draft": {"to": ["user@headscale.no"], "subject": "by-agent", "body": "hello"},
            "send_email": {
                "identity": "user@headscale.no", "to": ["user@headscale.no"],
                "subject": "by-agent", "body": "hello", "confirm": True,
            },
        }
        for token in (read_token, write_token):
            serve("mail-mcp", token)
            out = tool("mail-mcp", "get_email", id=mail_id)
            assert not failed(out) and "agent" in str(out), out
            listed = {t["name"] for t in rpc("mail-mcp", "tools/list")["result"]["tools"]}
            assert "get_email" in listed and not listed & writes.keys(), listed
            for name, args in writes.items():
                out = tool("mail-mcp", name, **args)
                assert failed(out), (name, out)
            assert not flagged()

        # net has no firewall, so only the bind address keeps others out.
        for unit, port in ports_of.items():
            bound = {line.split()[3] for line in net.succeed(f"ss -Hltn 'sport = :{port}'").splitlines()}
            assert bound == {f"127.0.0.1:{port}"}, (unit, bound)
            net.succeed(f"nc -z -w2 127.0.0.1 {port}")
            mail.fail(f"nc -z -w2 100.64.0.1 {port}")
        # The same path is open for a port that does listen there.
        mail.succeed("nc -z -w2 100.64.0.1 80")

        def send_email(**args):
            """The send tool, to a client that cannot ask the user."""
            return tool("mail-write-mcp", "send_email", **writes["send_email"] | {"confirm": False} | args)

        def arrived():
            """By-agent mails outside Sent."""
            ids = jmap(login_as, "Email/query", **mine, filter={"subject": "by-agent", "inMailboxOtherThan": [boxes["sent"]]})
            return ids[1]["ids"]

        out = send_email()
        assert "confirm" in str(out) and not arrived(), out
        out = send_email(confirm=True)
        assert not failed(out) and "submission_id" in str(out), out
        retry(lambda _: bool(arrived()), timeout_seconds=60)
        # The next subtest wants an empty inbox.
        gone = [*arrived(), *jmap(login_as, "Email/query", **mine, filter={"subject": "by-agent"})[1]["ids"]]
        assert not jmap(login_as, "Email/set", **mine, destroy=list(set(gone)))[1].get("notDestroyed")

    net.succeed("printf 'From: boss@headscale.no\r\nSubject: keep me\r\n\r\nhello\r\n' >/tmp/mail")

    with subtest("smtp: own recipients only, no relay, submission needs a login"):
        rc, out = smtp(f"smtp://{WAN4}", "a@example.org", "boss@headscale.no", "--ssl-reqd")
        assert rc == 0 and "issuer: CN=Pebble" in out, out
        for rcpt in ("nobody@headscale.no", "a@example.org"):
            rc, out = smtp(f"smtp://{WAN4}", "a@example.org", rcpt)
            assert rc != 0 and "< 550 " in out, out
        rc, out = smtp(f"smtps://{WAN4}", "boss@headscale.no", "a@example.org")
        assert rc != 0 and "< 503 " in out, out

    with subtest("probe: the round trip works in each direction, leaves no mail, and keeps its stamp on failure"):
        # One mailbox plays both sides: this internet has no second IMAP server.
        def probe(password):
            names = " ".join(
                f"{who}_ADDRESS=user@headscale.no {who}_PASSWORD={quote(password)} {who}_SMTP={PUBLIC} {who}_IMAP={PUBLIC}"
                for who in ("PROBE", "EXTERNAL")
            )
            net.succeed(
                f"env {names} HELO=probe.example.org TEXTFILE_DIR=/tmp/probe SSL_CERT_FILE=/tmp/root.pem"
                " python3 ${../../machines/core.oracldn/mail-roundtrip.py} >&2"
            )
            return dict(line.rsplit(" ", 1) for line in net.succeed("cat /tmp/probe/*.prom").splitlines())

        def held(box):
            out = net.succeed(f"curl -sSk -u 'user@headscale.no:${user}' 'imaps://{WAN4}/{box}?ALL'")
            return re.search(r"SEARCH \d", out)

        net.succeed("mkdir /tmp/probe")
        never = probe("wrong")
        assert len(never) == 3 and set(never.values()) == {"0"}, never
        works = probe("${user}")
        assert works.keys() == never.keys() and "0" not in works.values(), works
        assert not held("INBOX") and not held("Junk%20Mail")
        assert probe("wrong") == works

    with subtest("smtp: outbound mail is signed and leaves as the public name and address"):
        net.succeed("systemctl start sink.service")
        net.wait_until_succeeds("nc -z 203.0.113.10 25")
        rc, out = smtp(f"smtps://{SVC4}", "boss@headscale.no", "a@example.org", "-u 'boss@headscale.no:${boss}'")
        assert rc == 0, out
        net.wait_until_succeeds("grep -q '^QUIT' /tmp/sink", timeout=120)
        out = net.succeed("cat /tmp/sink")
        for want in (f"peer {WAN4}", f"EHLO {PUBLIC}", "Subject: keep me", "a=rsa-sha256", "a=ed25519-sha256", "d=headscale.no"):
            assert want in out, out
        net.succeed("systemctl start echo-25.service")

    cli = "STALWART_URL=http://[::1]:8080 STALWART_USER=admin STALWART_PASSWORD='${admin}' stalwart-cli"

    # The queue gauge is not here: Stalwart exports it only with a valid licence.
    with subtest("metrics: closed without the password; a bounce is counted under the name the alert uses"):
        url = f"https://{PUBLIC}/metrics/prometheus"
        for auth in ("", "-u prometheus:wrong"):
            assert net.succeed(f"curl -sk {auth} -o /dev/null -w '%{{http_code}}' {url}").strip() == "401"
        rc, out = smtp(f"smtps://{SVC4}", "boss@headscale.no", "a@gone.example", "-u 'boss@headscale.no:${boss}'")
        assert rc == 0, out
        net.wait_until_succeeds(
            f"{get} -u prometheus:${metrics} {url} | grep '^stalwart_delivery_dsn_perm_fail_total [1-9]'", timeout=60
        )

    # Without a valid licence no model is called.
    with subtest("spam: score with Haiku and sample only high-confidence verdicts for training"):
        model = json.loads(mail.succeed(f"{cli} query AiModel --json"))
        spam = json.loads(mail.succeed(f"{cli} get SpamAi --json"))
        assert model["model"] == "claude-haiku-5-5", model
        assert spam["mode"] == "Automatic" and spam["tiers"]["0"]["modelId"] == model["id"], spam
        assert spam["webSearch"]["@type"] == "Disable", spam
        learn = spam["learn"]
        assert learn["@type"] == "Enable" and learn["sampleRate"] == 0.1, learn
        assert spam["verbalMedium"] < learn["minProbability"] == spam["verbalHigh"] == 0.9, spam
        # The bare test message above counts as spam.
        junk = f"imaps://{SVC4}/Junk%20Mail;MAILINDEX=1"
        net.wait_until_succeeds(f"curl -sSk -u 'boss@headscale.no:${boss}' '{junk}' | grep -q 'keep me'", timeout=60)

    with subtest("dkim: the zone file carries both public keys"):
        out = mail.succeed(f"{cli} query Domain --where name=headscale.no --fields dnsZoneFile --json")
        assert "k=rsa" in out and "k=ed25519" in out, out

    def zone_keys(domain):
        """The DKIM records Stalwart wants in the domain's DNS."""
        out = json.loads(mail.succeed(f"{cli} query Domain --where name={domain} --fields dnsZoneFile --json"))
        return re.findall(r"^\S+_domainkey\S+ IN TXT (?:\([^)]*\)|.*)", out["dnsZoneFile"], re.M)

    def send(sender, rcpt, subject):
        """One message from our own user, through submission."""
        net.succeed(f"printf 'From: {sender}\r\nTo: {rcpt}\r\nSubject: {subject}\r\n\r\nhello\r\n' >/tmp/mail")
        rc, out = smtp(f"smtps://{SVC4}", sender, rcpt, "-u 'user@headscale.no:${user}'")
        assert rc == 0, out

    def outside(name="moving"):
        """What a stranger gets on port 25 for an address in the moving domain."""
        return smtp(f"smtp://{WAN4}", "a@example.org", f"{name}@dalby.cc")

    def stranger(name):
        """A stranger's mail to the address reaches our user."""
        net.succeed(f"printf 'From: a@example.org\r\nSubject: stranger-{name}\r\n\r\nhello\r\n' >/tmp/mail")
        rc, out = outside(name)
        assert rc == 0, out
        retry(lambda _: here(f"stranger-{name}"), timeout_seconds=60)

    def queue():
        return [json.loads(line)["id"] for line in mail.succeed(f"{cli} query QueuedMessage --json").splitlines()]

    def left(subject):
        net.wait_until_succeeds(f"grep -q 'Subject: {subject}' /tmp/sink", timeout=60)
        return net.succeed("cat /tmp/sink")

    def here(subject):
        """Is the message in the user's own mailbox?"""
        return any(
            net.execute(
                f"curl -sSk -u 'user@headscale.no:${user}' 'imaps://{SVC4}/{box}?SUBJECT%20{subject}' | grep -q 'SEARCH [0-9]'"
            )[0] == 0
            for box in ("INBOX", "Junk%20Mail")
        )

    net.succeed("systemctl start sink.service")
    net.wait_until_succeeds("nc -z 203.0.113.10 25")

    with subtest("moving a domain: staged, its mail goes to the old provider although the alias exists"):
        keys = zone_keys("dalby.cc")
        assert len(keys) == 2 and "k=rsa" in str(keys) and "k=ed25519" in str(keys), keys
        account = mail.succeed(f"{cli} query Account --where name=user --fields aliases --json")
        assert "moving" in account, account
        send("user@headscale.no", "moving@dalby.cc", "staged")
        assert "RCPT TO:<moving@dalby.cc>" in left("staged")
        assert not here("staged")
        rc, out = outside()
        assert rc != 0 and "< 550 5.7.1 Relay not allowed." in out, out
        # Its keys do not sign before DNS has them.
        send("moving@dalby.cc", "a@example.org", "unsigned")
        assert "d=dalby.cc" not in left("unsigned")
        # By hand, as in /admin; the plan knows neither.
        dalby = json.loads(mail.succeed(f"{cli} query Domain --where name=dalby.cc --json"))["id"]
        users = json.dumps({"name": "list", "domainId": dalby, "recipients": {"user@headscale.no": True}})
        mail.succeed(
            f"{cli} update Domain {dalby} --field catchAllAddress=user@headscale.no",
            f"{cli} create MailingList --json {quote(users)}",
        )
        # The old provider is down: these wait in the queue until after the move.
        net.succeed("systemctl stop sink.service")
        for name in ("moving", "list", "nobody"):
            send("user@headscale.no", f"{name}@dalby.cc", f"queued-{name}")
        assert len(queue()) == 3

    with subtest("moving a domain: moved, its mail stays here while the MX is still the old one"):
        pid = mail.succeed("systemctl show -P MainPID stalwart")
        switch("moved")
        assert mail.succeed("systemctl show -P MainPID stalwart") == pid
        assert zone_keys("dalby.cc") == keys
        net.succeed("systemctl start sink.service")
        net.wait_until_succeeds("nc -z 203.0.113.10 25")
        send("user@headscale.no", "moving@dalby.cc", "local")
        retry(lambda _: here("local"), timeout_seconds=60)
        assert "Subject: local" not in net.succeed("cat /tmp/sink")
        # The list and the catch-all outlive the deploy.
        for name in ("moving", "list", "nobody"):
            stranger(name)
        for message in queue():
            mail.succeed(f"{cli} update QueuedMessage {message} --field nextRetry=2020-01-01T00:00:00Z")
        retry(lambda _: here("queued-moving"), timeout_seconds=60)
        # Lists and catch-alls resolve only when a message comes in, so these two bounce.
        retry(lambda _: queue() == [], timeout_seconds=60)
        assert not here("queued-list") and not here("queued-nobody")
        assert "Subject: queued" not in net.succeed("cat /tmp/sink")
        send("moving@dalby.cc", "a@example.org", "signed")
        assert left("signed").count("d=dalby.cc") >= 2
        net.wait_until_succeeds(
            f"{get} 'https://autoconfig.dalby.cc/mail/config-v1.1.xml?emailaddress=moving@dalby.cc' | grep -q '<hostname>{PUBLIC}<'",
            timeout=120,
        )

    with subtest("moving a domain: rolled back, its mail goes to the old provider again"):
        switch("direct")
        assert zone_keys("dalby.cc") == keys
        send("user@headscale.no", "moving@dalby.cc", "back")
        left("back")
        assert not here("back")
        rc, out = outside()
        assert rc != 0 and "< 550 5.7.1 Relay not allowed." in out, out
        # What came in while it was here stays readable.
        assert here("local") and here("stranger-nobody")

    net.succeed("systemctl start echo-25.service")
    net.succeed("printf 'From: boss@headscale.no\r\nSubject: keep me\r\n\r\nhello\r\n' >/tmp/mail")

    with subtest("switches: back off"):
        switch(None)
        ports(())

    inbox = f"curl -sSk -u 'boss@headscale.no:${boss}' imaps://{SVC4}/INBOX"
    net.succeed(f"{inbox} -T /tmp/mail")

    with subtest("storage: sanoid snapshots the dataset"):
        mail.succeed("systemctl start --wait sanoid.service")
        mail.succeed("zfs list -H -t snapshot -o name | grep -q '^rpool/data/stalwart@autosnap_.*_hourly$'")

    with subtest("restore: a deleted store comes back from restic with its mail"):
        mail.succeed(
            "restic-tjoda init",
            "systemctl start restic-backups-tjoda.service",
            "systemctl stop stalwart.service",
            "rm -r /var/lib/stalwart/db",
            "restic-tjoda restore latest:/run/backup/tjoda/stalwart --target /var/lib/stalwart --delete",
            "systemctl start stalwart.service",
        )
        net.wait_until_succeeds(f"{inbox}';MAILINDEX=1' | grep -q 'keep me'", timeout=60)

    with subtest("storage: no key at boot, Stalwart waits, then starts by itself"):
        mail.succeed("echo deny >/var/lib/setec-mode")
        mail.shutdown()
        mail.start()
        # Two tries: the rest of the boot has had its time.
        mail.wait_until_succeeds(
            "test $(journalctl -b -u zfs-key-rpool-data-stalwart | grep -c 'access denied') -ge 2", timeout=180
        )
        for unit in ("stalwart", "stalwart-provision"):
            found = mail.succeed(f"systemctl show -P ActiveState {unit}").strip()
            assert found == "inactive", f"{unit} is {found}"
        mail.fail("mountpoint /var/lib/stalwart")
        mail.succeed('test -z "$(find /var/lib/stalwart -type f)"')
        mail.succeed("rm /run/setec-mode")
        mail.wait_for_unit("stalwart-provision.service", timeout=180)
        mail.succeed("systemctl is-active stalwart.service")
        net.wait_until_succeeds(f"{inbox}';MAILINDEX=1' | grep -q 'keep me'", timeout=120)
  '';
}
