# Fallback for Gmail, Apple and Microsoft inboxes that junk our mail: send it
# through SMTP2GO. When and how: README, Relay for the big providers.
{ config, lib, ... }:
let
  relay = config.mail.smtp2goRelay;
  # Takes mail on servers in the EU and UK only.
  host = "mail-eu.smtp2go.com";
  recipients = [
    "gmail.com"
    "googlemail.com"
    "icloud.com"
    "me.com"
    "mac.com"
    "outlook.com"
    "hotmail.com"
    "live.com"
    "msn.com"
  ];
  toRecipients = lib.concatMapStringsSep " || " (domain: "rcpt_domain == '${domain}'") recipients;
in
{
  options.mail.smtp2goRelay = lib.mkOption {
    type = lib.types.nullOr lib.types.bool;
    default = null;
    description = ''
      Send mail for the big consumer providers through SMTP2GO. `null` leaves
      the relay out of the plan. Stalwart keeps a setting that leaves the plan,
      so once it was `true`, only `false` switches it off.
    '';
  };

  config = lib.mkIf (relay != null) {
    age.secrets = lib.mkIf relay { smtp2go.file = ../../secrets/smtp2go.age; };
    services.stalwart = {
      credentials = lib.mkIf relay { smtp2go = config.age.secrets.smtp2go.path; };
      provision.objects.MtaRoute = {
        match = [ "name" ];
        objects.smtp2go = {
          "@type" = "Relay";
          name = "smtp2go";
          inherit host;
          port = 465;
          implicitTls = true;
          # A stored route whose secret file is gone fails every later deploy.
          auth =
            if relay then
              {
                "@type" = "Basic";
                username = "mail-giga";
                secret = {
                  "@type" = "File";
                  filePath = "/run/credentials/stalwart.service/smtp2go";
                };
              }
            else
              { "@type" = "None"; };
        };
      };
      # Stalwart's defaults, plus the first `tls` rule and the relay rule.
      provision.singletons.MtaOutboundStrategy = {
        route = {
          match = [
            {
              "if" = "is_local_domain(rcpt_domain)";
              "then" = "'local'";
            }
          ]
          # SMTP2GO refuses senders outside our domains, so forwarded mail stays direct.
          ++ lib.optional relay {
            "if" = "source == 'authenticated' && (${toRecipients})";
            "then" = "'smtp2go'";
          };
          "else" = "'mx'";
        };
        tls = {
          match =
            # The next rule retries without checking the certificate, and the relay gets our password.
            lib.optional relay {
              "if" = "mx == '${host}'";
              "then" = "'default'";
            }
            ++ [
              {
                "if" = "retry_num > 0 && last_error == 'tls'";
                "then" = "'invalid-tls'";
              }
            ];
          "else" = "'default'";
        };
      };
    };
  };
}
