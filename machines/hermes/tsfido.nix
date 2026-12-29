{ inputs, ... }:
{
  # A security key plugged into a Mac of the owner, as a virtual key for the
  # browser here. The Mac asks before each use, and the tailnet policy says
  # which Mac may attach.
  imports = [ inputs.tsfido.nixosModules.default ];

  # System service, not the user one: hermes then needs no /dev/uhid, which
  # could type into its own desktop, and cannot take the port.
  services.tsfido.enable = true;

  users.users.hermes.extraGroups = [ "tsfido" ];
}
