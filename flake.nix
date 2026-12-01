# flake

{
  description = "Your new nix config";

  inputs = {

    # nixpkgs is held at 2026-11-05, the last revision darwin can build from cache

    # Revisions after f9a75f41 bring a cargo setup hook that makes every Rust build
    # use system libraries, which breaks codex and python's tree-sitter-language-pack
    # until their fixes (nixpkgs 16b463698a and b99641c49d) are in a channel, and they
    # have no darwin binaries for git-credential-manager and .NET 8, so a rebuild
    # compiles .NET from source and its bootstrap hangs. Pinning the revision keeps
    # =nix flake update= moving every other input while nixpkgs stays put.

    # Release it to the branch, =nixpkgs-unstable= rather than =nixos-unstable=, once
    # =nixpkgs-unstable= contains both fixes and a =nix build --dry-run= of a darwin
    # system lists no dotnet. nixpkgs-unstable is the branch for systems that are not
    # NixOS, which none of these hosts is; nixos-unstable only waits for the NixOS
    # tests.

    nixpkgs.url = "github:nixos/nixpkgs/f9a75f41be3a74eab55d3a7679d34ad6cc0da977";

    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Zen is not in nixpkgs on any platform. This flake repackages the...

    # Zen is not in nixpkgs on any platform. This flake repackages the upstream
    # binary and ships a home-manager module built on mkFirefoxModule, so the
    # profile/extensions/settings schema is the same one programs.firefox uses --
    # which is what makes moving the old firefox.nix across a rename rather than
    # a rewrite. aarch64-darwin is a supported system (verified via flake show).

    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    homebrew-bundle = {
      url = "github:homebrew/homebrew-bundle";
      flake = false;
    };

    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };

    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };

    mac-app-util = {
      url = "github:hraban/mac-app-util";
    };

    # nix-darwin's release branch matching the nixpkgs above: master follows
    # the next nixpkgs release (27.05 now), and nix-darwin refuses a nixpkgs of
    # another release. Move it with nixpkgs when the pin is released.

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-homebrew = {
      url = "github:zhaofengli-wip/nix-homebrew";
    };

    nixgl = {
      url = "github:nix-community/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixvim = {
      url = "github:nix-community/nixvim";
    };

    paneru = {
      url = "github:karinushka/paneru";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # argos follows NixOS stable, not the Macs' pin

    # argos, the observability VPS, is the one NixOS system here. It takes its
    # packages from the NixOS release branch rather than the revision the Macs are
    # held at: that branch gets security fixes backported, and argos upgrades itself
    # from it every night (see =modules/nixos/argos=). disko lays out its disk for
    # the first install.

    nixpkgs-argos.url = "github:nixos/nixpkgs/nixos-26.11";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs-argos";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      homebrew-bundle,
      homebrew-cask,
      homebrew-core,
      mac-app-util,
      nix-darwin,
      nix-homebrew,
      nixgl,
      nixvim,
      sops-nix,
      nixpkgs-argos,
      disko,
      ...
    }@inputs:
    let
      inherit (self) outputs;
      inherit (nixpkgs) lib;
      user = "robertogoam";

      # Per-machine platform. Hosts whose system ends in "darwin" get a...

      # Per-machine platform. Hosts whose system ends in "darwin" get a nix-darwin
      # system (built from modules/macos/<host>/<host>.nix); every host also gets a
      # standalone home-manager config "<user>@<host>" (built from
      # modules/home-manager/hosts/<host>/<host>.nix). To add a machine, add a line
      # here and copy an existing host's module dir(s) — bootstrap.sh's "create a
      # new host" does both. Keep the marker line; the script inserts new hosts
      # directly above it.

      hosts = {
        prometheus = "aarch64-darwin";
        vulcan = "aarch64-darwin";
        perseus = "x86_64-linux";

        # atlas is the gaming and CI desktop: Bazzite from images/atlas underneath, so
        # it gets a standalone home-manager config like perseus, not a NixOS system.

        atlas = "x86_64-linux";

        # bootstrap-hosts-marker (do not remove)

      };

      mkDarwin =
        host: system:
        nix-darwin.lib.darwinSystem {
          specialArgs = {
            inherit
              inputs
              outputs
              user
              system
              ;
          };
          modules = [ ./modules/macos/${host}/${host}.nix ];
        };

      mkHome =
        host: system:
        home-manager.lib.homeManagerConfiguration {

          # Instantiate nixpkgs with config (vs raw legacyPackages) so...

          # Instantiate nixpkgs with config (vs raw legacyPackages) so standalone
          # home-manager hosts (perseus) allow unfree and permit the same insecure
          # package the macs do — checkov pulls python-ecdsa (CVE-2024-23342) — and
          # carry the macs' overlays for what perseus installs too: aider-chat and
          # posthog for aider, mcp-v1 for semgrep.

          pkgs = import nixpkgs {
            inherit system;
            overlays = [
              outputs.overlays.aider-chat
              outputs.overlays.check-pins
              outputs.overlays.lit-tangle
              outputs.overlays.mcp-v1
              outputs.overlays.opengrep
              outputs.overlays.posthog
              outputs.overlays.tuicr-colemak
              outputs.overlays.tuicr-chunks
            ];
            config = {
              allowUnfree = true;

              # checkov pulls in python-ecdsa, which nixpkgs marks insecure

              # Permitted by name, so the permission survives version bumps.

              allowInsecurePredicate =
                pkg:
                builtins.elem (lib.getName pkg) [
                  "ecdsa"
                ];

              # gtk2 is marked broken as notice of its removal, not because it fails

              # nixpkgs flags it ahead of dropping it before NixOS 27.05, and the Horizon
              # client still bundles it in its FHS environment, so perseus stopped
              # evaluating. "warn" lets it build and keeps the notice in front of every
              # switch until Horizon moves off it.

              problems.handlers."gtk+".broken = "warn";
            };
          };
          extraSpecialArgs = {
            inherit
              inputs
              nixgl
              outputs
              user
              ;
          };
          modules = [ ./modules/home-manager/hosts/${host}/${host}.nix ];
        };
    in
    {
      overlays = import ./overlays { inherit inputs; };

      # `nix run .#check-pins` — reports the version pins nothing updates...

      # `nix run .#check-pins` — reports the version pins nothing updates for
      # you (the Chromium snapshot overlay and the marketplace extensions).
      # `nix run .#pin-prefs -- <domain> <file>` — regenerates a macOS defaults
      # module from an app's live preferences.
      # `nix run .#lit-tangle -- --check` — verifies the committed Nix still
      # matches the literate org sources it was generated from.
      # `nix run .#claude-stats -- --since 7d` — reports which tools, skills, rules
      # and subagents a Claude Code install has actually been using, and what each
      # cost. Exposed as a package rather than only installed, so a colleague can run
      # it against their own machine without cloning anything.

      packages = lib.genAttrs (lib.attrValues hosts) (system: {
        check-pins = (import nixpkgs { inherit system; }).callPackage ./pkgs/check-pins.nix { };
        pin-prefs = (import nixpkgs { inherit system; }).callPackage ./pkgs/pin-prefs.nix { };
        clippings-import = (import nixpkgs { inherit system; }).callPackage ./pkgs/clippings-import.nix { };
        lit-tangle = (import nixpkgs { inherit system; }).callPackage ./pkgs/lit-tangle.nix { };
        claude-stats = (import nixpkgs { inherit system; }).callPackage ./pkgs/claude-stats.nix { };
        work-vdi = (import nixpkgs { inherit system; }).callPackage ./pkgs/work-vdi.nix { };
      });

      # MacOS configuration entrypoint

      # Available through nix run nix-darwin -- switch --flake .

      darwinConfigurations = lib.mapAttrs mkDarwin (
        lib.filterAttrs (_: system: lib.hasSuffix "darwin" system) hosts
      );

      # Standalone home-manager configuration entrypoint

      # Available through 'home-manager switch --flake .#your-username@your-hostname'

      homeConfigurations = lib.mapAttrs' (
        host: system: lib.nameValuePair "${user}@${host}" (mkHome host system)
      ) hosts;

      # NixOS configuration entrypoint

      # argos only, and outside =hosts=: it has no home-manager configuration and
      # is built on itself (=argos-deploy=), never on the Macs.

      nixosConfigurations.argos = nixpkgs-argos.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit inputs user; };
        modules = [
          disko.nixosModules.disko
          sops-nix.nixosModules.sops
          ./modules/nixos/argos/argos.nix
        ];
      };
    };
}
