{
  description = "kradalby's system config";

  # No flake-level nixConfig: it only applies with accept-flake-config, which
  # we keep off (see common/nix.nix). Caches belong in nix.settings on the
  # hosts that need them.

  # Inputs are tack pins (.tack/pins.toml); `tack update` moves them.
  outputs =
    { self, ... }@args:
    let
      inputs = (import ./.tack) { overrides = args.tackOverrides or { }; } // {
        inherit self;
      };
      inherit (inputs)
        nixpkgs-stable
        darwin
        home-manager
        flake-utils
        ;
      fixupsOverlay = final: prev: {
        # golink's own flake imports nixpkgs without overlays, so it cannot see
        # our Go. Rebuild it here.
        golink = final.buildGoPinnedModule {
          pname = "golink";
          version = inputs.golink.shortRev or "dev";
          src = inputs.golink;
          vendorHash = prev.lib.fileContents "${inputs.golink}/go.mod.sri";
          ldflags =
            let
              tsVersion = builtins.head (
                builtins.match ".*tailscale.com v([0-9]+\\.[0-9]+\\.[0-9]+-?[a-zA-Z]?).*" (
                  builtins.readFile "${inputs.golink}/go.mod"
                )
              );
            in
            [
              "-w"
              "-s"
              "-X tailscale.com/version.longStamp=${tsVersion}"
              "-X tailscale.com/version.shortStamp=${tsVersion}"
            ];
        };

        # 0.5.19 stops replicating uncommitted WAL frames after a writer crash
        # (benbjohnson/litestream#1581). Drop once stable ships >= 0.5.19.
        litestream = prev.unstable.litestream;
      };

      overlay-pkgs = final: _: {
        unstable = import inputs.nixpkgs-unstable {
          system = final.stdenv.hostPlatform.system;
          config = {
            allowUnfree = true;
          };
          overlays = [ (import ./pkgs/overlays { inherit inputs; }) ];
        };
        master = import inputs.nixpkgs-master {
          system = final.stdenv.hostPlatform.system;
          config = {
            allowUnfree = true;
          };
          overlays = final.lib.optionals (final.stdenv.hostPlatform.system == "x86_64-linux") [
            (_: prev: {
              codex = prev.callPackage ./pkgs/overlays/codex-release.nix {
                src = inputs.codex-release;
                inherit (inputs._meta.codex-release) version;
              };
            })
          ];
        };
      };

      overlays = with inputs; [
        overlay-pkgs
        headscale.overlays.default
        golink.overlays.default
        krapage.overlays.default
        golinkdiff.overlays.default
        hvor.overlays.default
        tasmota-exporter.overlays.default
        homewizard-p1-exporter.overlays.default
        ghdl.overlays.default
        asparges.overlays.default
        # Adds `munin-gallery` (binary `munin`), x86_64-linux only.
        munin.overlays.default
        # After the input overlays: it replaces packages they define.
        fixupsOverlay
        (import ./pkgs/overlays { inherit inputs; })
        (
          final: prev:
          let
            system = prev.stdenv.hostPlatform.system;
          in
          {
            neovim = final.neovim-kradalby;
            tailscale = tailscale.packages."${system}".tailscale;
            tack = inputs.tack.packages."${system}".tack;
            # Named apart from nixpkgs' rex, an unrelated automation tool.
            rex-cli = inputs.rex.packages."${system}".rex;
            # The stub `rex skill setup` writes, so `rex skill status` reads current.
            # It asks the installed rex for the guide, which tracks that version.
            rex-skill = final.runCommand "rex-skill" { } ''
              export HOME=$TMPDIR REX_AUTOSTART=0
              ${final.rex-cli}/bin/rex skill setup --agent claude >/dev/null
              install -Dm644 $HOME/.claude/skills/rex/SKILL.md $out/SKILL.md
            '';
            ai-plugins = import ./home/ai-plugins.nix {
              inherit inputs;
              pkgs = final;
            };
            claude-plugins = final.ai-plugins.claude;
            nefit-homekit = inputs.nefit-homekit.packages."${system}".default;
            tasmota-homekit = inputs.tasmota-homekit.packages."${system}".default;
            z2m-homekit = inputs.z2m-homekit.packages."${system}".default;
          }
        )
      ];

      box = import ./lib/box.nix {
        pkgs = nixpkgs-stable;
        inherit inputs overlays;
        lib = nixpkgs-stable.lib;
        # Plain string, not mkIf: a dirty tree gets an explicit DIRTY marker in
        # system.configurationRevision instead of silently reporting null.
        rev = if self ? rev then self.rev else "DIRTY";
      };
    in
    {
      nixosModules.sqlite-backup = ./modules/sqlite-backup;
      nixosModules.sqlite-backup-monitoring = ./modules/sqlite-backup/monitoring.nix;

      nixosConfigurations =
        let
          hosts = {
            "core.oracldn" = box.nixosBox {
              arch = "aarch64-linux";
              name = "core.oracldn";
              modules = with inputs; [
                headscale.nixosModules.default
                golink.nixosModules.default
                tasmota-exporter.nixosModules.default
                homewizard-p1-exporter.nixosModules.default
                ghdl.nixosModules.default
                asparges-beta.nixosModules.default
              ];
            };

            "dev.oracfurt" = box.nixosBox {
              arch = "aarch64-linux";
              name = "dev.oracfurt";
              modules = with inputs; [
                tsidp.nixosModules.default
              ];
            };

            "home.ldn" = box.nixosBox {
              arch = "x86_64-linux";
              name = "home.ldn";
              modules = with inputs; [
                nefit-homekit.nixosModules.default
                tasmota-homekit.nixosModules.default
                z2m-homekit.nixosModules.default
              ];
            };

            # "rpi.vetle" = box.nixosBox {
            #   arch = "aarch64-linux";
            #   name = "home.ldn";
            # };

            "dev.ldn" = box.nixosBox {
              arch = "x86_64-linux";
              homeBase = home-manager;
              name = "dev.ldn";
              # Builds the fleet's deploys.
              buildOnTarget = true;
            };

            rpisc = box.nixosBox {
              arch = "aarch64-linux";
              name = "rpisc";
            };

            # Parked. Unevaluated, so it may rot: restore by reverting the
            # "rpi5: park" commit, which also brings back its CI job, garnix
            # exclude, inference probe and alert.
            # "rpi5.ldn" = box.nixosBox {
            #   arch = "aarch64-linux";
            #   # AI tools + userland (home/ai.nix) come with home-manager, same
            #   # as the other workstation-class hosts. The SD image stays a bare
            #   # bootstrap; everything above that is deployed here.
            #   homeBase = home-manager;
            #   name = "rpi5.ldn";
            #   # First deploy, before it joins tailscale:
            #   #   nh os switch . -H rpi5.ldn --target-host root@10.65.0.196
            #   modules = with inputs; [
            #     # raspberry-pi-5 modules consume nixos-raspberrypi as a
            #     # module argument (normally set by the flake's own
            #     # lib.nixosSystem via specialArgs). box.nixosBox calls
            #     # plain nixpkgs.lib.nixosSystem so we wire the arg in.
            #     ({ ... }: { _module.args.nixos-raspberrypi = nixos-raspberrypi; })
            #     nixos-raspberrypi.nixosModules.raspberry-pi-5.base
            #     nixos-raspberrypi.nixosModules.raspberry-pi-5.page-size-16k
            #     nixos-raspberrypi.nixosModules.nixpkgs-rpi
            #     nixos-raspberrypi.nixosModules.trusted-nix-caches
            #     (
            #       { ... }:
            #       {
            #         nixpkgs.overlays = [
            #           nixos-raspberrypi.overlays.bootloader
            #           nixos-raspberrypi.overlays.vendor-kernel
            #           nixos-raspberrypi.overlays.vendor-firmware
            #           nixos-raspberrypi.overlays.kernel-and-firmware
            #           nixos-raspberrypi.overlays.vendor-pkgs
            #         ];
            #       }
            #     )
            #   ];
            # };

            "storage.ldn" = box.nixosBox {
              arch = "x86_64-linux";
              name = "storage.ldn";
              modules = with inputs; [
                tsrestic.nixosModules.default
              ];
            };

            "ts1p.ldn" = box.nixosBox {
              arch = "x86_64-linux";
              name = "ts1p.ldn";
              modules = with inputs; [
                ts1p.nixosModules.default
              ];
            };

            # Second ts1p, on core.giga (IncusOS).
            "ts1p.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "ts1p.giga";
              modules = with inputs; [
                ts1p.nixosModules.default
                tsjit.nixosModules.default
              ];
            };

            # MCPHub and mcp-gate, on core.giga (IncusOS).
            "mcp.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "mcp.giga";
              modules = with inputs; [
                mcp-gate.nixosModules.default
              ];
            };

            # Gateway VM on core.giga (IncusOS); routes IPv4. Interfaces, NAT and DHCP
            # come from machines/gw.giga/network.json.
            "gw.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "gw.giga";
            };

            # Base VM on core.giga (IncusOS) for headscale.
            "headscale.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "headscale.giga";
            };

            # VM on core.giga (IncusOS) for public web apps behind gw.giga.
            "web.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "web.giga";
              modules = with inputs; [
                asparges.nixosModules.default
                hvor.nixosModules.default
                krapage.nixosModules.default
              ];
            };

            # Second dev box on core.giga (IncusOS), beside dev.ldn.
            "dev.giga" = box.nixosBox {
              arch = "x86_64-linux";
              homeBase = home-manager;
              name = "dev.giga";
              # Agents build locally.
              buildOnTarget = true;
            };

            # Deploys the fleet and applies tofu, on core.giga (IncusOS).
            "deploy.giga" = box.nixosBox {
              arch = "x86_64-linux";
              homeBase = home-manager;
              name = "deploy.giga";
              # Assembles what CI does not push: previews and dev shells.
              buildOnTarget = true;
            };

            # Storage VM on core.giga (IncusOS): the restic server for Jottacloud.
            "storage.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "storage.giga";
              modules = with inputs; [
                tsrestic.nixosModules.default
              ];
            };

            # Hermes Agent personal assistant with a VNC-shared desktop. Home
            # Manager only for the hermes user, not kradalby's userland.
            hermes = box.nixosBox {
              arch = "x86_64-linux";
              name = "hermes";
              modules = [ home-manager.nixosModules.home-manager ];
            };

            # Remote backup / syncthing mirror at bassan (Sebastian's house);
            # the old lenovo.ldn dummy box repurposed. Bare-metal, ZFS data pool.
            "storage.bassan" = box.nixosBox {
              arch = "x86_64-linux";
              name = "storage.bassan";
            };

            "core.tjoda" = box.nixosBox {
              arch = "x86_64-linux";
              name = "core.tjoda";
              modules = with inputs; [
                hugin.nixosModules.default
              ];
            };

            # gigabuilder: bare-metal Incus VM host + tsnixcache cache.
            "gigabuilder" = box.nixosBox {
              arch = "x86_64-linux";
              name = "gigabuilder";
              # No upstream builder to offload to, so build on the target (32 cores).
              buildOnTarget = true;
              # Bootstrap by IP: --target-host root@194.32.107.146
              modules = with inputs; [
                tsnixcache.nixosModules.tsnixcache
              ];
            };

            # garnix CI: Incus VM on gigabuilder; the host is its remote nix builder.
            "garnix" = box.nixosBox {
              arch = "x86_64-linux";
              name = "garnix";
              modules = with inputs; [
                garnixlogs.nixosModules.default
              ];
              # Bootstrap by IP: --target-host root@10.68.10.10
            };

            # Mail VM on core.giga (IncusOS); see machines/mail.giga/README.md.
            "mail.giga" = box.nixosBox {
              arch = "x86_64-linux";
              name = "mail.giga";
            };
          };
        in
        # Duplicate each host under its tailnet name (dev.ldn -> dev-ldn), so
        # `nh os switch --target-host root@dev-ldn` picks its config without -H.
        hosts
        // builtins.listToAttrs (
          map (n: {
            name = builtins.replaceStrings [ "." ] [ "-" ] n;
            value = hosts.${n};
          }) (builtins.attrNames hosts)
        );

      # nh darwin switch . -H <host>
      darwinConfigurations =
        let
          kratail2Machine = {
            arch = "aarch64-darwin";
            username = "kradalby";
            hostname = "kratail2";
            homeDir = /Users/kradalby;
          };
          kratail2Modules = [ ];

          krairMachine = {
            arch = "aarch64-darwin";
            username = "kradalby";
            hostname = "krair";
            homeDir = /Users/kradalby;
          };
          rosetta = inputs.nix-rosetta-builder.darwinModules.default;
        in
        {
          kratail2 = box.macBox kratail2Machine darwin home-manager (kratail2Modules ++ [ rosetta ]);
          krair = box.macBox krairMachine darwin home-manager [ rosetta ];
          kristine-air = darwin.lib.darwinSystem { modules = [ ./machines/kristine-air ]; };
        };

      homeConfigurations = {
        "ubuntu@kradalby-llm" = home-manager.lib.homeManagerConfiguration {
          pkgs = self.nixosConfigurations."dev.ldn".pkgs;
          modules = [
            inputs.nix-index-database.homeModules.nix-index
            (import ./home/rex-personal.nix { inherit inputs; })
            ./machines/kradalby-llm
          ];
          extraSpecialArgs = {
            inherit inputs;
          };
        };
      };
    }
    // flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-darwin" ] (
      system:
      let
        pkgs = import nixpkgs-stable { inherit overlays system; };

        # Single formatter entrypoint (`nix fmt` / the treefmt devShell binary).
        # prettier + shfmt are custom formatters pinned to the exact args the old
        # per-tool hooks used (prettier: markdown only; shfmt: -i 2 -ci), so
        # switching to treefmt reformats nothing.
        treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";
          # nixfmt: the standard Nix formatter (RFC 166).
          programs.nixfmt.enable = true;
          # Go: gofumpt fleet-wide per docs/conventions/nix.md.
          programs.gofumpt.enable = true;
          settings.formatter = {
            prettier = {
              command = "${pkgs.prettier}/bin/prettier";
              options = [ "--write" ];
              includes = [ "*.md" ];
            };
            shfmt = {
              command = "${pkgs.shfmt}/bin/shfmt";
              options = [
                "-w"
                "-i"
                "2"
                "-ci"
              ];
              includes = [
                "*.sh"
                "*.bash"
              ];
            };
          };
        };
        # Give each Mac its own evaluation budget without building Darwin closures on Linux.
        darwinChecks = pkgs.lib.mapAttrs' (name: host: {
          name = "darwin-${name}";
          value =
            assert pkgs.lib.isString host.system.drvPath;
            pkgs.runCommand "darwin-${name}-eval" { } "touch $out";
        }) self.darwinConfigurations;

        # `nix flake check` / CI: unit tests for every deployed alert rule
        # (incl. the sloth-generated burn-rate rules) and a VM test of the
        # prometheus → alertmanager → webhook delivery pipeline.
        linuxChecks = {
          kristine-air = import ./machines/kristine-air/check.nix { inherit pkgs self; };
          ai-plugins = import ./checks/ai-plugins { inherit pkgs; };
          claude-plugins = import ./checks/claude-plugins { inherit pkgs; };
          codex-session-env = import ./checks/codex-session-env { inherit pkgs; };
          mcp-servers = import ./checks/mcp-servers { inherit pkgs; };
          ai-layer = import ./checks/ai-layer { inherit pkgs self; };
          claude-path = import ./checks/claude-path { inherit pkgs; };
          mutable-json = import ./checks/mutable-json { inherit pkgs self inputs; };
          syncthing-init = import ./checks/syncthing-init { inherit pkgs inputs; };
          tmp-cleanup = import ./checks/tmp-cleanup { inherit pkgs; };
          wt = import ./checks/wt { inherit pkgs; };
          disk-cleanup = import ./checks/disk-cleanup { inherit pkgs; };
          nix-dev-env = import ./checks/nix-dev-env { inherit pkgs; };
          ac = import ./checks/ac { inherit pkgs; };
          bootstrap-images = import ./checks/bootstrap-images {
            pkgs = nixpkgs-stable.legacyPackages.${system};
            inherit inputs;
          };
          backups = import ./checks/backups { inherit pkgs self; };
          vhost = import ./checks/vhost { inherit pkgs self; };
          sqlite-backup = import ./modules/sqlite-backup/tests.nix { inherit pkgs; };
          sqlite-backup-ordering = import ./modules/sqlite-backup/ordering-test.nix { inherit pkgs; };
          # treefmt in check mode: fails when any file is unformatted, making
          # `nix fmt` enforceable in CI (git.md's claim, now true).
          formatting = treefmtEval.config.build.check self;
          opencode-aperture-models = import ./checks/opencode-aperture-models.nix { inherit pkgs; };
          rex-access = import ./checks/rex.nix { inherit pkgs self; };
          hermes-skills = import ./checks/hermes-skills.nix { inherit pkgs self; };
          prometheus-rules = import ./checks/prometheus-rules { inherit pkgs self inputs; };
          # The pinned asparges' promtool tests of the rules core.oracldn loads.
          asparges-alerts = inputs.asparges.checks.${system}.alerts;
          monitoring-pipeline = import ./checks/monitoring-pipeline.nix { inherit pkgs self; };
          umami = import ./checks/umami.nix { inherit pkgs self; };
          web-giga-state = import ./checks/web-giga-state.nix { inherit pkgs inputs; };
          zfs-setec-unlock = (import ./checks/zfs-setec.nix { inherit pkgs; }).unlock;
          zfs-setec-move = (import ./checks/zfs-setec.nix { inherit pkgs; }).move;
          headscales = import ./checks/headscales.nix { inherit pkgs inputs; };
          exit-guard = import ./checks/exit-guard.nix { inherit pkgs inputs; };
          syncthing-vip = import ./checks/syncthing-vip.nix { inherit pkgs inputs; };
          mcphub = import ./checks/mcphub.nix { inherit pkgs; };
          listen-addr = import ./checks/listen-addr.nix {
            inherit pkgs;
            inherit (pkgs) lib;
          };
          # Fail if any host exposes an exporter/service that nothing scrapes.
          monitoring-coverage = import ./checks/monitoring-coverage { inherit pkgs self; };
          inference = import ./checks/inference.nix { inherit pkgs self inputs; };
          # The host's own pkgs, which allow Stalwart's unfree licence.
          mail-giga = import ./checks/mail-giga {
            inherit (self.nixosConfigurations.mail-giga) pkgs;
            inherit inputs;
          };
          gw-giga = import ./checks/gw-giga.nix { inherit pkgs inputs; };
          mail-restore-test = import ./checks/mail-restore-test.nix { inherit pkgs inputs; };
          splash = import ./checks/splash.nix { inherit pkgs self; };
          # core.tjoda's NIC recovery ladder: it only runs unattended, so its
          # thresholds are exercised here rather than discovered during an outage.
          link-watchdog = import ./checks/link-watchdog { inherit pkgs self; };
          # Prunes GC roots unattended: a mistake deletes a release.
          sfiber-roots = import ./checks/sfiber-roots { inherit pkgs self; };
          # In-repo Go packages: buildGoModule runs each module's tests in its
          # checkPhase, so exposing the builds as checks puts `go test` in CI.
          go-ac-web = pkgs.ac-web;
          go-p3-controller = pkgs.p3-controller;
          owntone-restart = pkgs.p3-controller.tests.owntone-restart;
          go-oci-usage-exporter = pkgs.oci-usage-exporter;
          go-github-star-feed = pkgs.github-star-feed;
          go-energyd = pkgs.energyd;
          go-dashboards = pkgs.dashboards;
          go-authkey = pkgs.authkey;
          go-rnb = pkgs.rnb;
          go-rustic-wrapper = pkgs.rustic-wrapper;
          # secrets/ and secrets/secrets.nix must stay 1:1 — an orphan file is
          # unrotatable cruft, a missing file breaks decryption. ANY stray file
          # (renamed .age.bak, editor droppings) counts, not just *.age.
          secrets-sync =
            let
              allFiles = builtins.attrNames (builtins.readDir ./secrets);
              # secrets.nix is the rules file; .gitattributes marks .age binary.
              onDisk = pkgs.lib.filter (
                n:
                !(pkgs.lib.elem n [
                  "secrets.nix"
                  ".gitattributes"
                ])
              ) allFiles;
              declared = builtins.attrNames (import ./secrets/secrets.nix);
              orphans = pkgs.lib.subtractLists declared onDisk;
              missing = pkgs.lib.subtractLists onDisk declared;
            in
            pkgs.runCommand "secrets-sync" { } (
              if orphans == [ ] && missing == [ ] then
                "touch $out"
              else
                ''
                  echo 'secrets/*.age and secrets.nix out of sync:' >&2
                  ${pkgs.lib.concatMapStrings (f: "echo '  on disk but not declared: ${f}' >&2\n") orphans}
                  ${pkgs.lib.concatMapStrings (f: "echo '  declared but no file: ${f}' >&2\n") missing}
                  exit 1
                ''
            );
        };
      in
      {
        formatter = treefmtEval.config.build.wrapper;
        checks = pkgs.lib.optionalAttrs (system == "x86_64-linux") (linuxChecks // darwinChecks);

        # nh here is wrapped with the deploy gate (git-ready): `os|darwin|home
        # switch|boot|test` refuse unless the repo is on main, clean, in sync
        # with origin and fully pushed. It is deliberately not an overlay --
        # that would gate nh for every consumer of this flake -- and it sits
        # ahead of the home-packages nh, so plain `nh` in this repo is gated.
        devShells.default = pkgs.mkShell {
          buildInputs = [
            treefmtEval.config.build.wrapper
            pkgs.tack
            pkgs.unstable.prek
            (import ./pkgs/scripts/nh-gate.nix { inherit pkgs; })
            (import ./pkgs/scripts/git-ready.nix { inherit pkgs; })
          ];
        };

        # Warm tsnixcache with the arm hosts' closures (see pkgs/cache-arm.nix).
        apps.cache-arm = import ./pkgs/cache-arm.nix { inherit pkgs inputs system; };
      }
    )
    // {
      packages = import ./images { inherit inputs; };
    };
}
