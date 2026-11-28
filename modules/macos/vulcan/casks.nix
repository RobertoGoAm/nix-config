# macos vulcan casks

let
  privatePath = "/Users/robertogoam/.config/nix-secrets/work-extras.nix";
  private =
    if builtins.pathExists privatePath then
      import privatePath { }
    else
      {
        macCasks = [ ];
      };

  # `brew bundle --upgrade` skips any cask that declares auto_updates...

  # `brew bundle --upgrade` skips any cask that declares auto_updates upstream,
  # which is most of this list, so rebuilds would install-then-never-touch them.
  # Marking every entry greedy makes rebuilds upgrade them too; it is a no-op for
  # casks that don't self-update.

  greedy = map (name: {
    inherit name;
    greedy = true;
  });
in
{
  homebrew = {
    enable = true;
    taps = [ "stablyai/orca" ];
    casks =
      greedy [

        # Development

        "imageoptim"
        "orbstack"

        # Internet

        "google-chrome"

        # Media

        "macmediakeyforwarder"

        # Moonlight streams games from atlas, whose Bazzite runs Sunshine as the host.

        "moonlight"

        # Office

        "pdf-expert"

        # Productivity

        "claude"
        "hammerspoon" # drives the Alacritty quake terminal (Cmd+`); needs an Accessibility grant

        # Security

        "bitwarden"
        "blockblock"
        "gpg-suite"
        "oversight"
        "ransomwhere"

        # Social

        # Telegram for macOS, the AppKit client. nixpkgs has no package for it
        # (telegram-macos/telegram-mac are both absent) and only ships the Qt
        # telegram-desktop, which is the lighter-on-resources loser of the two and
        # whose updates make a rebuild noticeably slower. Revisit only if the
        # AppKit client ever lands in nixpkgs.

        "telegram"

        # Tool

        "calibre" # nixpkgs marks calibre broken on darwin
        "filen" # nixpkgs filen-desktop is Electron, Linux-only
        "multipass"
        "omnidisksweeper"
        "qmk-toolbox"
        "utm" # local Linux VMs (Apple Virtualization / QEMU); hosts the bridged Omada controller VM
        "via"

        # Orca, installed once and left to update itself

        # The same agent workbench prometheus has. It comes from stablyai's own tap
        # rather than homebrew/cask, so the tap is declared above; without it =brew
        # bundle= cannot resolve the name and the whole bundle fails.

        # It stays out of the greedy list. A Homebrew upgrade downloads the app with a
        # fresh quarantine flag, and on this headless machine Gatekeeper's first-launch
        # prompt then waits for someone at the screen, holding every Orca command --
        # =orca serve= included -- until it is answered. Orca's own updater replaces the
        # app in place without raising that prompt, so Homebrew installs it once and
        # leaves it.

      ]
      ++ [ "stablyai/orca/orca" ]

      # Machine-local extras (see ~/.config/nix-secrets/work-extras.nix)

      ++ private.macCasks;

    # These app IDs are from using the mas CLI app

    # mas = mac app store
    # https://github.com/mas-cli/mas

    # $ nix shell nixpkgs#mas
    # $ mas search <app name>

    masApps = { };
  };
}
