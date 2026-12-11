# macos prometheus casks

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

        "codex"
        "imageoptim"
        "orbstack"

        # Orca: one window for several coding agents at once

        # Orca runs the agent CLIs already installed here -- Claude Code, Codex -- side
        # by side, each in its own worktree, rather than bringing models of its own.
        # It is not in homebrew/cask: stablyai publish it from their own tap, so the
        # cask is named through the tap and the tap is declared beside it. Without the
        # tap in =homebrew.taps=, =brew bundle= cannot resolve the name and the whole
        # bundle fails.

        "stablyai/orca/orca"

        # Herdr: the desktop window onto herdr-core

        # Herdr's desktop app, a client of herdr-core (=hc=), which runs every terminal
        # and agent and keeps them alive while the window is closed. The app keeps
        # herdr-core current itself, under =~/.local/share/herdr-core=, and links =hc=,
        # =herdr-core= and =herdr-app= into =~/.local/bin=. vulcan does not need the app:
        # the phone and this window reach its agents through the herdr-core already
        # there. Its settings, keys and agents list are in
        # =home-manager/features/cli/herdr.org=.

        "herdr-app"

        # Internet

        "google-chrome"

        # The standalone client: runs its own tailscaled and ships a CLI at

        # /usr/local/bin/tailscale that matches it. Replaced the App Store
        # build, which was stuck at 1.98.9 against a 1.102.x CLI.

        "tailscale-app"

        # Media

        "macmediakeyforwarder"

        # Moonlight streams games from atlas, whose Bazzite runs Sunshine as the host.

        "moonlight"

        # Office

        "pdf-expert"

        # Productivity

        "claude"

        # openpencil.dev — the open-source Figma alternative. Opens .fig files

        # natively, which nothing else here does, and its MCP server both reads
        # and writes the document.

        "openpencil"
        "hammerspoon" # drives the Alacritty quake terminal (Cmd+`); needs an Accessibility grant

        # Security

        # LuLu (prometheus only) asks before a program connects out for the first time,
        # and shows which one; on vulcan, with no one at its screen, nobody would
        # answer it. osquery is the program =services/osquery= runs.

        "bitwarden"
        "blockblock"
        "gpg-suite"
        "lulu"
        "osquery"
        "oversight"
        "ransomwhere"

        # Web security testing

        # Burp Suite Community, for the web-security roadmap. A cask rather than
        # nixpkgs' burpsuite, which wraps the jar: this is PortSwigger's own app with its
        # built-in browser, which is what the Web Security Academy labs assume. The
        # command-line tools that go with it are in features/security/appsec.

        # ZAP is not here, and not for want of trying. Homebrew disabled the =zap=
        # cask on 2026-09-01 because the app does not pass the macOS Gatekeeper check,
        # and a disabled cask fails =brew bundle= outright -- which aborts the rest of
        # the activation with it, home-manager included. nixpkgs' zap does not build on
        # darwin either. ZAP runs as a container instead; see features/security/appsec.

        "burp-suite"

        # CodeQL runs queries over a whole codebase, for the roadmap's Builder phase. A
        # cask because nixpkgs' codeql packages GitHub's Linux bundles only; this is
        # GitHub's own macOS bundle, and it links =codeql= into the Homebrew prefix.

        # CodeQL's terms allow it on open-source code and for research, which is how the
        # roadmap uses it; running it over an employer's private code needs a GitHub
        # Advanced Security licence.

        "codeql"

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
        "swiftbar" # menu bar status plugins, declared in features/desktop/swiftbar
        "via"
        "vorssaint" # cask for vorssaint-utils: keep-awake, volume mixer, system monitor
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

    # masApps stays empty: mas cannot drive these installs on this machine.

    # `mas install` exits non-zero on "Already installed", so brew bundle counts
    # every app already present as a failure — which is all of them — and the
    # whole rebuild reports failure. Apple's bundled iWork IDs are worse: mas
    # cannot resolve 409183694 / 409201541 / 409203825 at all ("No apps found in
    # the App Store for ADAM ID"), so even a clean machine could not install
    # them. Declaring them bought a broken rebuild and nothing else.

    # For ad-hoc lookups: nix shell nixpkgs#mas, then `mas list` / `mas search`.

    masApps = { };
  };
}
