# cli

{
  imports = [
    ./alacritty.nix
    ./claude.nix
    ./codex.nix # keeps codex sessions reachable from the phone; no-op off darwin
    ./cli-tools.nix
    ./devforge.nix
    ./qa-env.nix
    ./gh.nix
    ./nix-preflight.nix # reports what the next nix-update would build; no-op off darwin
    ./gpg.nix
    ./herdr.nix # agent-aware terminal multiplexer, on trial beside Orca
    ./jira.nix # jira-cli per project and a Herdr board tab; needs the private jira entry
    ./mr-review.nix # Herdr's MRs tab: GitLab merge requests reviewed with nvim's keys
    ./ci-review.nix # Herdr's CI tab: pipelines, jobs and their logs
    ./notes.nix # each repository's notes folder in the Obsidian vault, for nvim and Herdr
    ./hammerspoon.nix # macOS quake terminal (Alacritty drop-down); no-op off darwin
    ./aider.nix
    ./devcontainer.nix
    ./opencode.nix
    ./pi.nix # pi, the minimal coding-agent harness
    ./ripgrep.nix
    ./ssh.nix
    ./starship.nix
    ./tmux.nix
    ./tuicr.nix
    ./wifi.nix
    ./zsh.nix
  ];
}
