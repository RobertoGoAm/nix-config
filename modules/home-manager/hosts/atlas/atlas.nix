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

  # Secrets: atlas's own, and nothing else

  # CI jobs on atlas run privileged, so whatever atlas can decrypt, a compromised
  # job can read. It never gets the Macs' age key or secrets.yaml. It has a key of
  # its own, =~/.config/sops/age/atlas.txt=, which opens only
  # =~/.config/nix-secrets/atlas-secrets.yaml=; nix-secrets' =.sops.yaml=
  # encrypts that file to atlas's key and the Macs' keys, so the Macs can edit it.
  # The shared security module, which expects the Macs' key, stays off here.

  features.security.sops.enable = false;

  sops = {
    defaultSopsFile = "${config.home.homeDirectory}/.config/nix-secrets/atlas-secrets.yaml";
    validateSopsFiles = false;
    age.keyFile = "${config.home.homeDirectory}/.config/sops/age/atlas.txt";
  };

  # CI, agents, gaming, or AI

  # atlas spends its time running CI, or the agents' task sessions with CI
  # paused, and gives way on demand. Switching on an Xbox controller opens
  # Steam's Big Picture for gaming, and closing Big Picture, closing the game, or
  # putting the computer to sleep hands it back. AI work usually runs beside the
  # runners; work that wants all of atlas, such as fine-tuning or image and video
  # generation, asks for it with =atlas-mode ai -- <command>=, which waits for
  # CI's running jobs to finish, runs the command, and hands atlas back when it
  # exits. =atlas-mode ai=, =atlas-mode ci= and =atlas-mode agents= switch by
  # hand.

  # =ci= and =agents= are the modes atlas comes back to, and the one chosen last
  # is kept in =~/.local/state/atlas-mode/base=, so it outlives a reboot. In
  # =agents= the runners stand by, and the task sessions singularity's planning
  # session dispatches here, as one of its agent hosts, have the machine.

  # =atlas-mode.py= holds the rules. It keeps the mode in
  # =$XDG_RUNTIME_DIR/atlas-mode/mode= and runs =~/.config/atlas-mode/hook= with
  # the new mode at each switch. The runners are singularity's own compose stack,
  # not nix-config's, so they hook in there: the hook is theirs to write, and on
  # the way into ai it should return once the running jobs have finished. The
  # daemon starts at boot through linger, so AI work over SSH needs nobody logged
  # in, and reads the desktop's variables once KDE has started. The mode itself
  # lives in the runtime directory, so a reboot starts again in the mode atlas
  # comes back to rather than in a game or AI work that ended with it.

  home.packages = [ atlasMode ];

  systemd.user.services.atlas-mode = {
    Unit.Description = "atlas-mode: CI, agents, gaming or AI";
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

  # The mode shows in KDE's panel too: a letter on a colour, C blue for CI, A teal
  # for the agents, G green for gaming, A amber while CI drains and purple once AI
  # has atlas, and the reason in its tooltip. Its menu switches the mode as the
  # commands do; AI from there holds until CI or the agents are chosen again. Qt from Nix draws through XWayland,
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

  # Steam starts with gaming, not at login. Started hidden at login (Bazzite's
  # autostart, =bazzite-steam -silent=), it sat for hours and then took a
  # connected controller without acting on it, or opened no window at all, until
  # it was restarted. Gaming's =steam steam://open/bigpicture= starts it when it
  # isn't running, straight into Big Picture, within atlas-mode's minute for
  # Big Picture to show. An autostart entry of the same name marked =Hidden=
  # turns Bazzite's off; =force= replaces the copy Bazzite put there.

  xdg.configFile."autostart/steam.desktop" = {
    force = true;
    text = ''
      [Desktop Entry]
      Type=Application
      Name=Steam
      Hidden=true
    '';
  };

  # The runners' keys

  # singularity's runners read their GitHub App key and the repository's
  # read-only deploy key from =~/.config/singularity/runners=. Activation
  # decrypts both from atlas's secrets into real files there, mode 600, so the
  # runners' containers can mount them; they never enter the Nix store. A file
  # that already holds the same key is left as it is, and nothing happens
  # without atlas's key.

  home.activation.atlasRunnerKeys = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    dir="$HOME/.config/singularity/runners"
    key="$HOME/.config/sops/age/atlas.txt"
    secrets="$HOME/.config/nix-secrets/atlas-secrets.yaml"
    run install -d -m 700 "$HOME/.config/singularity" "$dir"
    if [ -f "$key" ] && [ -f "$secrets" ]; then
      for pair in singularity_runners_app_key:app.pem singularity_runners_deploy_key:deploy_key; do
        name=''${pair%%:*} file="$dir/''${pair#*:}"
        new=$(umask 077; mktemp "$dir/.new.XXXXXX")
        if SOPS_AGE_KEY_FILE="$key" ${pkgs.sops}/bin/sops -d --extract "[\"$name\"]" "$secrets" > "$new" 2>/dev/null; then
          if cmp -s "$new" "$file"; then
            rm -f "$new"
          else
            run mv -f "$new" "$file"
          fi
          run chmod 600 "$file"
        else
          rm -f "$new"
          warnEcho "atlas: couldn't decrypt $name"
        fi
      done
    fi
  '';

  # atlas-guard's Telegram bot

  # atlas-guard (the image's =/usr/bin/atlas-guard=), the root service that
  # reboots atlas before a failing kernel or filesystem locks it up, alerts with
  # atlas's own Telegram bot, the =netdata_telegram= secret. Activation writes it
  # to =/etc/atlas-guard/telegram.env=, readable by root only. The file is root's,
  # so what was written is remembered as a digest in
  # =~/.local/state/atlas/guard-telegram.sha256=, and sudo is only needed when the
  # secret changes; a switch with no sudo at hand (=nix-build-all= runs it
  # unattended) then warns and goes on, and the next one from a terminal with
  # =sudo -v= done writes it. Until the secret exists, nothing happens.

  home.activation.atlasGuardTelegram = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    key="$HOME/.config/sops/age/atlas.txt"
    secrets="$HOME/.config/nix-secrets/atlas-secrets.yaml"
    written="$HOME/.local/state/atlas/guard-telegram.sha256"
    if [ -f "$key" ] && grep -q '^netdata_telegram:' "$secrets" 2>/dev/null; then
      new=$(umask 077; mktemp)
      if SOPS_AGE_KEY_FILE="$key" ${pkgs.sops}/bin/sops -d --extract '["netdata_telegram"]' "$secrets" > "$new" 2>/dev/null; then
        sum=$(sha256sum < "$new" | cut -d' ' -f1)
        if [ "$sum" != "$(cat "$written" 2>/dev/null)" ]; then
          if /usr/bin/sudo -n true 2>/dev/null; then
            run /usr/bin/sudo -n install -d -m 0700 /etc/atlas-guard
            run /usr/bin/sudo -n install -m 0400 -o root -g root "$new" /etc/atlas-guard/telegram.env
            run mkdir -p "$(dirname "$written")"
            [ -n "''${DRY_RUN:-}" ] || printf '%s\n' "$sum" > "$written"
          else
            warnEcho "atlas: atlas-guard's telegram.env needs writing; switch again after sudo -v"
          fi
        fi
      else
        warnEcho "atlas: couldn't decrypt netdata_telegram"
      fi
      rm -f "$new"
    fi
  '';

  # CI's runners are watched

  # Every 3 minutes a user timer runs =make -C ~/singularity runners-check=,
  # singularity's own check, which names any slot that isn't up. It only looks:
  # starting or stopping the slots is singularity's job. After 3 failures in a
  # row, 9 minutes, atlas's Telegram bot sends the check's output once, and once
  # more when the check passes again. A message Telegram didn't take is sent again
  # at the next failure.

  # The bot's token and the chat ID are the same =netdata_telegram= secret as
  # argos's alerts use, decrypted at activation into a copy only this user reads.

  home.activation.atlasAlertsTelegram = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    key="$HOME/.config/sops/age/atlas.txt"
    secrets="$HOME/.config/nix-secrets/atlas-secrets.yaml"
    if [ -f "$key" ] && grep -q '^netdata_telegram:' "$secrets" 2>/dev/null; then
      run install -d -m 700 "$HOME/.config/atlas-alerts"
      new=$(umask 077; mktemp "$HOME/.config/atlas-alerts/.new.XXXXXX")
      if SOPS_AGE_KEY_FILE="$key" ${pkgs.sops}/bin/sops -d --extract '["netdata_telegram"]' "$secrets" > "$new" 2>/dev/null; then
        run mv -f "$new" "$HOME/.config/atlas-alerts/telegram.env"
      else
        rm -f "$new"
        warnEcho "atlas: couldn't decrypt netdata_telegram"
      fi
    fi
  '';

  systemd.user.services.runners-check =
    let
      check = pkgs.writeShellApplication {
        name = "runners-check";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
        ];
        text = ''
          state=''${XDG_STATE_HOME:-$HOME/.local/state}/runners-check
          mkdir -p "$state"
          failures=$(cat "$state/failures" 2>/dev/null || echo 0)

          # Telegram, with the token in curl's config on stdin, out of the process list
          send() {
            [ -r "$HOME/.config/atlas-alerts/telegram.env" ] || return 1
            # shellcheck disable=SC1091
            . "$HOME/.config/atlas-alerts/telegram.env"
            printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TELEGRAM_BOT_TOKEN" |
              curl --fail --silent --show-error --max-time 20 --output /dev/null --config - \
                --data-urlencode "chat_id=$DEFAULT_RECIPIENT_TELEGRAM" \
                --data-urlencode "text=$(printf '%s' "$1" | head -c 3900)"
          }

          if out=$(timeout 150 make -s -C "$HOME/singularity" runners-check 2>&1); then
            if [ "$failures" -ge 3 ]; then
              send "✅ atlas: make runners-check passes again" || true
            fi
            echo 0 >"$state/failures"
            exit 0
          fi

          failures=$((failures + 1))
          printf '%s\n' "$out" >&2
          if [ "$failures" -eq 3 ]; then
            if ! send "⚠️ atlas: make runners-check failed 3 times in a row, over 9 minutes

          $out"; then
              failures=2
            fi
          fi
          echo "$failures" >"$state/failures"
          exit 1
        '';
      };
    in
    {
      Unit.Description = "singularity's runners-check, with a Telegram alert after 3 failures in a row";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe check;
        # make and docker are the system's
        Environment = [ "PATH=/usr/bin:/bin" ];
      };
    };

  systemd.user.timers.runners-check = {
    Unit.Description = "singularity's runners-check every 3 minutes";
    Timer = {
      OnBootSec = "3min";
      OnUnitActiveSec = "3min";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # CI follows the mode

  # atlas runs runners for more than one project, and from more than one CI, so
  # atlas-mode knows none of them. Its hook runs every executable in
  # =~/.config/atlas-mode/hooks.d=, all at once, with the mode (=ci=, =agents=,
  # =gaming= or =ai=) and the reason. Each project puts its own there, to stop its
  # runners taking new jobs outside CI mode and start them again in it; a
  # project's hook may also wait for its own jobs before it returns.

  # On the way into AI mode, atlas-mode reports atlas as free once the hook exits
  # 0, so the hook returns only when
  # - every project's hook has exited 0;
  # - no CI job is running, by the job processes below, whichever project or CI
  #   they belong to; =Runner.Worker= is the one a GitHub Actions runner starts for
  #   each job, inside its container, where the host sees it;
  # - and when runners are there (=Runner.Listener=, any GitHub Actions runner) but
  #   no hook is, it exits 3: nothing stops new jobs, so atlas-mode keeps waiting
  #   rather than say CI is done.
  # A CI whose jobs show no such process lists its own in =jobProcesses=, or waits
  # for them in its hook.

  xdg.configFile."atlas-mode/hook".source =
    let
      # A process per running job, and a process per runner, across every CI here
      jobProcesses = [ "Runner.Worker" ];
      runnerProcesses = [ "Runner.Listener" ];
      running =
        names: lib.concatMapStringsSep " || " (n: "pgrep -x ${lib.escapeShellArg n} >/dev/null") names;
    in
    pkgs.writeShellScript "atlas-mode-hook" ''
      mode=$1
      why=$2
      pids=""
      for hook in "$HOME"/.config/atlas-mode/hooks.d/*; do
        [ -f "$hook" ] && [ -x "$hook" ] || continue
        "$hook" "$mode" "$why" &
        pids="$pids $!"
      done
      status=0
      for pid in $pids; do
        wait "$pid" || status=$?
      done
      [ "$mode" = ai ] || exit "$status"
      [ "$status" = 0 ] || exit "$status"
      if [ -z "$pids" ] && { ${running runnerProcesses}; }; then
        echo "atlas-mode hook: runners are here but no hook in hooks.d pauses them" >&2
        exit 3
      fi
      while ${running jobProcesses}; do
        sleep 10
      done
    '';

  # Never asleep on its own

  # A CI host that suspends when nobody touches it runs no CI, so KDE never
  # sleeps on mains power by itself; sleeping is something I do. kwriteconfig6
  # sets the two keys and leaves the rest of KDE's power settings to it.

  home.activation.atlasNoIdleSleep = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ -x /usr/bin/kwriteconfig6 ]; then
      run /usr/bin/kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendAction 0
      run /usr/bin/kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendIdleTimeoutSec 0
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
      [ -x /usr/sbin/restorecon ] && run /usr/sbin/restorecon "$keys" || true
    '';

  # The keyboard, as on the Macs

  # keyd gives the Magic Keyboard Colemak and the nav and symbol layers that
  # Karabiner gives the Macs: Caps held for =hnei= arrows, right Option for
  # symbols, and the taps. The image builds keyd in; home-manager's =keyd-setup=
  # writes its config to =/etc/keyd= and reloads it (provision.sh runs it).
  # Activation reaches KDE's own tools by their full path, as home-manager runs it
  # without =/usr/bin= on its PATH.

  # Three of the taps send shortcuts for the desktop to catch. KDE already takes
  # Meta+Tab, which a right-Shift tap sends, for switching windows; the other two
  # are bound here: a left-Cmd tap's Ctrl+Alt+W opens Present Windows, the
  # analog of Raycast's window switcher, and Esc's Hyper+Space opens KRunner, the
  # launcher. Each is added beside KDE's own keys, which stay, and only when
  # missing. KDE reads them at the next login.

  home.activation.atlasKdeShortcuts = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ -x /usr/bin/kwriteconfig6 ]; then
      file=kglobalshortcutsrc
      tab=$(printf '\t')
      # with KEYS: the key list plus EXTRA, unless it's there already
      with() {
        case "$tab$1$tab" in
          *"$tab$2$tab"*) printf '%s' "$1" ;;
          *) printf '%s' "$1$tab$2" ;;
        esac
      }
      # KWin's entries read "keys,default keys,name"
      current=$(/usr/bin/kreadconfig6 --file "$file" --group kwin --key Expose)
      default="Ctrl+F9''${tab}Meta+F9"
      keys=$(with "''${current%%,*}" "Ctrl+Alt+W")
      [ -n "''${current%%,*}" ] || keys=$(with "$default" "Ctrl+Alt+W")
      want="$keys,$default,Toggle Present Windows (Current desktop)"
      [ "$current" = "$want" ] || run /usr/bin/kwriteconfig6 --file "$file" --group kwin --key Expose "$want"
      # A service's entry is the keys alone
      current=$(/usr/bin/kreadconfig6 --file "$file" --group services --group org.kde.krunner.desktop --key _launch)
      keys=$(with "''${current:-Alt+Space''${tab}Alt+F2''${tab}Search}" "Meta+Ctrl+Alt+Shift+Space")
      [ "$current" = "$keys" ] || run /usr/bin/kwriteconfig6 --file "$file" --group services --group org.kde.krunner.desktop --key _launch "$keys"
    fi
  '';

  # Tiling, as OmniWM does on the Macs

  # Krohnkite tiles KDE's windows, and takes OmniWM's keys, Option being Alt
  # here: Alt with =hnei= moves the focus, Alt+Shift with =hnei= moves the window,
  # Alt+1 to 9 switches desktop and Alt+Shift+1 to 9 sends the window there,
  # Alt+Shift+Return makes it full screen, Alt+= and Alt+- widen and narrow the
  # main column (OmniWM's Option+= and Option+-; its comma and period pair
  # would need KDE's escaped commas), and Alt+T stacks the windows like OmniWM's tabbed column. Those
  # keys win over the apps', as they do on the Mac: Alt+1 to 9 no longer switches
  # browser tabs, and Alt+E no longer opens an Edit menu. Steam stays floating,
  # and games, being full screen, are never tiled. KWin picks it all up at the
  # next login.

  xdg.dataFile."kwin/scripts/krohnkite".source =
    "${pkgs.kdePackages.krohnkite}/share/kwin/scripts/krohnkite";

  home.activation.atlasTiling = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ -x /usr/bin/kwriteconfig6 ]; then
      set_conf() {
        file=$1 key=$2 value=$3
        shift 3
        current=$(/usr/bin/kreadconfig6 --file "$file" "$@" --key "$key")
        [ "$current" = "$value" ] || run /usr/bin/kwriteconfig6 --file "$file" "$@" --key "$key" "$value"
      }
      # A KWin shortcut reads "keys,default keys,name"
      bind() {
        current=$(/usr/bin/kreadconfig6 --file kglobalshortcutsrc --group kwin --key "$1")
        [ "''${current%%,*}" = "$2" ] || run /usr/bin/kwriteconfig6 --file kglobalshortcutsrc --group kwin --key "$1" "$2,$2,$3"
      }
      set_conf kwinrc krohnkiteEnabled true --group Plugins
      set_conf kwinrc floatingClass "steam,steamwebhelper" --group Script-krohnkite
      set_conf kwinrc Number 9 --group Desktops
      set_conf kwinrc Rows 1 --group Desktops
      bind KrohnkiteFocusLeft Alt+H "Krohnkite: Focus Left"
      bind KrohnkiteFocusDown Alt+N "Krohnkite: Focus Down"
      bind KrohnkiteFocusUp Alt+E "Krohnkite: Focus Up"
      bind KrohnkiteFocusRight Alt+I "Krohnkite: Focus Right"
      bind KrohnkiteShiftLeft Alt+Shift+H "Krohnkite: Move Left"
      bind KrohnkiteShiftDown Alt+Shift+N "Krohnkite: Move Down"
      bind KrohnkiteShiftUp Alt+Shift+E "Krohnkite: Move Up"
      bind KrohnkiteShiftRight Alt+Shift+I "Krohnkite: Move Right"
      bind KrohnkiteIncrease "Alt+=" "Krohnkite: Increase"
      bind KrohnkiteDecrease "Alt+-" "Krohnkite: Decrease"
      bind KrohnkiteMonocleLayout Alt+T "Krohnkite: Monocle Layout"
      bind "Window Fullscreen" Alt+Shift+Return "Make Window Fullscreen"
      for n in 1 2 3 4 5 6 7 8 9; do
        bind "Switch to Desktop $n" "Alt+$n" "Switch to Desktop $n"
        bind "Window to Desktop $n" "Alt+Shift+$n" "Window to Desktop $n"
      done
    fi
  '';

  # No Serena

  # The shared Claude module installs Serena through uv on every switch, and on
  # atlas that fails every time: one of its dependencies compiles C, and Bazzite
  # ships no compiler, nor should a CI host. Atlas skips the install, and Serena's
  # hooks, which exit when its binary is missing, stay inert.

  home.activation.serenaTools = lib.mkForce (lib.hm.dag.entryAfter [ "writeBoundary" ] "");

  # gh keeps its token in a file

  # gh on atlas reads its token from =~/.config/gh/hosts.yml=, never from KDE's
  # wallet. The agents' sessions start over SSH, and there a locked wallet answers
  # gh with an unlock dialog on atlas's screen: gh, =gh auth status= and every
  # =git push= through gh's credential helper wait on it with nobody to answer.
  # With no session bus gh gives up on the wallet at once and reads the file, which
  # =gh auth login --insecure-storage= writes, readable by this user alone.

  # =gh auth login= also rewrites =config.yml=, which home-manager keeps as a link
  # into the store, and fails there. Signing in takes a writable copy for the
  # login and the link back afterwards:

  # #+begin_example
  # cd ~/.config/gh && t=$(readlink config.yml) && cp --remove-destination "$t" config.yml &&
  #   chmod 600 config.yml && gh auth login --hostname github.com --git-protocol https --insecure-storage
  # ln -sfn "$t" ~/.config/gh/config.yml
  # #+end_example

  programs.gh.package = pkgs.symlinkJoin {
    name = "gh-without-wallet";
    paths = [ pkgs.gh ];
    meta.mainProgram = "gh";
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/gh --set DBUS_SESSION_BUS_ADDRESS disabled:
    '';
  };

  # Modules

  # The command line, the development tools a terminal needs (git, nvim with the
  # Macs' =hnei= keys, Java, uv), yt-dlp, and the security tooling. Nothing that
  # holds a login: CI jobs here run privileged and could read it, so mail, notes,
  # browsers and chat stay on the Macs. The desktop is Bazzite's KDE, and games
  # come from Steam, not from Nix.

  imports = [
    inputs.nixvim.homeModules.nixvim
    inputs.sops-nix.homeManagerModules.sops
    ../../features/cli
    ../../features/development/git.nix
    ../../features/development/java.nix
    ../../features/development/nvim
    ../../features/development/uv.nix
    ../../features/media/yt-dlp.nix
    ../../features/productivity/keyd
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
