{ pkgs, ... }: {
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

  # Adopt the native prefix only. The Intel installation still owns older apps.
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

  services.openssh = {
    enable = true;
    extraConfig = ''
      PermitRootLogin no
      AuthenticationMethods publickey
      AllowUsers kristine@100.74.95.104 kristine@fd7a:115c:a1e0::e33b:5f69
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
