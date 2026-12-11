{ lib, machine, ... }:
{
  homebrew = {
    enable = true;

    taps = [
      "anomalyco/tap"
    ];

    onActivation = {
      cleanup = "zap"; # zap;
      autoUpdate = true;
      upgrade = true;
      # TODO: drop once nix-darwin PR #1789 lands (adds --force-cleanup itself).
      # Homebrew brew@e0d818b made `bundle --cleanup` prompt unless --force-cleanup
      # is passed, breaking onActivation.cleanup during non-interactive activation.
      # https://github.com/nix-darwin/nix-darwin/issues/1787
      extraFlags = [ "--force-cleanup" ];
    };

    brews = [
      # cdrkit in nixpkgs is only available for Linux
      "cdrtools"

      # exiftrans is a part of a linux only nix pkgs
      "exiftran"

      # PAM module to make TouchID sudo work in tmux
      "pam-reattach"

      # Incus isnt buildable from nixpkgs for macOS
      "incus"

      # Terminal notifications for done.fish integration
      "terminal-notifier"
    ];

    casks = [
      # Must have
      "1password"
      "1password-cli"
      "firefox"
      "google-chrome"
      "safari-technology-preview"
      "rectangle" # window manager
      "ghostty" # GPU-accelerated terminal
      "secretive" # Secure Enclave SSH agent
      "shottr" # fast screenshot tool
      "the-unarchiver"
      "obsidian" # knowledge base
      "zed@preview" # preview build of Zed editor
      "visual-studio-code" # slow editor with PR review
      "maccy" # clipboard manager
      "finicky" # rules-based browser chooser

      # Messages
      "signal" # secure messenger
      "discord" # community chat

      # Productivity
      "balenaetcher" # USB/imager tool
      "gas-mask" # hosts file manager
      "geotag-photos-pro" # photo geotagging
      "remote-desktop-manager"
      "transmit" # SFTP/file transfer client

      # Quiz
      "youtube-to-mp3"
      "audacity" # audio editor

      # Media & play
      "handbrake-app" # video transcoder
      "iina" # modern video player
      "vlc" # swiss-army media player
      "openttd" # Transport Tycoon game
      "steam" # game launcher
      "calibre" # book management

      # AI & experiments
      "claude" # Anthropic desktop client
      "chatgpt"
    ]
    ++ lib.optional (machine.hostname != "kratail2") "ollama-app";

    # masApps disabled: mas + Spotlight indexing is unreliable,
    # causing brew bundle to re-install all apps on every run.
    # masApps = {
    #   "1Password for Safari" = 1569813296;
    #   "Amphetamine" = 937984704;
    #   "Boop" = 1518425043;
    #   "Discovery" = 1381004916;
    #   "Disk Speed Test" = 425264550;
    #   "Key Codes" = 414568915;
    #   "MQTT Explorer" = 1455214828;
    #   "Patterns" = 429449079;
    #   "Pixelmator Pro" = 1289583905;
    #   "Refined GitHub" = 1519867270;
    #   "TestFlight" = 899247664;
    #   "WhatsApp" = 310633997;
    #   "Wunderbar" = 6479203386;
    #   "Xcode" = 497799835;
    #   "Yubico Authenticator" = 1497506650;
    # };
  };
}
