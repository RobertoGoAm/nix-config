# macos

{
  config,
  inputs,
  lib,
  outputs,
  pkgs,
  system,
  user,
  ...
}:
{
  imports = [
    inputs.mac-app-util.darwinModules.default
    inputs.home-manager.darwinModules.home-manager
    inputs.nix-homebrew.darwinModules.nix-homebrew
    inputs.sops-nix.darwinModules.sops
    ../homebrew/homebrew.nix
    ./services/wol
  ]
  ++ (

    # Machine-local sops secrets (client/work SSH keys). Kept out of the

    # public nix-config repo because the secret KEY NAMES leak client
    # identities. The file declares additional `config.sops.secrets.*`
    # entries that merge into the set defined below.

    let
      privateSopsPath = "/Users/${user}/.config/nix-secrets/sops-secrets.nix";
    in
    if builtins.pathExists privateSopsPath then [ privateSopsPath ] else [ ]
  );

  # Default: on when the age key exists, off otherwise — so a machine...

  # Default: on when the age key exists, off otherwise — so a machine with no
  # secrets (e.g. someone adopting this config) still builds; sops just no-ops.
  # Needs --impure (absolute pathExists), which this config already requires for
  # the conditional sops-secrets.nix import above.

  options.features.security.sops.enable = lib.mkOption {
    type = lib.types.bool;
    default = builtins.pathExists "/Users/${user}/.config/sops/age/system_keys.txt";
    description = "Enable SOPS secret management (auto-detected from the age key).";
  };

  config = {

    # mac-app-util's trampoline sync is off: SBCL cannot start on macOS 27

    # mac-app-util is a Common Lisp program, and SBCL maps its static and text
    # spaces at a fixed 0x300000000 on arm64 Darwin. macOS 27 reserves
    # 0x300000000-0x37FFFFFFF, so every SBCL binary dies at startup with
    # "failed to allocate 1048576 bytes at 0x300100000" — deterministically, and
    # regardless of ulimits, despite what the hint in that message says. The sync
    # runs from system.activationScripts.postActivation, so while it is enabled
    # darwin-rebuild aborts there and never reaches the home-manager activation.

    # Nothing is lost on these machines: /Applications/Nix Apps is empty, and
    # Emacs.app comes from home-manager's own ~/Applications/Home Manager Apps.

    services.mac-app-util.enable = false;

    # Each Mac's own sops key

    # Besides the age key both Macs share (and Bitwarden keeps), each Mac holds a
    # sops key of its own, for the secrets only that Mac may open: an ed25519 key in
    # =/var/lib/sops-nix=, readable by root alone, made on the first activation and
    # never copied anywhere. It is made before sops-nix runs, which happens at the
    # end of activation, and sops-nix opens secrets with both keys.

    system.activationScripts.preActivation.text = lib.mkIf config.features.security.sops.enable ''
      if [ ! -f /var/lib/sops-nix/host_ed25519 ]; then
        install -d -m 700 -o root -g wheel /var/lib/sops-nix
        ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -C "sops@$(/bin/hostname -s)" -f /var/lib/sops-nix/host_ed25519
        chmod 600 /var/lib/sops-nix/host_ed25519
        chmod 644 /var/lib/sops-nix/host_ed25519.pub
      fi
    '';

    sops = lib.mkIf config.features.security.sops.enable {
      defaultSopsFile = "/Users/${user}/.config/nix-secrets/secrets.yaml";
      validateSopsFiles = false;
      age = {
        keyFile = "/Users/${user}/.config/sops/age/system_keys.txt";
        sshKeyPaths = [ "/var/lib/sops-nix/host_ed25519" ];
      };

      # System-level secrets. Generic ones (your own personal keys + env

      # tokens) live here; anything that names a client lives in the
      # machine-local sops-secrets.nix that's conditionally imported above.

      secrets = {
        user_password = {
          owner = user;
        };
        npm_token = {
          owner = user;
        };
        # Left at the default path, which is a symlink into the current
        # generation's secret directory. A `path' of its own would be no
        # different: sops-nix writes a symlink there too, which is the one
        # thing the container consuming this cannot follow. The dereferenced
        # copy is made by the vulcan stack at activation, beside the other
        # config files it materialises.
        matrix_registration_token = {
          owner = user;
        };
        gitlab_access_token = {
          owner = user;
        };
        openrouter_api_key = {
          owner = user;
        };
        qa_client_id = {
          owner = user;
        };
        qa_client_secret = {
          owner = user;
        };
        spotify_client_id = {
          owner = user;
        };
        spotify_client_secret = {
          owner = user;
        };
        spotify_refresh_token = {
          owner = user;
        };
        # smudge's own token, separate from spotify-ctl's above. That one was
        # minted for user-read-playback-state and user-modify-playback-state
        # alone, so sharing it would authenticate and then 403 on everything
        # but transport controls; smudge also needs the playlist and library
        # scopes. Without this the OAuth flow reruns on every daemon start.
        spotify_smudge_refresh_token = {
          owner = user;
        };
        ssh_id_ed25519 = {
          owner = user;
          path = "/Users/${user}/.ssh/id_ed25519";
        };
        ssh_id_ed25519_robertogoam = {
          owner = user;
          path = "/Users/${user}/.ssh/id_ed25519_robertogoam";
        };
        ssh_id_rsa = {
          owner = user;
          path = "/Users/${user}/.ssh/id_rsa";
        };

        # The key Claude uses to run the Ergo telemetry VPS

        # A dedicated key rather than one of the above, so revoking the agent's
        # access to that one server is removing one line from its authorized_keys
        # and touches nothing else. It has no passphrase because an agent cannot
        # type one; sops and the file mode are what protect it.

        ssh_id_ergo_telemetry = {
          owner = user;
          path = "/Users/${user}/.ssh/ergo-telemetry";
        };

        # *.pub files are not stored in sops — derive them from the private

        # keys above with the `pubkey-setup` command (see features/security).

      };
    };

    services.tailscale.enable = true;

    # Application firewall — currently on; lock it on (the old...

    # Application firewall — currently on; lock it on (the old system.defaults.alf
    # was removed upstream in favour of this option).

    networking.applicationFirewall.enable = true;
    services.openssh = {
      enable = true;
      extraConfig = ''
        PasswordAuthentication no
        PermitRootLogin no
      '';
    };

    security.pam.services.sudo_local = {
      touchIdAuth = true;
      watchIdAuth = true;
      # reattach is off, because with it on sudo does not work at all on
      # vulcan: in Terminal.app there, `sudo -v' answers "unable to
      # initialize PAM: Undefined error: 0" and nothing can be authorised.
      #
      # Only in a GUI session. The same sudo over ssh reaches "a password is
      # required", which is PAM initialising normally -- and a GUI session is
      # exactly what pam_reattach is for: it re-attaches the process to the
      # login session's bootstrap namespace so Touch ID works from inside tmux
      # or screen. Over ssh there is no session to attach to and the module
      # has nothing to do, which is why the failure hides there.
      #
      # What it costs: Touch ID for sudo inside a multiplexer. Touch ID
      # outside one is pam_tid, which stays on.
      reattach = false;
    };

    nix =
      let
        flakeInputs = lib.filterAttrs (_: lib.isType "flake") inputs;
      in
      {
        channel.enable = false;
        gc = {
          automatic = true;
          interval = {
            Weekday = 0;
            Hour = 2;
            Minute = 0;
          };
          options = "--delete-older-than 7d";
        };
        nixPath = lib.mapAttrsToList (n: _: "${n}=flake:${n}") flakeInputs;
        optimise.automatic = true;
        registry = lib.mapAttrs (_: flake: { inherit flake; }) flakeInputs;
        settings = {
          experimental-features = "nix-command flakes";
          flake-registry = "";
          nix-path = config.nix.nixPath;
        };
      };

    nixpkgs = {
      overlays = [
        outputs.overlays.browser-gt-extension
        outputs.overlays.check-pins
        outputs.overlays.checkov
        outputs.overlays.claude-code
        outputs.overlays.container-picker
        outputs.overlays.lit-tangle
        outputs.overlays.nix-preflight
        outputs.overlays.opengrep
        outputs.overlays.spotify-ctl
        outputs.overlays.tab-suspender
        outputs.overlays.pin-prefs
        outputs.overlays.tuicr-colemak
        outputs.overlays.tuicr-chunks
        outputs.overlays.warpd
      ];
      config = {
        allowUnfree = true;
        allowUnfreePredicate = (_: true);

        # checkov pulls in python-ecdsa, marked insecure in nixpkgs...

        # checkov pulls in python-ecdsa, marked insecure in nixpkgs (CVE-2024-23342).
        # Matched by name rather than pinned to a version so it survives nixpkgs
        # bumping its default python (3.13 -> 3.14 renamed the derivation).

        allowInsecurePredicate = pkg: builtins.elem (lib.getName pkg) [ "ecdsa" ];

        # flask-wtf is marked broken over a version check that was wrong

        # calibre-web, on vulcan, needs flask-wtf, which nixpkgs marked broken on
        # 2026-11-16 for any wtforms below 3.3.0 while its own wtforms is 3.2.1. It builds
        # and passes its tests against 3.2.1 all the same, and nixpkgs master dropped the
        # mark on 2026-12-09 (=e97134b5f1=). "warn" lets it evaluate until that commit
        # reaches nixpkgs-unstable; delete this line once the evaluation of vulcan stops
        # printing the warning.

        problems.handlers.flask-wtf.broken = "warn";
      };
      hostPlatform = system;
    };

    system = {
      primaryUser = user;
      activationScripts.postActivation.text = ''
        sudo -u ${user} /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
        killall SystemUIServer || true
        killall Finder || true
        killall Dock || true
      '';

      defaults = {
        NSGlobalDomain = {
          ApplePressAndHoldEnabled = false;
          AppleInterfaceStyle = "Dark";
          "com.apple.swipescrolldirection" = false;
          KeyRepeat = 2;
          InitialKeyRepeat = 25;
          AppleShowAllExtensions = true;
          NSNavPanelExpandedStateForSaveMode = true;
          NSNavPanelExpandedStateForSaveMode2 = true;
          AppleShowScrollBars = "Always";
          NSAutomaticCapitalizationEnabled = false;
          NSAutomaticDashSubstitutionEnabled = false;
          NSAutomaticPeriodSubstitutionEnabled = false;
          NSAutomaticQuoteSubstitutionEnabled = false;
          NSAutomaticSpellingCorrectionEnabled = false;
          AppleKeyboardUIMode = 3;

          # Pinned to documented macOS defaults (were unset) for full...

          # Pinned to documented macOS defaults (were unset) for full reproducibility.
          # NOT pinned, deliberately: AppleFontSmoothing (harms Retina text),
          # Apple{ICUForce24HourTime,MeasurementUnits,MetricUnits,TemperatureUnit}
          # (locale-driven), com.apple.mouse.tapBehavior (no clean off value).

          AppleEnableMouseSwipeNavigateWithScrolls = true;
          AppleEnableSwipeNavigateWithScrolls = true;
          AppleScrollerPagingBehavior = false;
          AppleSpacesSwitchOnActivate = true;
          AppleWindowTabbingMode = "fullscreen";
          NSAutomaticInlinePredictionEnabled = true;
          NSAutomaticWindowAnimationsEnabled = true;
          NSDisableAutomaticTermination = false;
          NSDocumentSaveNewDocumentsToCloud = true;
          NSScrollAnimationEnabled = true;
          NSTableViewDefaultSizeMode = 2;
          NSTextShowsControlCharacters = false;
          NSUseAnimatedFocusRing = true;
          NSWindowResizeTime = 0.2;
          _HIHideMenuBar = false;
          "com.apple.keyboard.fnState" = false;
          "com.apple.sound.beep.feedback" = 1;
          "com.apple.sound.beep.volume" = 0.6784667;
          "com.apple.springing.delay" = 0.5;
          "com.apple.springing.enabled" = true;
          "com.apple.trackpad.enableSecondaryClick" = true;
          "com.apple.trackpad.forceClick" = true;
          "com.apple.trackpad.scaling" = 0.875;
        };
        finder = {
          FXDefaultSearchScope = "SCcf";
          FXPreferredViewStyle = "Nlsv";
          NewWindowTarget = "Home";
          ShowPathbar = true;
          ShowStatusBar = true;
          QuitMenuItem = true;
          FXEnableExtensionChangeWarning = false;

          # Desktop icons — locked to current state

          ShowExternalHardDrivesOnDesktop = true;
          ShowHardDrivesOnDesktop = false;
          ShowRemovableMediaOnDesktop = true;
          ShowMountedServersOnDesktop = false;
          _FXShowPosixPathInTitle = false;

          # Pinned to macOS defaults (were unset)

          AppleShowAllFiles = false;
          CreateDesktop = true;
          FXRemoveOldTrashItems = false;
          _FXSortFoldersFirst = false;
        };
        dock = {
          autohide = true;
          tilesize = 38;
          orientation = "left";
          mru-spaces = false; # don't auto-rearrange Spaces by most-recent use
          show-recents = false;

          # Hot corners all disabled (1 = no action)

          wvous-tl-corner = 1;
          wvous-tr-corner = 1;
          wvous-bl-corner = 1;
          wvous-br-corner = 1;

          # Right-side folder stacks. Downloads sorted most-recent-first; the

          # ~/Development stack is created by features/development on activation.

          persistent-others = [
            {
              folder = {
                path = "/Users/${user}/Downloads";
                arrangement = "date-modified";
              };
            }
            { folder = "/Users/${user}/Development"; }
          ];

          # Pinned to macOS defaults (were unset)

          appswitcher-all-displays = false;
          autohide-delay = 0.24;
          autohide-time-modifier = 1.0;
          expose-group-apps = false;
          launchanim = true;
          magnification = false;
          mineffect = "genie";
          minimize-to-application = false;
          mouse-over-hilite-stack = false;
          scroll-to-open = false;
          show-process-indicators = true;
          showhidden = false;
          static-only = false;
        };
        loginwindow.GuestEnabled = false;
        loginwindow.SHOWFULLNAME = true;
        screensaver = {
          askForPassword = true;
          askForPasswordDelay = 0;
        };
        SoftwareUpdate.AutomaticallyInstallMacOSUpdates = true;

        # Control Center / menu-bar items. true = show icon in the menu bar,

        # false = hide it. Bluetooth + Focus hidden per preference.

        controlcenter = {
          AirDrop = false;
          BatteryShowPercentage = false;
          Bluetooth = false;
          Display = false;
          FocusModes = false;

          # The menu bar already carries now-playing via the SwiftBar status

          # item, and this was re-asserting itself over every manual attempt to
          # hide it.

          NowPlaying = false;
          Sound = true;
        };

        # Stage Manager off (current); standard edge-tiling on (macOS...

        # Stage Manager off (current); standard edge-tiling on (macOS defaults).

        WindowManager = {
          GloballyEnabled = false;
          AutoHide = false;
          AppWindowGroupingBehavior = true;
          EnableTiledWindowMargins = false;
          HideDesktop = true;
          EnableStandardClickToShowDesktop = true;
          EnableTilingByEdgeDrag = true;
          EnableTopTilingByEdgeDrag = true;
          StandardHideDesktopIcons = false;
        };

        # Screenshots — PNG to Desktop (current behaviour, now explicit)

        screencapture = {
          target = "file";
          type = "png";
          disable-shadow = false;
          show-thumbnail = true;
          location = "~/Desktop";
        };

        spaces.spans-displays = false; # displays keep separate Spaces (default)
        magicmouse.MouseButtonMode = "TwoButton"; # enable right (secondary) click on the mouse

        # Trackpad — locked to current state (tap-to-click off, two-finger...

        # Trackpad — locked to current state (tap-to-click off, two-finger right-click).

        trackpad = {
          Clicking = false;
          Dragging = false;
          TrackpadRightClick = true;
          TrackpadThreeFingerDrag = false;
          ActuationStrength = 1;
          FirstClickThreshold = 1;
          SecondClickThreshold = 1;
          TrackpadMomentumScroll = true;
        };

        # Console access at the login window is a root shell behind a magic

        # username; GuestEnabled and SHOWFULLNAME are already set above.

        loginwindow.DisableConsoleAccess = true;

        # Current menu-bar clock, declared rather than changed

        menuExtraClock = {
          ShowAMPM = true;
          ShowDate = 0;
          ShowDayOfWeek = true;
        };

        # No universalaccess here: macOS keeps com.apple.universalaccess...

        # No universalaccess here: macOS keeps com.apple.universalaccess behind
        # a protected store, so activation only produces "Could not write domain
        # com.apple.universalaccess; exiting". Set reduce-motion and friends in
        # System Settings → Accessibility.

        CustomUserPreferences = {

          # Opt out of ad personalisation and the advertising identifier

          "com.apple.AdLib" = {
            allowApplePersonalizedAdvertising = false;
            allowIdentifierForAdvertising = false;
          };

          # Crash dialogs steal focus mid-work; the reports still get written

          "com.apple.CrashReporter" = {
            DialogType = "none";
          };
        };
      };
      keyboard.enableKeyMapping = true;
      stateVersion = 5;
    };

    environment.systemPackages = [
      pkgs.age-plugin-yubikey
    ];

    users.users.${user} = {
      packages = [
        pkgs.home-manager
      ];
      home = "/Users/${user}";
      openssh.authorizedKeys.keys = [

        # Phone / mobile SSH clients

        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDdHwSIjtrWvblappuu12T8lavKLPrhbLRMbNiHTCWuq mobile-ssh-1"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMOwqeO12WNRNFxGNZKBG+VHJKLkc6JvOvRUdQkius4S mobile-ssh-2"

        # The Herdr phone app reaches herdr-core on each Mac over SSH with a key of
        # its own.

        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP3gY/JfYf55BepKaG3vlgUi5cJcw4kkA1yQAnwyoRok herdr-mobile"

        # Personal machine keys (laptop/perseus). SSH *public* keys are safe...

        # Personal machine keys (laptop/perseus). SSH *public* keys are safe to
        # commit — only the private half authenticates. Client/work keys are NOT
        # here on purpose (they'd leak client names and aren't for inbound access).

        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGJzaAun+J2cLhbyqUL42IGbiuRAAC+G+DEfvC/Fzulx robertogoam-git"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDlLgYgCp7Oa79PGS9G+Seh/lqoHZNSebEPTDhMwDFc robertogoam"
      ];
    };

    home-manager = {
      backupFileExtension = "backup";
      useGlobalPkgs = true;
      useUserPackages = true;
      extraSpecialArgs = {
        inherit
          inputs
          outputs
          user
          system
          ;
      };
    };
  };
}
