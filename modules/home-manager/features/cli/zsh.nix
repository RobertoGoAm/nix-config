# cli zsh

{
  programs.zsh = {
    enable = true;

    autocd = true;

    autosuggestion = {
      enable = true;
    };

    enableCompletion = true;

    initContent = ''
      export PATH="$HOME/.rd/bin:$PATH"
      export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
      export KUBECONFIG="$HOME/.kube/config:$HOME/.kube/clusters/snippets-hetzner"
      export DOCKERHUB_USERNAME=robertogoam

      # Wrapper to notify when a long-running Claude task finishes

      # Auto-attach tmux on SSH login, except in a Herdr terminal (HC_TERMINAL_ID
      # or HERDR_ENV set): a pane reached over SSH, from the phone or another Mac,
      # can carry SSH_CONNECTION, and attaching there would hide every agent run
      # in the pane from Herdr.
      if [[ -n "$SSH_CONNECTION" && -z "$TMUX" && -z "$HC_TERMINAL_ID" && -z "$HERDR_ENV" ]]; then
        tmux attach-session -t remote || tmux new-session -s remote
      fi

      # Quick tmux remote session access
      alias tm='tmux attach-session -t remote || tmux new-session -s remote'

      # Run an interactive agent CLI inside the persistent `remote' tmux session.
      #
      # Each invocation gets its own tmux window, so starting a second agent
      # never interrupts a conversation already in flight, and closing the
      # terminal detaches instead of killing it. Already inside tmux there is
      # nothing to arrange, so the binary runs directly -- which is also what
      # stops the window we just created from re-entering this function.
      _agent_in_tmux() {
        local cmd="$1"; shift
        local current_dir="$PWD"
        if [[ -n "$TMUX" ]]; then
          command "$cmd" "$@"
        elif tmux has-session -t remote 2>/dev/null; then
          tmux new-window -t remote -n "$cmd" -c "$current_dir"
          tmux send-keys -t remote "$cmd $*" C-m
          tmux attach-session -t remote
        else
          tmux new-session -s remote -c "$current_dir" "$cmd $*; zsh -i"
        fi
      }

      # Resuming a conversation is the same idea in both CLIs, but spelled
      # differently: `claude --resume' / `-c', against `codex resume' with
      # `--last'. Both open a picker with no argument.
      #
      # Only codex goes through the tmux wrapper. claude runs bare so Herdr can
      # recognise it in the pane it was launched from; inside tmux it would be
      # hidden behind the multiplexer and never detected as an agent. Even codex
      # is wrapped only in an interactive shell outside Orca: Orca shows the agent
      # in its own tab, and an agent's own shell, which copies these functions
      # without their helper, runs the binary directly.
      _agent_wraps() { [[ -o interactive && -z "$ORCA_CLI_COMMAND" ]] && (( $+functions[_agent_in_tmux] )) }
      codex()  { if _agent_wraps; then _agent_in_tmux codex "$@"; else command codex "$@"; fi }

      # The rebuild's copyApps step rsyncs into ~/Applications/Home Manager Apps,
      # which macOS gates behind the App Management privilege. That grant is tied
      # to the calling app's code signature — and Alacritty and iTerm2 both come
      # from nix, so every rebuild rewrites the very binary whose grant it needs
      # and the next one fails with "Operation not permitted". Terminal.app is a
      # system app whose signature never changes, so grant it once and it holds.
      #
      # Set NIX_REBUILD_HERE=1 to stay in the current terminal. Over SSH that
      # happens automatically: `open -a Terminal` succeeds on a machine with a
      # console session, but the window opens on *that machine's* screen, so
      # from an SSH session the rebuild looks like it silently did nothing while
      # a window sits waiting for a password somewhere you cannot see. The App
      # Management grant is worth the indirection when there is a screen in
      # front of you and worthless when there is not.
      _nix_rebuild_in_terminal() {
        local fn="$1"
        local script
        script="$(mktemp -t nix-rebuild-XXXXXX)"
        {
          echo '#!/bin/zsh'
          echo 'source "$HOME/.zshrc" >/dev/null 2>&1'
          echo "NIX_REBUILD_HERE=1 $fn"
          # `rc`, not `status`: zsh reserves `status` as a read-only alias for
          # `$?`, so assigning to it aborts the script with "read-only variable"
          # before the exit code is ever captured.
          echo 'rc=$?'
          echo "rm -f '$script'"
          # Close this window on success only. Terminal exists here purely to own
          # the App Management grant, so a clean run should leave nothing behind
          # — but a failed one has to stay readable. Matching on tty closes this
          # window and never one you were working in.
          echo 'if [ $rc -eq 0 ]; then'
          echo '  osascript -e "tell application \"Terminal\" to close (every window whose tty is \"$(tty)\")" >/dev/null 2>&1'
          echo 'else'
          echo '  echo; echo "Rebuild failed (exit $rc) — window kept open."'
          echo 'fi'
        } > "$script"
        chmod +x "$script"
        echo "↗️  Running $fn in Terminal.app (App Management grant lives there)..."
        open -a Terminal "$script"
      }

      # Pull e-reader highlights into the vault. Driven by hand rather than on a
      # timer: there is nothing to sync until the reader actually produces a
      # clippings file, and the format is still unverified against hardware.
      #
      # Defaults to the reader mounted over USB, so the common case is a bare
      # `clippings`; any other path can be passed instead. Extra flags
      # (--dry-run, --folder) pass through.
      clippings() {
        local src="''${1:-/Volumes/XTEINK/My Clippings.txt}"
        [[ $# -gt 0 ]] && shift
        if [[ ! -f "$src" ]]; then
          echo "clippings: nothing at $src (is the reader plugged in?)" >&2
          return 1
        fi
        nix run "$HOME/nix-config#clippings-import" -- \
          "$src" --vault "$HOME/Documents/robertogoam" "$@"
      }

      # Rebuild from the committed flake.lock (reproducible, no input bumps) and
      # show the generation diff. Everyday command. Builds as the invoking user
      # with --impure so the private files in ~/.config/nix-secrets are read at
      # eval (running the whole rebuild under sudo evaluates as root, whose $HOME
      # falls back to /var/root and silently drops them); only activation is
      # escalated.
      nix-build() {
        if [[ "$TERM_PROGRAM" != "Apple_Terminal" && -z "$NIX_REBUILD_HERE" && -z "$SSH_CONNECTION" ]]; then
          _nix_rebuild_in_terminal nix-build
          return $?
        fi

        CONFIG_DIR="$HOME/nix-config"

        if [[ ! -d "$CONFIG_DIR" ]]; then
          echo "Config directory not found: $CONFIG_DIR"
          return 1
        fi

        echo "🔐 Requesting sudo authentication..."
        if ! sudo -v; then
          echo "Sudo authentication failed."
          return 1
        fi

        (
          cd "$CONFIG_DIR" || exit 1

          echo "⚙️ Building system (impure, as you)..."
          sys=$(nix build --impure --no-link --print-out-paths ".#darwinConfigurations.$(hostname -s).system") || exit 1

          echo "⚙️ Activating (sudo)..."
          sudo nix-env -p /nix/var/nix/profiles/system --set "$sys" || exit 1
          sudo "$sys/sw/bin/darwin-rebuild" activate || exit 1
        ) || return 1

        echo "🔍 Calculating generation diff..."

        current="$(basename "$(readlink /nix/var/nix/profiles/system)")"

        prev="$(find /nix/var/nix/profiles \
          -maxdepth 1 \
          -type l \
          -name 'system-*-link' \
          ! -name "$current" \
          -print \
          | sort -V \
          | tail -n 1 \
          | xargs basename)"

        if [[ -z "$prev" ]]; then
          echo "No previous generation found."
          return 0
        fi

        echo
        echo "Diffing: $prev → $current"
        echo

        nix store diff-closures \
          "/nix/var/nix/profiles/$prev" \
          "/nix/var/nix/profiles/$current"
      }

      # Bump flake inputs, then rebuild. Deliberate: upstream churn can break the
      # build (an input not yet caught up to a nixpkgs change). If that happens,
      # run `git restore flake.lock` and use `nix-build` until it's resolved.
      nix-update() {
        if [[ "$TERM_PROGRAM" != "Apple_Terminal" && -z "$NIX_REBUILD_HERE" && -z "$SSH_CONNECTION" ]]; then
          _nix_rebuild_in_terminal nix-update
          return $?
        fi

        CONFIG_DIR="$HOME/nix-config"

        if [[ ! -d "$CONFIG_DIR" ]]; then
          echo "Config directory not found: $CONFIG_DIR"
          return 1
        fi

        echo "🔄 Updating flake inputs..."
        ( cd "$CONFIG_DIR" && nix flake update ) || return 1

        nix-build

        # Only here, never in nix-build: nix-build is meant to reproduce the
        # committed pins exactly, so it has nothing to say about them. Updating
        # is this function's job, and flake.lock cannot reach the marketplace
        # extensions pinned by hand — this is the one place that reports them.
        # Non-fatal: drift is not a failed rebuild.
        echo
        echo "📌 Checking the pins flake.lock cannot reach..."
        check-pins "$CONFIG_DIR" || true
      };

      # What one build is doing, from its log: how much of what nix said it
      # would build and fetch it has, and the derivation or path it is on now.
      # nix-build-all shows this for each host every few seconds while they run.
      _nix_build_now() {
        local log=$1 planned_b planned_f built fetched now
        if ! command grep -qE "^(building|copying path) '|will be (built|fetched)" "$log" 2>/dev/null; then
          now=$(command grep -v '^[[:space:]]*$' "$log" 2>/dev/null | tail -n 1)
          print -r -- "''${now:-starting}"
          return
        fi
        planned_b=$(command grep -oE "these [0-9]+ derivations will be built|this derivation will be built" "$log" |
          awk '{ s += ($1 == "this") ? 1 : $2 } END { print s + 0 }')
        planned_f=$(command grep -oE "these [0-9]+ paths will be fetched|this path will be fetched" "$log" |
          awk '{ s += ($1 == "this") ? 1 : $2 } END { print s + 0 }')
        built=$(command grep -c "^building '" "$log")
        fetched=$(command grep -c "^copying path '" "$log")
        now=$(command grep -E "^(building|copying path) '" "$log" | tail -n 1 |
          sed -E "s|^building '/nix/store/[a-z0-9]{32}-|building |; s|^copying path '/nix/store/[a-z0-9]{32}-|fetching |; s|'.*||; s|\\.drv$||")
        local -a parts
        (( built || planned_b )) && parts+=( "built $built''${''${planned_b:#0}:+/$planned_b}" )
        (( fetched || planned_f )) && parts+=( "fetched $fetched''${''${planned_f:#0}:+/$planned_f}" )
        [[ -n $now ]] && parts+=( "$now" )
        print -r -- "''${(j: · :)parts}"
      }

      # Every machine at once, all on this Mac's flake.lock: vulcan's and atlas's
      # checkouts are fast-forwarded to origin with their own lock set aside and
      # this one copied in, so an input bumped here (nix-update-all) never stops
      # their merge and every machine builds the same pins. The builds run side
      # by side: this Mac's, vulcan's over SSH and atlas's whole
      # home-manager switch, which needs no sudo and runs in a user unit of its
      # own so it survives restarting the services it changes, and argos's
      # argos-deploy, which builds and switches on argos itself with no
      # password (the committed tree: a lock nix-update-all just bumped reaches
      # it once committed). Each writes to a log of its own, so their output
      # never interleaves, and while they run a line per host, redrawn every
      # few seconds, says how long it has taken and what it is building or
      # fetching. Only then, one after
      # the other, the two Macs activate, as each asks for its sudo password and
      # two prompts can't share one terminal. A failed build shows the end of
      # its log and nothing is activated.
      nix-build-all() {
        if [[ "$TERM_PROGRAM" != "Apple_Terminal" && -z "$NIX_REBUILD_HERE" && -z "$SSH_CONNECTION" ]]; then
          _nix_rebuild_in_terminal nix-build-all
          return $?
        fi

        setopt local_options no_monitor no_notify
        local host logs here vul failed=0 name pid
        host=$(hostname -s)
        logs=$(mktemp -d -t nix-build-all.XXXXXX) && [[ -d "$logs" ]] || { echo "nix-build-all: no log directory" >&2; return 1; }

        echo "🔐 sudo for $host, asked now so the builds can run unattended..."
        sudo -v || return 1

        echo "⚙️  Building $host and vulcan, switching atlas and argos, side by side..."
        # "$!" is quoted wherever it is stored: assigned unquoted to an
        # associative array element, zsh stores the two characters "$!", not
        # the PID.
        local -A pid rc took
        local -a order=( "$host" ) skipped=()
        ( cd "$HOME/nix-config" && nix build --impure --no-link --print-out-paths ".#darwinConfigurations.$host.system" ) \
          >"$logs/$host.out" 2>"$logs/$host.log" &
        pid[$host]="$!"

        # A host that does not answer within a few seconds is skipped rather
        # than failed: atlas in a memory test or argos mid-reboot says nothing
        # about this flake.lock, and the Macs still activate without them. A
        # build that runs and fails still stops every activation, as before.
        _nix_reachable() { ssh -o ConnectTimeout=5 -o BatchMode=yes "$1" true 2>/dev/null; }
        # Activation rewrites the Work VDI installer files in the checkout (the
        # top level of portable/work-vdi and its helpers) from the lock it was
        # built with, which is this Mac's and can be newer than the commit, so
        # they are set aside with the lock: the next switch writes them again.
        # The generator sources under portable/work-vdi/export are left alone.
        local sync='cd ~/nix-config && git checkout -q -- flake.lock ":(glob)portable/work-vdi/*" portable/work-vdi/helpers && git fetch -q origin && git merge --ff-only -q origin/master'
        if _nix_reachable vulcan; then
          { ssh vulcan "$sync" && scp -q "$HOME/nix-config/flake.lock" vulcan:nix-config/flake.lock &&
            ssh vulcan 'cd ~/nix-config && nix build --impure --no-link --print-out-paths .#darwinConfigurations.vulcan.system'; } \
            >"$logs/vulcan.out" 2>"$logs/vulcan.log" &
          pid[vulcan]="$!"; order+=( vulcan )
        else
          skipped+=( vulcan )
        fi
        if _nix_reachable atlas; then
          { ssh atlas "$sync" && scp -q "$HOME/nix-config/flake.lock" atlas:nix-config/flake.lock &&
            ssh atlas 'cd ~/nix-config &&
            systemd-run --user --unit atlas-home --collect --wait --quiet bash -lc \
              ". /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; cd ~/nix-config && home-manager switch --flake .#robertogoam@atlas --impure";
            rc=$?; journalctl --user -u atlas-home -o cat --no-pager -n 5; exit $rc'; } \
            >"$logs/atlas.log" 2>&1 &
          pid[atlas]="$!"; order+=( atlas )
        else
          skipped+=( atlas )
        fi
        if _nix_reachable "''${ARGOS_HOST:-argos}"; then
          argos-deploy >"$logs/argos.log" 2>&1 &
          pid[argos]="$!"; order+=( argos )
        else
          skipped+=( argos )
        fi
        for name in $skipped; do
          echo "  ⏭ $name did not answer; skipped"
        done

        local start=$SECONDS drawn=0 line mark e
        while :; do
          for name in $order; do
            if [[ -z ''${rc[$name]} ]] && ! kill -0 ''${pid[$name]} 2>/dev/null; then
              wait ''${pid[$name]}
              rc[$name]=$?
              took[$name]=$(( SECONDS - start ))
            fi
          done
          if [[ -t 1 ]]; then
            (( drawn )) && printf '\e[%dA' $drawn
            for name in $order; do
              if [[ -n ''${rc[$name]} ]]; then
                e=''${took[$name]}
                (( rc[$name] == 0 )) && mark="✓" || mark="✗"
                line="  $mark ''${(r:11:)name} $(printf '%02d:%02d' $(( e / 60 )) $(( e % 60 )))"
              else
                e=$(( SECONDS - start ))
                line="  ⏳ ''${(r:11:)name} $(printf '%02d:%02d' $(( e / 60 )) $(( e % 60 )))  $(_nix_build_now "$logs/$name.log")"
              fi
              printf '\e[K%s\n' "''${line[1,COLUMNS-3]}"
            done
            drawn=''${#order}
          fi
          (( ''${#rc} == ''${#order} )) && break
          sleep 3
        done
        for name in $order; do
          if (( rc[$name] == 0 )); then
            [[ -t 1 ]] || echo "  ✓ $name"
          else
            echo "  ✗ $name, the end of $logs/$name.log:"
            tail -n 15 "$logs/$name.log" | sed 's/^/      /'
            failed=1
          fi
        done
        (( failed )) && { echo "Nothing activated."; return 1; }

        here=$(<"$logs/$host.out")

        echo
        echo "⚙️  Activating $host..."
        sudo nix-env -p /nix/var/nix/profiles/system --set "$here" &&
          sudo "$here/sw/bin/darwin-rebuild" activate || return 1

        if [[ -n ''${pid[vulcan]} ]]; then
          vul=$(<"$logs/vulcan.out")
          echo
          echo "⚙️  Activating vulcan (its sudo password)..."
          ssh -t vulcan "sudo nix-env -p /nix/var/nix/profiles/system --set $vul && sudo $vul/sw/bin/darwin-rebuild activate" || return 1
        fi

        rm -rf "$logs"
        echo
        echo "✅ Rebuilt: ''${(j:, :)order}."
        (( ''${#skipped} )) && echo "⏭  Skipped, not reachable: ''${(j:, :)skipped}. Run nix-build-all again once they are up."
        return 0
      }

      # Bump flake inputs here, give vulcan and atlas the same flake.lock, then
      # rebuild all three. If the bump breaks a build, `git restore flake.lock`
      # here and run nix-build-all, which copies nothing.
      nix-update-all() {
        if [[ "$TERM_PROGRAM" != "Apple_Terminal" && -z "$NIX_REBUILD_HERE" && -z "$SSH_CONNECTION" ]]; then
          _nix_rebuild_in_terminal nix-update-all
          return $?
        fi

        echo "🔄 Updating flake inputs..."
        ( cd "$HOME/nix-config" && nix flake update ) || return 1
        scp -q "$HOME/nix-config/flake.lock" vulcan:nix-config/flake.lock || return 1
        scp -q "$HOME/nix-config/flake.lock" atlas:nix-config/flake.lock || return 1

        nix-build-all
      }

      # argos, the observability VPS, builds itself: this sends it the
      # committed nix-config (HEAD, never uncommitted work) and
      # nix-secrets/argos, then has it switch. Its nightly upgrade builds from
      # the same copy. ARGOS_HOST reaches it another way, such as
      # robertogoam@<its public address> before the tailnet is up.
      argos-deploy() {
        local host=''${ARGOS_HOST:-argos} rev
        local ssh=(ssh -i "$HOME/.ssh/ergo-telemetry" -o IdentitiesOnly=yes)
        rev=$(git -C "$HOME/nix-config" rev-parse --short HEAD) || return 1
        git -C "$HOME/nix-config" diff --quiet HEAD -- . ':!flake.lock' ||
          echo "⚠️  Uncommitted changes in nix-config are not deployed."
        echo "📦 Sending nix-config $rev and nix-secrets/argos to $host..."
        # Each tree is unpacked beside the old one and swapped in, so a
        # transfer that breaks off leaves the last good copy.
        local send='set -e; d=/var/lib/argos/$1; sudo install -d -m 700 /var/lib/argos; sudo rm -rf "$d.new"; sudo install -d -m 700 "$d.new"; sudo tar -x -C "$d.new" --no-same-owner; sudo chmod -R go= "$d.new"; sudo rm -rf "$d.old"; ! sudo test -e "$d" || sudo mv "$d" "$d.old"; sudo mv "$d.new" "$d"; sudo rm -rf "$d.old"'
        git -C "$HOME/nix-config" archive HEAD | "''${ssh[@]}" "$host" sh -c "'$send'" _ nix-config &&
          tar -C "$HOME/.config/nix-secrets/argos" -c . | "''${ssh[@]}" "$host" sh -c "'$send'" _ private || return 1
        echo "⚙️  Building and switching on $host..."
        "''${ssh[@]}" "$host" sudo nixos-rebuild switch --impure --flake path:/var/lib/argos/nix-config#argos -L
      }
    '';

    oh-my-zsh = {
      enable = true;
      plugins = [
        "bgnotify"
        "colorize"
        "direnv"
        "docker"
        "docker-compose"
        "gh"
        "git"
        "git-commit"
        "kubectl"
        "mise"
        "ngrok"
        "pm2"
        "sudo"
        "tailscale"
        "terraform"
        "tmux"
      ];
    };

    syntaxHighlighting = {
      enable = true;
    };
  };

  home.file.".hushlogin" = {
    text = "";
  };
}
