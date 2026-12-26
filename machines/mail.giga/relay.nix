# Fallback for Gmail, Apple and Microsoft inboxes that junk our mail: send it
# through gw.giga, and from there Gigahost's filter. When and how: README,
# Relay for the big providers.
{ config, lib, ... }:
let
  relay = config.mail.gigahostRelay;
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
  options.mail.gigahostRelay = lib.mkOption {
    type = lib.types.nullOr lib.types.bool;
    default = null;
    description = ''
      Send mail for the big consumer providers through Gigahost. `null` leaves
      the relay out of the plan. Stalwart keeps a setting that leaves the plan,
      so once it was `true`, only `false` switches it off.
    '';
  };

  config = lib.mkIf (relay != null) {
    services.stalwart.provision = {
      objects.MtaRoute = {
        match = [ "name" ];
        objects.gigahost = {
          "@type" = "Relay";
          name = "gigahost";
          # gw.giga on the tailnet, where WireGuard encrypts. Not smtp.fap.no: a
          # forged DNS answer would get our mail in clear.
          host = "100.88.67.70";
          port = 25;
          implicitTls = false;
        };
      };
      # Stalwart's default, plus the relay rule.
      singletons.MtaOutboundStrategy.route = {
        match = [
          {
            "if" = "is_local_domain(rcpt_domain)";
            "then" = "'local'";
          }
        ]
        # Forwarded mail stays direct: the filter can break a DKIM signature, and
        # it is all that mail has. Larger mail is over the relay's size limit.
        ++ lib.optional relay {
          "if" = "source == 'authenticated' && size < 10000000 && (${toRecipients})";
          "then" = "'gigahost'";
        };
        "else" = "'mx'";
      };
    };
  };
}
