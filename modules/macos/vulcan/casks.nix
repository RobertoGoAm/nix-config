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
        "osquery"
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
      ]

      # Raycast comes from its cask, and not greedy

      # Raycast updates itself, and the nixpkgs package trails it by months: nixpkgs
      # had 2.10.1 while Raycast had moved itself to 2.16. Installed from nixpkgs,
      # every switch put 2.10.1 back, which cannot read the databases 2.16 migrated,
      # so Raycast reset them and its settings, clipboard and AI chats with them. Its
      # own log says so: "Resetting Main database".

      # The cask is Raycast's own build and lets it update in place. It is left out
      # of the greedy list on purpose: a greedy upgrade would replace a Raycast that
      # has updated itself past the cask's version with the cask's, which is the same
      # downgrade.

      ++ [ "raycast" ]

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
