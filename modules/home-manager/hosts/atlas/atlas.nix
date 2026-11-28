# home-manager hosts atlas atlas

# atlas is the CI and gaming desktop. Bazzite's developer edition runs
# underneath, from the image in images/atlas, and owns the system: the kernel,
# the graphics drivers, KDE, Steam, Docker. Nix and this standalone home-manager config sit on top and
# own the user: the shell, the tools, and, from the private layer, the CI runners
# as systemd user services. images/atlas/README.md is the install runbook.

{
  config,
  inputs,
  lib,
  pkgs,
  user,
  ...
}:
let
  # PyQt6 is for the panel icon; the daemon and the commands never load it.
  python = pkgs.python3.withPackages (ps: [ ps.pyqt6 ]);
  atlasMode = pkgs.writeScriptBin "atlas-mode" (
    "#!${python}/bin/python3\n" + builtins.readFile ./atlas-mode.py
  );
in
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

  # CI, gaming, or AI

  # atlas spends its time running CI, and gives way on demand. Switching on an
  # Xbox controller opens Steam's Big Picture for gaming, and closing Big Picture,
  # closing the game, or putting the computer to sleep hands it back to CI. AI
  # work usually runs beside the runners; work that wants all of atlas, such as
  # fine-tuning or image and video generation, asks for it with
  # =atlas-mode ai -- <command>=, which waits for CI's running jobs to finish,
  # runs the command, and hands atlas back to CI when it exits. =atlas-mode ai=
  # and =atlas-mode ci= switch by hand.

  # =atlas-mode.py= holds the rules. It keeps the mode in
  # =$XDG_RUNTIME_DIR/atlas-mode/mode= and runs =~/.config/atlas-mode/hook= with
  # the new mode at each switch. The runners are singularity's own compose stack,
  # not nix-config's, so they hook in there: the hook is theirs to write, and on
  # the way into ai it should return once the running jobs have finished. The
  # daemon starts at boot through linger, so AI work over SSH needs nobody logged
  # in, and reads the desktop's variables once KDE has started. The mode lives in
  # the runtime directory, so a reboot always comes back in CI mode.

  home.packages = [ atlasMode ];

  systemd.user.services.atlas-mode = {
    Unit.Description = "atlas-mode: CI, or gaming, or AI";
    Service = {
      ExecStart = "${atlasMode}/bin/atlas-mode daemon";
      ExecStopPost = "${pkgs.coreutils}/bin/rm -f %t/atlas-mode/mode";
      Restart = "always";
      RestartSec = 5;
      # Steam, xdotool, notify-send and systemctl are Bazzite's
      Environment = [ "PATH=/usr/bin:/bin" ];
    };
    Install.WantedBy = [ "default.target" ];
  };

  # The mode shows in KDE's panel too: a letter on a colour, C blue for CI, G
  # green for gaming, A amber while CI drains and purple once AI has atlas, and
  # the reason in its tooltip. Its menu switches the mode as the commands do; AI
  # from there holds until CI is chosen again. Qt from Nix draws through XWayland,
  # as Nix's Qt has no plugin for Bazzite's Wayland, and the icon reaches the
  # panel over D-Bus either way.

  systemd.user.services.atlas-mode-tray = {
    Unit = {
      Description = "atlas-mode's icon in the panel";
      PartOf = [ "graphical-session.target" ];
      After = [
        "graphical-session.target"
        "atlas-mode.service"
      ];
    };
    Service = {
      ExecStart = "${atlasMode}/bin/atlas-mode tray";
      Restart = "on-failure";
      RestartSec = 5;
      Environment = [
        "PATH=/usr/bin:/bin"
        "QT_QPA_PLATFORM=xcb"
      ];
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Where the runners' App key goes

  # singularity's runners read their GitHub App key from
  # =~/.config/singularity/runners=. Activation makes the directory, private to
  # me, and nothing else: the key is put there by hand and never enters the Nix
  # store.

  home.activation.atlasRunnerKeyDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run install -d -m 700 "$HOME/.config/singularity" "$HOME/.config/singularity/runners"
  '';

  # Never asleep on its own

  # A CI host that suspends when nobody touches it runs no CI, so KDE never
  # sleeps on mains power by itself; sleeping is something I do. kwriteconfig6
  # sets the two keys and leaves the rest of KDE's power settings to it.

  home.activation.atlasNoIdleSleep = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if command -v kwriteconfig6 >/dev/null 2>&1; then
      run kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendAction 0
      run kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendIdleTimeoutSec 0
    fi
  '';

  # The Mac's key

  # prometheus and vulcan log in with the =ci-host= key. Activation adds its
  # public half to =authorized_keys= when it's missing and leaves every other
  # line alone, so a switch can never lock anyone out. The file stays a real
  # file, as SELinux keeps sshd from reading one that links into the Nix store.

  home.activation.atlasAuthorizedKeys =
    let
      key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINgdLtHTlrve339GJlHwVk9wFwSf+gNoRZe0lvJ1t0/D ci-host";
    in
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      keys="$HOME/.ssh/authorized_keys"
      run install -d -m 700 "$HOME/.ssh"
      if ! grep -qF ${lib.escapeShellArg key} "$keys" 2>/dev/null; then
        run sh -c 'printf "%s\n" "$1" >> "$2"' _ ${lib.escapeShellArg key} "$keys"
      fi
      run chmod 600 "$keys"
      command -v restorecon >/dev/null 2>&1 && run restorecon "$keys" || true
    '';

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
