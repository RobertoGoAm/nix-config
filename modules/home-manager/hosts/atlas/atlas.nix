# home-manager hosts atlas atlas

# atlas is the gaming and CI desktop. Bazzite runs underneath, from the image in
# images/atlas, and owns the system: the kernel, the graphics drivers, Steam and
# Gaming Mode, Docker. Nix and this standalone home-manager config sit on top and
# own the user: the shell, the tools, and, from the private layer, the CI runners
# as systemd user services. images/atlas/README.md is the install runbook.

{
  config,
  inputs,
  lib,
  user,
  ...
}:
{
  home = {
    homeDirectory = "/home/${user}";
    stateVersion = "26.05";
    username = user;
  };

  programs.home-manager.enable = true;

  # Not NixOS

  # genericLinux points the session at the Nix profile's applications, icons and
  # fonts, so KDE's desktop mode finds what home-manager installs.

  targets.genericLinux.enable = true;
  fonts.fontconfig.enable = true;

  # Secrets

  # The macs decrypt secrets with nix-darwin's sops module, and perseus decrypts
  # none. atlas uses sops-nix's home-manager module: a user service decrypts
  # secrets.yaml with the same age key into ~/.config/sops-nix/secrets, at login
  # and, through linger, at boot. Off when the age key is missing, as everywhere.

  sops = lib.mkIf config.features.security.sops.enable {
    defaultSopsFile = "${config.home.homeDirectory}/.config/nix-secrets/secrets.yaml";
    validateSopsFiles = false;
    age.keyFile = "${config.home.homeDirectory}/.config/sops/age/system_keys.txt";
  };

  # Modules

  # The command line and the security tooling only. The desktop is Bazzite's KDE,
  # and games come from Steam, not from Nix.

  imports = [
    inputs.nixvim.homeModules.nixvim
    inputs.sops-nix.homeManagerModules.sops
    ../../features/cli
    ../../features/security
  ]
  ++ (

    # The private layer

    # A machine-local module, kept out of the public repo; absent, it's a no-op, so
    # this file never reveals what it loads. It holds the CI runners, which name
    # singularity's infrastructure: the same pattern as vulcan's vulcan-services.

    let
      privateModule = "/home/${user}/.config/nix-secrets/atlas-services/default.nix";
    in
    if builtins.pathExists privateModule then [ privateModule ] else [ ]
  );
}
