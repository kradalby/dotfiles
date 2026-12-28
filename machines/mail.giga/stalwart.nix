{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  module = "${inputs.nixpkgs-stalwart-module}/nixos/modules/services/mail/stalwart";
  tls = "/var/lib/stalwart-tls";
  # The unit's CacheDirectory. In the default /tmp, files nobody loads for ten days are cleaned away.
  apps = "/var/cache/stalwart";
  tailnetName = "stalwart.dalby.ts.net";
  publicName = "mail.kradalby.no";
  metrics = config.age.secrets ? stalwart-metrics;
  # A domain that moves here. Not enabled, Stalwart makes its DKIM keys but treats it as another
  # server's: our users' mail for it goes to its MX. README: Moving a domain.
  moving = name: enable: {
    inherit name enable;
    # The certificate names point here only after the move.
    certificateManagement =
      if enable then
        {
          "@type" = "Automatic";
          acmeProviderId = "#letsencrypt";
          subjectAlternativeNames = [
            "autoconfig"
            "autodiscover"
          ];
        }
      else
        { "@type" = "Manual"; };
    dnsManagement."@type" = "Manual";
    dkimManagement."@type" = "Automatic";
  };
in
{
  # The Stalwart 1.x module from nixpkgs PR #552103, until it is merged.
  disabledModules = [ "services/mail/stalwart.nix" ];
  imports = [
    "${module}/default.nix"
    "${module}/provision.nix"
  ];

  # The module's manual chapter has no redirects in our nixpkgs, so the manual fails to build.
  documentation.nixos.enable = false;

  age.secrets.stalwart-admin.file = ../../secrets/stalwart-admin.age;
  age.secrets.stalwart-license.file = ../../secrets/stalwart-license.age;
  age.secrets.stalwart-anthropic-key.file = ../../secrets/stalwart-anthropic-key.age;
  # Until the file exists, the metrics endpoint is off (README: Metrics).
  age.secrets.stalwart-metrics = lib.mkIf (builtins.pathExists ../../secrets/stalwart-metrics.age) {
    file = ../../secrets/stalwart-metrics.age;
  };

  services.stalwart = {
    enable = true;
    package = pkgs.stalwart-mail;
    stateVersion = "26.11";
    # The web login works on this one name only.
    url = "https://${publicName}";
    # TODO: off once provisioning works without it; the recovery admin skips allowedIps and 2FA.
    # https://github.com/NixOS/nixpkgs/pull/552103#issuecomment-7680937826
    admin = {
      enable = true;
      username = "admin";
    };
    credentials.admin = config.age.secrets.stalwart-admin.path;
    credentials.license = config.age.secrets.stalwart-license.path;
    credentials.anthropic = config.age.secrets.stalwart-anthropic-key.path;
    credentials.metrics = lib.mkIf metrics config.age.secrets.stalwart-metrics.path;

    provision = {
      enable = true;
      enterprise = true;
      package = pkgs.stalwart-mail-cli;
      urls = [ "http://[::1]:8080" ];
      singletons = {
        SystemSettings = {
          defaultHostname = publicName;
          defaultDomainId = "#pilot";
          # Advertised to mail clients; the default adds POP3 and ManageSieve, which are closed.
          services = lib.genAttrs [
            "caldav"
            "carddav"
            "imap"
            "jmap"
            "smtp"
            "webdav"
          ] (_: { });
        };
        DnsResolver = {
          "@type" = "Custom";
          servers = [
            {
              address = "127.0.0.1";
              port = 53;
              protocol = "udp";
            }
            # Without TCP there is no retry for truncated answers and no DANE.
            {
              address = "127.0.0.1";
              port = 53;
              protocol = "tcp";
            }
          ];
        };
        # Apple and Outlook accounts set themselves up from address and password only over Exchange.
        Exchange.enable = true;
        # Unset, these fetch from GitHub on every start.
        Asn."@type" = "Disabled";
        SpamSettings.spamFilterRulesUrl = "file://${
          pkgs.runCommand "spam-rules.json" { } "gunzip -c ${inputs.stalwart-spam-rules} > $out"
        }";
        Enterprise.licenseKey = {
          "@type" = "File";
          filePath = "/run/credentials/stalwart.service/license";
        };
        SpamAi = {
          "@type" = "Enable";
          mode = "Automatic";
          learn = {
            "@type" = "Enable";
            # Haiku reports confidence in words. Only "high" reaches 0.9.
            minProbability = 0.9;
            sampleRate = 0.1;
          };
          tiers = [ { modelId = "#haiku"; } ];
        };
      }
      // lib.optionalAttrs metrics {
        # Served on every HTTP listener, the public one too, so never without the password.
        Metrics = {
          prometheus = {
            "@type" = "Enabled";
            authUsername = "prometheus";
            authSecret = {
              "@type" = "File";
              filePath = "/run/credentials/stalwart.service/metrics";
            };
          };
        };
      };
      objects = {
        NetworkListener = {
          reconcile = true;
          match = [ "name" ];
          objects = {
            provision = {
              name = "provision";
              protocol = "http";
              bind = [ "[::1]:8080" ];
            };
            smtp = {
              name = "smtp";
              protocol = "smtp";
              bind = [ "[::]:25" ];
            };
            submissions = {
              name = "submissions";
              protocol = "smtp";
              bind = [ "[::]:465" ];
              implicitTls = true;
            };
            imaps = {
              name = "imaps";
              protocol = "imap";
              bind = [ "[::]:993" ];
              implicitTls = true;
            };
            https = {
              name = "https";
              protocol = "http";
              bind = [ "[::]:443" ];
              implicitTls = true;
            };
          };
        };
        AcmeProvider = {
          match = [ "directory" ];
          objects.letsencrypt = {
            description = "Let's Encrypt";
            directory = "https://acme-v02.api.letsencrypt.org/directory";
            challengeType = "TlsAlpn01";
            contact = [ "postmaster@headscale.no" ];
          };
        };
        Domain = {
          reconcile = true;
          match = [ "name" ];
          objects.pilot = {
            name = "headscale.no";
            certificateManagement = {
              "@type" = "Automatic";
              acmeProviderId = "#letsencrypt";
              # Bare names get the domain appended.
              subjectAlternativeNames = [
                publicName
                "autoconfig"
                "autodiscover"
              ];
            };
            dnsManagement."@type" = "Manual";
            # One RSA-2048 and one Ed25519 key; manual DNS keeps them from rotating.
            dkimManagement."@type" = "Automatic";
          };
          objects.dalby = moving "dalby.cc" true;
          objects.kradalby = moving "kradalby.no" true;
          objects.fap = moving "fap.no" true;
          objects.kavik = moving "kavik.no" true;
          objects.klatrerosen = moving "klatrerosen.no" true;
        };
        AiModel = {
          match = [ "name" ];
          objects.haiku = {
            "@type" = "Anthropic";
            name = "haiku";
            model = "claude-haiku-5-5";
            reasoning = "Low";
            # Leaves room for the one retry within the SpamAi deadline.
            timeout = 4500;
            apiKey = {
              "@type" = "File";
              filePath = "/run/credentials/stalwart.service/anthropic";
            };
          };
        };
        Certificate = {
          match = [ "certificate" ];
          objects.tailscale = {
            certificate = {
              "@type" = "File";
              filePath = "${tls}/cert.pem";
            };
            privateKey = {
              "@type" = "File";
              filePath = "${tls}/key.pem";
            };
          };
        };
        Application = {
          match = [ "description" ];
          objects.webui = {
            description = "Stalwart Web Interface";
            enable = true;
            resourceUrl = "file://${inputs.stalwart-webui}";
            unpackDirectory = apps;
            urlPrefix = [
              "/admin"
              "/account"
            ];
          };
          objects.webmail = {
            description = "Bulwark Webmail";
            enable = true;
            resourceUrl = "file://${inputs.bulwark-webmail}";
            unpackDirectory = apps;
            urlPrefix = [ "/webmail" ];
          };
        };
        # Not set as the Application's oauthClientId: that makes it first-party, with full access to the account.
        OAuthClient = {
          match = [ "clientId" ];
          objects.webmail-client = {
            # Bulwark's built-in id.
            clientId = "bulwark-webmail";
            description = "Bulwark Webmail";
            redirectUris = [ "https://${publicName}/webmail/" ];
            scopes = [
              "mail"
              "contacts"
              "calendars"
              "files"
            ];
          };
        };
        Tracer = {
          reconcile = true;
          match = [ "@type" ];
          objects.journal = {
            "@type" = "Journal";
            enable = true;
            level = "info";
          };
        };
      };
    };
  };
  # Beats the fleet stalwart-cli the module installs.
  environment.systemPackages = [ (lib.hiPrio pkgs.stalwart-mail-cli) ];

  # Stalwart reads certificate files only at start.
  systemd.services.stalwart-tailscale = {
    wantedBy = [ "stalwart.service" ];
    before = [ "stalwart.service" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "tailscaled.service"
      "tailscaled-autoconnect.service"
      "tailscaled-serve-config.service"
    ];
    startAt = "daily";
    path = [
      config.services.tailscale.package
      pkgs.iproute2
      pkgs.jq
    ];
    serviceConfig = {
      Type = "oneshot";
      # The addresses and the name arrive once the tailnet approves this host.
      Restart = "on-failure";
      RestartSec = "30s";
    };
    script = ''
      # On lo they outlive tailscaled restarts and are not picked as source for new connections.
      ips=$(tailscale status --json --peers=false | jq -er '.Self.CapMap["service-host"][]["svc:stalwart"][]')
      for ip in $ips; do ip addr replace "$ip" dev lo; done
      install -d -m 0750 -g stalwart ${tls}
      old=$(cat ${tls}/cert.pem 2>/dev/null || true)
      tailscale cert --cert-file ${tls}/cert.pem --key-file ${tls}/key.pem ${tailnetName}
      chgrp stalwart ${tls}/cert.pem ${tls}/key.pem
      chmod 0640 ${tls}/cert.pem ${tls}/key.pem
      [ "$old" = "$(cat ${tls}/cert.pem)" ] || systemctl --no-block try-restart stalwart.service
    '';
  };

  # DNS blocklists refuse public resolvers, and Stalwart does not recurse.
  # It also checks at start whether the resolver validates DNSSEC.
  systemd.services.stalwart.after = [ "unbound.service" ];
  # A deploy restarts only active units; without this a changed plan waits for the next Stalwart restart.
  systemd.services.stalwart-provision.serviceConfig.RemainAfterExit = true;
  services.unbound = {
    enable = true;
    resolveLocalQueries = false;
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    443
    465
    993
  ];
}
