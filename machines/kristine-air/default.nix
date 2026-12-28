{ pkgs, lib, ... }:
let
  # The Mac is reachable over LAN as well as Tailscale.
  deployer = [
    "100.74.95.104"
    "fd7a:115c:a1e0::e33b:5f69"
  ];
  logins = user: map (ip: "${user}@${ip}") deployer;
in
{
  nixpkgs.hostPlatform = "aarch64-darwin";
  system.primaryUser = "kristine";
  system.stateVersion = 7;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  environment.systemPackages = with pkgs; [
    nh
    git
    ncdu
  ];

  # Preserve existing apps and their data on every activation.
  homebrew = {
    enable = true;
    prefix = "/opt/homebrew";
    casks = [
      "chatgpt"
      "onlyoffice"
    ];
    onActivation = {
      cleanup = "none";
      autoUpdate = false;
      upgrade = false;
    };
  };

  users.knownUsers = [ "nixdeploy" ];
  users.users.nixdeploy = {
    uid = 498;
    home = "/Users/nixdeploy";
    createHome = true;
    shell = "/bin/bash";
    openssh.authorizedKeys.keys = [
      ''restrict,from="${lib.concatStringsSep "," deployer}" ${lib.removeSuffix "\n" (builtins.readFile ./deploy.pub)}''
    ];
  };

  # Darwin activation is root-equivalent. Only this dedicated key holder may
  # request it. Require a fixed --out-link and no arbitrary Nix arguments.
  # nh passes HOME, USER and NH_PRESERVE_ENV=0 in random order.
  security.sudo.extraConfig = ''
    Defaults:nixdeploy secure_path="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    nixdeploy ALL=(root) NOPASSWD: /usr/bin/env ^(HOME=/var/root |USER=nixdeploy |NH_PRESERVE_ENV=0 ){3}/run/current-system/sw/bin/nh __privileged [{]"log_level":"info","op":[{]"DarwinActivate":[{]"system":"/Users/nixdeploy/result","activate":true,"nix_args":[[][]][}][}][}]$
  '';

  services.openssh = {
    allowUsers = [
      "kristine"
      "nixdeploy"
    ];
    enable = true;
    extraConfig = ''
      PermitRootLogin no
      AuthenticationMethods publickey
      AllowUsers ${lib.concatStringsSep " " (logins "kristine" ++ logins "nixdeploy")}
    '';
  };

  launchd.user.agents.timemachine-report.serviceConfig = {
    ProgramArguments = [
      "${pkgs.python3}/bin/python3"
      "-I"
      "${./report.py}"
    ];
    RunAtLoad = true;
    StartInterval = 1800;
    ProcessType = "Background";
  };
}
