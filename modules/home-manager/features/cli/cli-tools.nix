# cli cli-tools

{ pkgs, ... }:
{

  # Reports the version pins nothing updates for us; the...

  # Reports the version pins nothing updates for us; the nix-build/nix-update
  # functions in zsh.nix call it after every rebuild.

  home.packages = [ pkgs.check-pins ];

  programs.bat = {
    enable = true;
    config = {
      theme = "TwoDark";
    };
  };

  programs.direnv = {
    enable = true;
    enableBashIntegration = true;
    enableZshIntegration = true;
    mise.enable = true;
    nix-direnv.enable = true;
  };

  programs.eza = {
    enable = true;
    enableZshIntegration = true;
    icons = "auto";
  };

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.jq.enable = true;

  programs.mise = {
    enable = true;
    enableZshIntegration = true;

    # Host-level mise is global-only: per-project tool versions live...

    # Host-level mise is global-only: per-project tool versions live inside dev
    # containers, not on the host, so there's no `mise use -g` to preserve and
    # the read-only config.toml is fine.

    # node is pinned rather than "lts": an alias resolves to whatever is newest
    # when each Mac happens to install, so two Macs drift apart (one had 24.18,
    # the other 24.22). A bump is a one-line change here, and `mise install` on
    # each Mac then fetches it.

    globalConfig = {
      tools = {
        usage = "latest";
        node = "24.22.2";
      };
    };
  };

  # mise's tools outside interactive shells

  # =enableZshIntegration= activates mise in interactive shells only. Everything
  # else (=ssh host '<command>'=, a script, programs Herdr's server starts, the
  # hooks Claude Code runs under =/bin/sh=) would find no =node=. Its shims, one
  # small script per tool that picks the configured version, go on PATH in
  # =~/.zshenv=, which every zsh reads, login or not, interactive or not. Herdr's
  # server takes its PATH from the login shell when it starts, so its sessions
  # get them too once it restarts. In an interactive shell mise's activation
  # then puts the real install directories ahead of the shims, as before.

  programs.zsh.envExtra = ''
    [ -d "$HOME/.local/share/mise/shims" ] && path=("$HOME/.local/share/mise/shims" $path)
  '';

  programs.zoxide = {
    enable = true;
    enableZshIntegration = true;
  };
}
