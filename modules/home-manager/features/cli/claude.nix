# cli claude

{
  config,
  lib,
  pkgs,
  ...
}:
let

  # The status line under the prompt: where this session stands

  # Claude Code draws one line of your own beneath the input box and refreshes it
  # as the conversation moves, by running a command and reading its stdout. The
  # whole session arrives on that command's stdin as JSON.

  # [[https://github.com/jarrodwatts/claude-hud][claude-hud]] renders it. It
  # reports the same figures a shell script could reach -- model, project, branch,
  # context window, rate limit utilisation, cost -- and the ones it could not
  # without parsing the transcript itself: which tools are running, which
  # subagents are out, and how far down the todo list the turn has got.

  # Pinned to a tag and run under node, which is the whole packaging: =dist/= is
  # committed built, and the package declares no runtime dependencies.

  # The plugin marketplace is deliberately not used. The =statusLine= entry
  # =/claude-hud:setup= would write is declared below instead, so the pinned tag
  # is what runs: a declared key wins over the file on every activation.
  # =~/.claude/claude-hud.json= holds the display config and is left
  # unmanaged, so it stays editable without a rebuild.

  rtk-shim = pkgs.writeShellScriptBin "rtk" ''
    exec /opt/homebrew/bin/rtk "$@"
  '';

  hud = pkgs.fetchFromGitHub {
    owner = "jarrodwatts";
    repo = "claude-hud";
    rev = "v0.8.0";
    hash = "sha256-2Oo5cI8Xq0MgRkDshJ9Ls56n6++975R4+fqNJpF0ZCQ=";
  };

  # Claude Code's own themes (=dark=, =light=, and =auto=, which picks one of them
  # from the background the terminal reports) paint with fixed colours of their
  # own, so in a terminal themed otherwise, Tokyo Night in Herdr, Ghostty and
  # Emacs here, Claude reads as a different scheme. =dark-ansi= draws with the
  # terminal's sixteen colours instead, so it follows whatever theme the terminal
  # has. No ANSI theme follows the system's appearance; the terminal's light
  # palette (Tokyo Night Day) still gives it its own colours, only on dark-theme
  # roles.

  # The status line's stdin is also the only place Claude Code states how much of
  # the subscription's limits are used: =rate_limits.five_hour= and =.seven_day=,
  # each a =used_percentage= and a =resets_at=. The command keeps the latest of
  # them in =usage.json= of the config folder the session runs under
  # (=~/.claude= for the personal account, =~/.claude-work= for the company one),
  # written to a temporary file and moved into place so a reader never sees half
  # of it, and the Herdr desktop toolbar (=herdr.org=) shows them beside the
  # account. A session without the field (an API key, an old version) leaves the
  # file as it was.

  # The same stdin says which model and effort the session runs at, =effort.level=
  # included when nothing chose one (it is then the model's default), and Claude
  # Code runs the command again on =/effort= and =/model=. In a Herdr terminal
  # (=HC_TERMINAL_ID= set) the command keeps those under
  # =~/.cache/claude-status/<terminal>.json=, which the toolbar reads for the
  # focused Claude: what is drawn on the screen is not enough, as claude-hud leaves
  # the effort out of its line at times, and a line scrolled into the history is
  # an old one.

  statusLine = pkgs.writeShellScript "claude-statusline" ''
    input="$(cat)"
    dir="''${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    if limits="$(printf '%s' "$input" | ${lib.getExe pkgs.jq} -ce 'select(.rate_limits != null) | {rate_limits, at: (now | floor)}' 2>/dev/null)"; then
      printf '%s\n' "$limits" > "$dir/usage.json.$$" && mv -f "$dir/usage.json.$$" "$dir/usage.json"
    fi
    term="''${HC_TERMINAL_ID:-}"
    case "$term" in
    "" | *[!A-Za-z0-9_-]*) ;;
    *)
      status="$HOME/.cache/claude-status"
      if seen="$(printf '%s' "$input" | ${lib.getExe pkgs.jq} -ce '{model: .model.display_name, id: .model.id, effort: (.effort | if type == "object" then .level else . end), at: (now | floor)}' 2>/dev/null)"; then
        mkdir -p "$status" && printf '%s\n' "$seen" > "$status/$term.json.$$" && mv -f "$status/$term.json.$$" "$status/$term.json"
      fi
      ;;
    esac
    printf '%s' "$input" | exec ${lib.getExe pkgs.nodejs} ${hud}/dist/index.js
  '';

  # The free limit resets each account still holds

  # Anthropic hands out free limit resets now and then, such as one Fable reset
  # per Max account at a model launch: a grant that, spent with =/limit-reset=,
  # clears the weekly limit. Claude Code shows them only inside that command, and
  # the status line's stdin does not carry them, so the count comes from where
  # Claude Code gets it: =GET /api/oauth/usage?cedar_ember=1= on
  # =api.anthropic.com=, whose =cedar_ember= object lists the grants, how many
  # resets each has left, whether one can be spent now, and until when.

  # =claude-limit-resets= asks for each login folder there is (=~/.claude=,
  # =~/.claude-work=) with that folder's own login, and keeps the answer in
  # =limit-resets.json= beside its =usage.json=, where the Herdr toolbar reads it
  # (=herdr.org=). The login is the one Claude Code keeps in the keychain: the
  # item =Claude Code-credentials=, and for a folder named by =CLAUDE_CONFIG_DIR=
  # the same name with the first eight hex digits of the folder path's SHA-256
  # after a dash, as Claude Code names it. The item is read with =security=,
  # the tool Claude Code itself writes it with, so macOS does not ask.

  # The access token goes to curl on its standard input, never on a command line
  # another process could list, and nothing prints it. A token past its expiry is
  # skipped, not refreshed: refreshing would replace the login Claude Code holds,
  # and Claude Code renews it on its own next request. The request carries Claude
  # Code's user agent, which is how the server tells the CLI apart: without it the
  # answer is that the account is ineligible on this surface. It is an internal
  # endpoint, so a Claude Code release can change it; a reply without
  # =cedar_ember= leaves the last file as it was.

  limitResets = pkgs.writeShellApplication {
    name = "claude-limit-resets";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      url='https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1'
      agent='claude-cli/${claudeCode.version} (external, cli)'
      user=$(id -un)
      for dir in "$HOME/.claude" "$HOME/.claude-work"; do
        [ -d "$dir" ] || continue
        if [ "$dir" = "$HOME/.claude" ]; then
          item='Claude Code-credentials'
        else
          item="Claude Code-credentials-$(printf '%s' "$dir" | sha256sum | cut -c1-8)"
        fi
        token=$(/usr/bin/security find-generic-password -a "$user" -w -s "$item" 2>/dev/null |
          jq -r '.claudeAiOauth | select((.expiresAt // 0) / 1000 > now + 60) | .accessToken // empty' 2>/dev/null) || token=""
        if [ -z "$token" ]; then
          echo "$dir: no current login; Claude Code renews it on its next request"
          continue
        fi
        body=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
          curl -fsS --max-time 15 --config - -A "$agent" -H 'anthropic-beta: oauth-2025-04-20' "$url") || body=""
        token=""
        if ! resets=$(printf '%s' "$body" | jq -ce '.cedar_ember | select(type == "object") | {
            eligible, ineligible_reason, cooldown_until, at: (now | floor),
            grants: [.grants[]? | {id, label, type, resets_left, resets_total, usable_now, ends_at, unavailable_reason}]
          }' 2>/dev/null); then
          echo "$dir: no limit-reset status in the reply" >&2
          continue
        fi
        printf '%s\n' "$resets" > "$dir/limit-resets.json.$$" && mv -f "$dir/limit-resets.json.$$" "$dir/limit-resets.json"
        printf '%s' "$resets" | jq -r --arg dir "$dir" '"\($dir): \([.grants[].resets_left // 0] | add // 0) reset(s) left"'
      done
    '';
  };

  emacs-state = pkgs.writeShellApplication {
    name = "claude-emacs-state";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      state="$1"

      # Not an Emacs-hosted session: nothing to tell.
      [ -n "''${EMACS_BUFFER_NAME:-}" ] || exit 0
      command -v emacsclient >/dev/null 2>&1 || exit 0

      # transcript_path, from the hook payload on stdin. Emacs cannot work this
      # out for itself: claude-code-ide's session id is its own and the CLI
      # never sees it, so this is the one string that ties a running session to
      # its conversation on disk -- which is what keeps the chat list from
      # showing the session you are in twice, once as live and once as history.
      transcript="$(jq -r '.transcript_path // ""' 2>/dev/null || true)"

      # Never fail the hook and never speak. A stopped daemon, a killed
      # buffer, an Emacs without the package loaded: all of them mean the
      # glyph does not update, none of them mean the turn should break.
      emacsclient --quiet --suppress-output \
        --eval "(my/claude-set-session-state \"$EMACS_BUFFER_NAME\" '$state \"$transcript\")" \
        >/dev/null 2>&1 || true
    '';
  };

  # A merge request one person can review in a sitting

  # An agent left to itself delivers a task as one branch, however large it
  # grows, and the review it then needs is of a code dump rather than a change.
  # Review quality falls off sharply past a few hundred lines, so the size is
  # held where the agent works: =mr-size= measures what the branch's MR would
  # ask of a reviewer, and two hooks put it in front of the agent.

  # Raw line counts are the wrong measure. A 500-line rename is a minute's
  # work; 500 lines of new logic is an afternoon. So both sides of every
  # changed region are parsed with tree-sitter and priced by what a reviewer
  # actually reads: comment and formatting changes are free, a rename costs once
  # per distinct mapping however many sites it touches, the same refactor
  # repeated across files costs in full once and a line per repeat, moved code
  # costs a line, imports are capped per file. A block that is mostly like one
  # already priced (70% alike by default) costs only the lines where it differs:
  # a reviewer reads it against the first, and those lines are where a
  # copy-paste slip hides, so the MR section lists them to check. The sum is the effective size,
  # and the limit applies to it, with a raw-size ceiling kept as a backstop.

  # - Before a =git push= or an MR/PR creation (=glab mr create=, =gh pr create=,
  #   =df mr-generate=), the PreToolUse hook blocks a branch that would exceed the
  #   limit, and the agent has to put the choice to you: reduce the complexity,
  #   split into stacked MRs, or go ahead anyway. A permission prompt can only say
  #   yes or no, so the block is a deny whose reason tells the agent to ask.
  #   Going ahead is approved for one commit: the agent re-runs the command
  #   prefixed with =MR_SIZE_APPROVED=<short HEAD sha>=, and the hook lets it
  #   through only while that is still =HEAD=, so the next commit asks again.
  #   Commits themselves are not gated; they are mid-work, and the warning below
  #   covers them.
  # - The split has to keep CI green link by link, since each MR is pipelined and
  #   merged on its own: foundations first, tests with the code they test, nothing
  #   that only compiles once a later MR lands. When no split does that, the agent
  #   says so and leaves the larger MR to your approval rather than forcing one.
  # - After an edit or a commit, the PostToolUse hook tells the agent the moment
  #   its work in progress has outgrown one MR, so the split happens while it is
  #   still cheap, not after a thousand lines are committed.
  # - MR descriptions carry no review-difficulty section, and opening an MR is
  #   never refused for lacking one. =mr-size mr-body= still prints the section on
  #   demand: band and minutes, the breakdown, branching logic added, areas,
  #   changed exports, risk paths (migrations, auth, CI config...), and test
  #   share. The score's weights are hand-chosen, not fitted to how reviews went,
  #   and it says so.

  # The default is 400 effective lines or 20 files that need reading. Lockfiles
  # and generated output are not counted, and neither are documentation, test
  # data or mocks: they hold nothing a reviewer needs to read, while the tests
  # and the logic they cover count in full.
  # Each branch is measured against the one it
  # is stacked on, so a stack of small branches passes link by link, the way each
  # will be reviewed. A repository tunes the limits with =git config
  # mrSize.maxLines= / =mrSize.maxFiles= / =mrSize.maxRawLines=, its exclusions in
  # =.mr-size-ignore= and its risky paths in =.mr-size-risk=; the program itself
  # (=mr-size.py=, beside this module) documents the rest. Work committed
  # straight to the default branch opens no MR and is never blocked.

  # It is also on PATH: =mr-size= in any repository reports the same figures,
  # =mr-size mr-body= prints the section, and a project's own pre-push hook can
  # call =mr-size check=.

  # The grammars are loaded from their shared libraries directly rather than
  # through nixpkgs' per-grammar Python packages: on darwin those all resolve
  # their entry point against whichever grammar was loaded first, so only one
  # language works per process.

  mr-size =
    let
      grammars = lib.genAttrs [
        "typescript"
        "tsx"
        "javascript"
        "python"
        "nix"
        "html"
        "css"
        "scss"
        "vue"
      ] (g: "${pkgs.tree-sitter-grammars."tree-sitter-${g}"}/parser");
      python = pkgs.python3.withPackages (ps: [ ps.tree-sitter ]);
    in
    pkgs.writeShellApplication {
      name = "mr-size";
      runtimeInputs = [ pkgs.git ];
      text = ''
        export MR_SIZE_GRAMMARS=${lib.escapeShellArg (builtins.toJSON grammars)}
        exec ${python}/bin/python3 -I ${./mr-size.py} "$@"
      '';
    };

  # One Serena per project, shared by every session

  # Started as a plain stdio server, Serena runs once per Claude Code session,
  # and each copy brings up the project's language servers. In a Nuxt + Vuetify
  # repository that is a TypeScript server holding about 1.6 GB of heap, around
  # 1.9 GB per session with the rest of the stack, so a handful of sessions on
  # one repository exhausts the machine.

  # =serena-shared= is what the =claude mcp add= registration runs. It resolves the
  # project root by the rule =--project-from-cwd= uses (the nearest
  # =.serena/project.yml= anywhere above, else the nearest =.git=, else the
  # directory itself), and keeps one Serena per root, listening on loopback over
  # streamable HTTP. Each session gets a stdio bridge to it through =mcp-proxy=,
  # so the client side is unchanged: same tools, one MCP session each, one set of
  # language servers between them.

  # The first session in a project starts the server under a lock and waits for
  # its port before connecting; the rest find it running. Each bridge leaves its
  # pid under the server's state directory, and a watchdog stops the server --
  # its whole process group, language servers included -- once no bridge has been
  # alive for two minutes, so a closed project stops costing memory without
  # restarting between back-to-back sessions.

  # Activating another project from one session switches it for every session on
  # that server; the SessionStart hook only ever activates the project the server
  # was started for.

  # Every host installs the same Serena release, and activation brings =~/.local/bin= to it.

  serenaVersion = "2.1.0";

  # Each Serena hook runs only where Serena can answer: its binary is installed and a
  # =serena= MCP server is registered for the session, user-wide or for the project,
  # in Claude's configuration or the project's =.mcp.json=. Elsewhere it does nothing,
  # so a host without the server never sends agents toward tools they do not have.

  serenaHook = pkgs.writeShellScript "serena-hook" ''
    h="$HOME/.local/bin/serena-hooks"
    [ -x "$h" ] || exit 0
    config="''${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
    project="''${CLAUDE_PROJECT_DIR:-$PWD}"
    registered=false
    if [ -f "$config" ] && ${pkgs.jq}/bin/jq -e --arg p "$project" \
      '(.mcpServers.serena != null) or (.projects[$p].mcpServers.serena != null)' "$config" >/dev/null 2>&1; then
      registered=true
    elif [ -f "$project/.mcp.json" ] && ${pkgs.jq}/bin/jq -e '.mcpServers.serena != null' "$project/.mcp.json" >/dev/null 2>&1; then
      registered=true
    fi
    [ "$registered" = true ] || exit 0
    exec "$h" "$@"
  '';

  # A session in a Herdr terminal names itself there: its id and its folder as the
  # terminal's =claude.session= and =claude.cwd= labels, set at every start,
  # resume included. The Agents sidebar (=herdr.org=) keeps a session that ends
  # under Paused with them, and reopens it with =claude --resume= in the same
  # space and folder. Outside Herdr (=HC_TERMINAL_ID= unset) it does nothing, and
  # it never fails the session.

  herdrSessionLabel = pkgs.writeShellScript "herdr-session-label" ''
    [ -n "''${HC_TERMINAL_ID:-}" ] || exit 0
    hc=$(command -v hc || echo "$HOME/.local/bin/hc")
    [ -x "$hc" ] || exit 0
    input=$(cat)
    session=$(printf '%s' "$input" | ${pkgs.jq}/bin/jq -r '.session_id // empty')
    cwd=$(printf '%s' "$input" | ${pkgs.jq}/bin/jq -r '.cwd // empty')
    [ -n "$session" ] || exit 0
    "$hc" label "$HC_TERMINAL_ID" "claude.session=$session" "claude.cwd=''${cwd:-$PWD}" >/dev/null 2>&1 || true
  '';

  # The comment-policy hook finds comments in JavaScript and TypeScript with the
  # TypeScript scanner, so a =//= in a string, a template literal or a regular
  # expression (=/…\//u=) is never read as one. It is built with its own
  # =node_modules/typescript= from nixpkgs, pinned by the flake's lock, never a
  # project's; =typescript_5=, as =typescript= is now the Go rewrite, which has no
  # JavaScript API. Node resolves the import from the hook's real path in the
  # store, so the link in =~/.claude/hooks= finds it. The build runs
  # =enforce-comment-policy.test.mjs= against it, and fails when a regex, a URL,
  # a template literal or a division is flagged, when a real added line or block
  # comment is not, when JSDoc or an eslint directive is, or when a comment
  # already in the replaced text is counted.

  commentPolicy = pkgs.runCommand "enforce-comment-policy" { } ''
    mkdir -p $out/node_modules
    cp ${./enforce-comment-policy.mjs} $out/enforce-comment-policy.mjs
    ln -s ${pkgs.typescript_5}/lib/node_modules/typescript $out/node_modules/typescript
    ${lib.getExe pkgs.nodejs} ${./enforce-comment-policy.test.mjs} $out/enforce-comment-policy.mjs
  '';

  serena-shared = pkgs.writeShellApplication {
    name = "serena-shared";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.flock
      pkgs.mcp-proxy
      pkgs.python3
    ];
    text = ''
      serena="''${SERENA_BIN:-$HOME/.local/bin/serena}"
      state_root="''${XDG_STATE_HOME:-$HOME/.local/state}/serena-shared"

      port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

      live_clients() {
        local f found=1
        for f in "$1"/clients/*; do
          [ -e "$f" ] || continue
          if kill -0 "''${f##*/}" 2>/dev/null; then found=0; else rm -f "$f"; fi
        done
        return "$found"
      }

      stop_server() {
        if [ -f "$1/pid" ]; then
          kill -TERM -- "-$(cat "$1/pid")" 2>/dev/null || true
        fi
        rm -f "$1/pid" "$1/port"
      }

      # The watchdog: re-entered detached, in a session of its own, by the
      # first bridge of a server.
      if [ "''${1:-}" = "--watchdog" ]; then
        state="$2"
        pid="$3"
        idle=0
        while kill -0 "$pid" 2>/dev/null; do
          sleep 30
          if live_clients "$state"; then idle=0; else idle=$((idle + 1)); fi
          if [ "$idle" -ge 4 ]; then
            exec 9>"$state/lock"
            flock 9
            if ! live_clients "$state" && [ "$(cat "$state/pid" 2>/dev/null)" = "$pid" ]; then
              stop_server "$state"
            fi
            exit 0
          fi
        done
        exit 0
      fi

      find_up() {
        local d
        d="$(pwd -P)"
        while :; do
          if [ -e "$d/$1" ]; then printf '%s\n' "$d"; return 0; fi
          [ "$d" = / ] && return 1
          d="$(dirname "$d")"
        done
      }

      root="$(find_up .serena/project.yml || find_up .git || pwd -P)"
      key="$(printf '%s' "$root" | sha256sum | cut -c1-16)"
      state="$state_root/$key"
      mkdir -p "$state/clients"
      printf '%s\n' "$root" >"$state/root"

      detach() {
        exec python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "$@"
      }

      exec 9>"$state/lock"
      flock 9

      if ! { [ -f "$state/pid" ] && kill -0 "$(cat "$state/pid")" 2>/dev/null &&
        [ -f "$state/port" ] && port_open "$(cat "$state/port")"; }; then
        stop_server "$state"
        port=$((20000 + 16#''${key:0:4} % 10000))
        while port_open "$port"; do port=$((port + 1)); done

        detach "$serena" start-mcp-server \
          --context=claude-code \
          --project "$root" \
          --transport streamable-http \
          --host 127.0.0.1 \
          --port "$port" \
          --open-web-dashboard false \
          </dev/null >"$state/server.log" 2>&1 9>&- &
        server=$!
        printf '%s\n' "$server" >"$state/pid"
        printf '%s\n' "$port" >"$state/port"

        waited=0
        until port_open "$port"; do
          if ! kill -0 "$server" 2>/dev/null || [ "$waited" -ge 240 ]; then
            echo "serena-shared: server for $root did not come up; see $state/server.log" >&2
            stop_server "$state"
            exit 1
          fi
          sleep 0.5
          waited=$((waited + 1))
        done

        detach "$0" --watchdog "$state" "$server" </dev/null >/dev/null 2>&1 9>&- &
      fi

      port="$(cat "$state/port")"
      : >"$state/clients/$$"
      exec 9>&-

      exec mcp-proxy --log-level WARNING --transport streamablehttp \
        "http://127.0.0.1:$port/mcp"
    '';
  };

  # Where the guardrails lab is comes from the private file

  # The pre-delivery gate further down runs a script from a lab that lives
  # outside this repository, and the lab's location names the work it was built
  # for. So the path is read from the gitignored =work-extras.nix=, as
  # =claude.guardrailsDir=, the same way the work browser spaces are. Where the
  # file or the key is missing the gate is simply not installed: a machine with
  # no lab has nothing for it to run.

  privatePath = "${config.home.homeDirectory}/.config/nix-secrets/work-extras.nix";
  private = if builtins.pathExists privatePath then import privatePath { inherit pkgs; } else { };
  guardrailsDir = (private.claude or { }).guardrailsDir or null;

  # Which account a session runs as is decided by its folder

  # Two Claude accounts share this machine: the personal one, signed into
  # =~/.claude=, and the work one, which is the same login in the employer's team
  # organisation. The work folders are listed in the private file
  # (=claude.workDirs=, relative to the home folder), so no client name lands in
  # this public repo; a session started under one of them runs as the work account
  # and every other session as the personal one.

  # The CLI keeps its login in its config folder, and =CLAUDE_CONFIG_DIR= moves
  # it: the keychain item that holds the token is named after the folder, so a
  # second folder is a second login. The wrapper below picks =~/.claude-work=
  # when the folder it starts in is a work folder, before the real binary runs,
  # so every launcher gets it -- a terminal, Herdr, Orca, a hook -- and a session
  # resumed after a restart lands on the same account because it resumes in the
  # same folder. =CLAUDE_ACCOUNT= (=personal= or =work=) overrides the folder, and
  # a =CLAUDE_CONFIG_DIR= already set (Orca's profiles set their own) is left
  # alone.

  workDirs = (private.claude or { }).workDirs or [ ];

  accountSwitch = pkgs.writeText "claude-account-switch.sh" ''
    if [ -z "''${CLAUDE_CONFIG_DIR:-}" ]; then
      case "''${CLAUDE_ACCOUNT:-}" in
        personal) ;;
        work) export CLAUDE_CONFIG_DIR="$HOME/.claude-work" ;;
        *)
          case "$PWD/" in
            ${lib.concatMapStrings (d: ''
              "$HOME/"${lib.escapeShellArg (lib.removeSuffix "/" d)}/*) export CLAUDE_CONFIG_DIR="$HOME/.claude-work" ;;
            '') workDirs}
          esac
          ;;
      esac
    fi
  '';

  # The nixpkgs wrapper trusts only macOS's certificate store unless the shell
  # has exported =NIX_SSL_CERT_FILE=: it defaults =CLAUDE_CODE_CERT_STORE= to
  # =system= and adds the nix CA bundle only when that variable is set. A terminal
  # has it; an app opened from the Dock does not, so a GUI that spawns =claude=
  # itself -- Orca, for one -- gets a client that fails sign-in with
  # =UNABLE_TO_GET_ISSUER_CERT_LOCALLY=. Wrapping the package once more with
  # =bundled,system= as the default makes every launcher behave like the terminal;
  # a value already in the environment still wins.

  claudeCode = pkgs.symlinkJoin {
    name = "claude-code-${pkgs.claude-code.version}";
    inherit (pkgs.claude-code) version meta;
    paths = [ pkgs.claude-code ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/claude \
        --set-default CLAUDE_CODE_CERT_STORE bundled,system \
        --run ". ${accountSwitch}"
    '';
  };

  claudeWork = pkgs.writeShellScriptBin "claude-work" ''
    export CLAUDE_ACCOUNT=work
    exec ${claudeCode}/bin/claude "$@"
  '';

  # The work folder shares everything but the login

  # =~/.claude-work= holds its own login (=.claude.json= and the keychain item)
  # and the organisation's managed policy, which differs between the two accounts.
  # Everything else is the personal folder's, linked in: settings, memory files,
  # skills, commands, agents, hooks, plugins, keybindings, and the session history,
  # so a work session finds the same setup, and =--resume= finds a session whatever
  # account started it. Signing in once with =claude-work auth login= (choosing
  # the team organisation) is all the folder needs.

  # An entry that already exists as a real file or folder is left alone, so
  # nothing written by a session is ever replaced; one missing from =~/.claude= is
  # linked anyway and fills in when it appears.

  sharedEntries = [
    "settings.json"
    "CLAUDE.md"
    "RTK.md"
    "skills"
    "commands"
    "agents"
    "hooks"
    "plugins"
    "keybindings.json"
    "output-styles"
    "claude-hud.json"
    "projects"
    "plans"
    "todos"
    "file-history"
    "history.jsonl"
  ];
in
{
  programs.claude-code = {
    enable = true;
    package = claudeCode;
    # A writable settings.json, so /config, /model and plugin toggles land.
    # Declared keys, permission arrays included, win again on every switch.
    mutableSettings = true;

    # mcpServers is deliberately left undeclared. The module only emits...

    # mcpServers is deliberately left undeclared. The module only emits its
    # .mcp.json when the set is non-empty, and it never touches ~/.claude.json,
    # so servers registered with `claude mcp add` survive a rebuild. context,
    # skills and plugins are left out for the same reason: they would pull
    # pipeline content into this public repo.

    settings = {
      enabledMcpjsonServers = [
        "pipeline-rag"
        "storybook"
        "playwright"
        "vercel"
      ];
      permissions = {
        allow = [

          # ── Core tool primitives ──────────────────────────────────────────

          "Read"
          "Glob"
          "Grep"
          "BashOutput"
          "Edit"
          "Write"
          "NotebookEdit"
          "TodoWrite"
          "WebFetch"
          "WebSearch"
          "Skill(*)"

          # ── Generic shell ops (read-only inspection + safe write) ────────

          "Bash(ls)"
          "Bash(ls *)"

          # NOTE: to bypass the rtk `ls`→`rtk ls` rewrite for raw output, use

          # `rtk proxy ls …` (allow-listed via `Bash(rtk proxy *)`), NOT `/bin/ls`.

          "Bash(pwd)"
          "Bash(cd *)"
          "Bash(echo *)"
          "Bash(cat *)"
          "Bash(head *)"
          "Bash(tail *)"
          "Bash(find *)"
          "Bash(grep *)"
          "Bash(rg *)"
          "Bash(wc *)"
          "Bash(which *)"
          "Bash(file *)"
          "Bash(stat *)"
          "Bash(du *)"
          "Bash(df *)"
          "Bash(tree *)"
          "Bash(env)"
          "Bash(printenv *)"
          "Bash(jq)"
          "Bash(jq *)"
          "Bash(yq)"
          "Bash(yq *)"
          "Bash(awk *)"
          "Bash(sort *)"
          "Bash(uniq *)"
          "Bash(diff *)"
          "Bash(cmp *)"
          "Bash(ps *)"
          "Bash(pgrep *)" # read-only process lookup (sibling of the allowed ps)
          "Bash(lsof *)"
          "Bash(mkdir -p *)"
          "Bash(touch *)"
          "Bash(mktemp)"
          "Bash(mktemp *)"
          "Bash(mktemp -d)"
          "Bash(cp *)"
          "Bash(mv *)"
          "Bash(ln -s *)"
          "Bash(ln -sfn *)"
          "Bash(chmod *)" # mode bits / +x — 777 variants denied below
          "Bash(bash -n *)"
          "Bash(printf *)"
          "Bash(seq *)"
          "Bash(date)"
          "Bash(date *)"
          "Bash(basename *)"
          "Bash(dirname *)"
          "Bash(realpath *)"
          "Bash(readlink *)"
          "Bash(xargs *)"

          # ── Archive listing, version probes ─────────────────────────────

          # No `timeout <dur> <cmd>` rules appear here or anywhere else in this list,
          # and that is deliberate — do not add any. A `*` standing in for the duration
          # spans whole words, so `Bash(timeout * pnpm test*)` also approves `timeout 5
          # sudo pnpm test`. See the literate source for the full reasoning.

          "Bash(tar tzf *)"
          "Bash(tar tvf *)"
          "Bash(node --version)"
          "Bash(npm --version)"
          "Bash(pnpm --version)"
          "Bash(npx --version)"

          # ── Git read-only ────────────────────────────────────────────────

          "Bash(git status)"
          "Bash(git status *)"
          "Bash(git diff)"
          "Bash(git diff *)"
          "Bash(git diff --stat)"
          "Bash(git diff --stat *)"
          "Bash(git diff --no-color *)"
          "Bash(git log)"
          "Bash(git log *)"
          "Bash(git show *)"
          "Bash(git branch)"
          "Bash(git branch *)"
          "Bash(git remote)"
          "Bash(git remote *)"
          "Bash(git config --get *)"
          "Bash(git config --list)"
          "Bash(git rev-parse *)"
          "Bash(git rev-list *)"
          "Bash(git ls-files *)"
          "Bash(git ls-tree *)"
          "Bash(git ls-remote *)"
          "Bash(git blame *)"
          "Bash(git merge-base *)"
          "Bash(git symbolic-ref *)"
          "Bash(git for-each-ref *)"
          "Bash(git reflog)"
          "Bash(git reflog *)"
          "Bash(git stash list)"
          "Bash(git stash show *)"
          "Bash(git tag)"
          "Bash(git tag *)"
          "Bash(git fetch)"
          "Bash(git fetch *)"
          "Bash(git pull)"
          "Bash(git pull *)"
          "Bash(git check-ignore *)"
          "Bash(git worktree list)"
          "Bash(git worktree list *)"

          # ── Git `-C <path>` (run in another repo — broad allow paired

          # with destructive-form denies below) ────────────────────────────

          "Bash(git -C *)"

          # ── Git write (local — no destructive history rewrites; see deny)

          "Bash(git add *)"
          "Bash(git commit *)"
          "Bash(git checkout -b *)"
          "Bash(git switch -c *)"
          "Bash(git switch *)" # switch to an existing branch (file-safe; no --discard by default). NOT `git checkout <branch>` — that form also discards files.
          "Bash(git stash)"
          "Bash(git stash push *)"
          "Bash(git stash save *)"
          "Bash(git stash pop)"
          "Bash(git stash pop *)"
          "Bash(git stash apply *)"
          "Bash(git stash drop *)"
          "Bash(git merge --no-commit --no-ff *)"
          "Bash(git merge --abort)"
          "Bash(git merge --continue)"
          "Bash(git rebase --abort)"
          "Bash(git rebase --continue)"
          "Bash(git rebase --skip)"
          "Bash(git cherry-pick --abort)"
          "Bash(git cherry-pick --continue)"
          "Bash(git revert --abort)"
          "Bash(git revert --continue)"

          # ── gh CLI (read + safe writes) ──────────────────────────────────

          "Bash(gh auth status)"
          "Bash(gh pr view *)"
          "Bash(gh pr list)"
          "Bash(gh pr list *)"
          "Bash(gh pr checks *)"
          "Bash(gh pr diff *)"

          # gh pr create: per-project (project settings.local.json), like git...

          # gh pr create: per-project (project settings.local.json), like git push.

          "Bash(gh pr comment *)"
          "Bash(gh pr review *)"
          "Bash(gh issue view *)"
          "Bash(gh issue list)"
          "Bash(gh issue list *)"
          "Bash(gh issue create *)"
          "Bash(gh issue comment *)"
          "Bash(gh repo view)"
          "Bash(gh repo view *)"
          "Bash(gh run list)"
          "Bash(gh run list *)"
          "Bash(gh run view *)"
          "Bash(gh run watch *)"
          "Bash(gh run rerun *)"
          "Bash(gh api *)"
          "Bash(gh workflow list)"
          "Bash(gh workflow list *)"
          "Bash(gh workflow view *)"
          "Bash(gh release list)"
          "Bash(gh release list *)"
          "Bash(gh release view *)"
          "Bash(gh secret list)"
          "Bash(gh secret list *)"
          "Bash(gh variable list)"
          "Bash(gh variable list *)"
          "Bash(gh variable get *)"
          "Bash(gh variable set *)"

          # rtk proxy: wildcard allowed per user decision (consolidate rtk...

          # rtk proxy: wildcard allowed per user decision (consolidate rtk allows here).
          # ⚠ TRADEOFF: `rtk proxy <cmd>` bypasses the rtk output filter AND the deny
          # list (e.g. `rtk proxy git push --force` would NOT be blocked). The scoped
          # forms below are now redundant but kept for documentation.

          "Bash(rtk proxy *)"
          "Bash(rtk proxy gh run view *)"
          "Bash(rtk proxy gh run list *)"
          "Bash(rtk proxy gh api *)"
          "Bash(rtk proxy gh pr view *)"
          "Bash(rtk proxy gh pr checks *)"
          "Bash(rtk proxy pnpm lint)"
          "Bash(rtk proxy pnpm lint *)"

          # filesystem / search / inspect (pure read-only)

          "Bash(rtk ls)"
          "Bash(rtk ls *)"
          "Bash(rtk tree)"
          "Bash(rtk tree *)"
          "Bash(rtk cat *)"
          "Bash(rtk find *)"
          "Bash(rtk grep *)"
          "Bash(rtk rg *)"
          "Bash(rtk diff *)"
          "Bash(rtk env)"
          "Bash(rtk json *)"

          # git under rtk — read-only subcommands + add/commit (writes). push...

          # git under rtk — read-only subcommands + add/commit (writes). push is NOT
          # here: it's per-project local, and force/delete are denied below (incl. rtk).

          "Bash(rtk git status)"
          "Bash(rtk git status *)"
          "Bash(rtk git log)"
          "Bash(rtk git log *)"
          "Bash(rtk git diff)"
          "Bash(rtk git diff *)"
          "Bash(rtk git show *)"
          "Bash(rtk git branch)"
          "Bash(rtk git branch *)"
          "Bash(rtk git add *)"
          "Bash(rtk git commit *)"

          # gh — read-only subcommands only

          "Bash(rtk gh pr list)"
          "Bash(rtk gh pr list *)"
          "Bash(rtk gh pr view *)"
          "Bash(rtk gh pr checks *)"
          "Bash(rtk gh issue list)"
          "Bash(rtk gh issue list *)"
          "Bash(rtk gh run list)"
          "Bash(rtk gh run list *)"
          "Bash(rtk gh run view *)"

          # docker — read-only subcommands only

          "Bash(rtk docker ps)"
          "Bash(rtk docker ps *)"
          "Bash(rtk docker images)"
          "Bash(rtk docker images *)"
          "Bash(rtk docker logs *)"
          "Bash(rtk docker compose ps *)"
          "Bash(rtk docker compose logs *)"
          "Bash(node --check *)"
          "Bash(shasum *)"

          # Makefile dev loop (non-destructive targets only). Deliberately NOT

          # `make dev-reset` (drops the DB volume) and NOT `make *` — destructive
          # targets must still prompt.

          "Bash(make)"
          "Bash(make help)"
          "Bash(make dev-up)"
          "Bash(make dev-down)"
          "Bash(make migrate)"
          "Bash(make seed)"
          "Bash(gh label list)"
          "Bash(gh label list *)"
          "Bash(gh search *)"

          # ── pnpm / npm ───────────────────────────────────────────────────

          "Bash(pnpm test)"
          "Bash(pnpm test *)"
          "Bash(pnpm test:*)"
          "Bash(pnpm lint)"
          "Bash(pnpm lint *)"
          "Bash(pnpm lint:*)"
          "Bash(pnpm typecheck)"
          "Bash(pnpm typecheck *)"
          "Bash(pnpm format)"
          "Bash(pnpm format *)"
          "Bash(pnpm build)"
          "Bash(pnpm build *)"
          "Bash(pnpm build:*)"
          "Bash(pnpm build-storybook)"
          "Bash(pnpm build-storybook *)"
          "Bash(pnpm verify)"
          "Bash(pnpm verify *)"
          "Bash(pnpm verify:*)"
          "Bash(pnpm quality)"
          "Bash(pnpm quality *)"
          "Bash(pnpm quality:*)"
          "Bash(pnpm doc-lint)"
          "Bash(pnpm doc-lint *)"
          "Bash(pnpm doc-lint:*)"
          "Bash(pnpm exec *)"
          "Bash(pnpm drizzle-kit *)"
          "Bash(pnpm db:*)"
          "Bash(bash scripts/*)"
          "Bash(bash scripts/*.sh)"
          "Bash(node scripts/*)"
          "Bash(python3 scripts/*)"
          "Bash(python scripts/*)"

          # node --test scoped to the pipeline's own kg/rag/graphify fixtures...

          # node --test scoped to the pipeline's own kg/rag/graphify fixtures only (run from the pipeline repo root), not blanket

          "Bash(node --test kg/*)"
          "Bash(node --test rag/*)"
          "Bash(node --test graphify/*)"
          "Bash(pnpm dev)"
          "Bash(pnpm dev *)"
          "Bash(pnpm dev:*)"
          "Bash(pnpm start)"
          "Bash(pnpm start *)"
          "Bash(pnpm storybook)"
          "Bash(pnpm storybook *)"
          "Bash(pnpm test-storybook)"
          "Bash(pnpm test-storybook *)"
          "Bash(pnpm lighthouse)"
          "Bash(pnpm lighthouse *)"
          "Bash(pnpm docs:build)"
          "Bash(pnpm docs:dev)"
          "Bash(pnpm docs:dev *)"
          "Bash(pnpm prisma:generate)"
          "Bash(pnpm prisma:studio)"
          "Bash(pnpm prisma:migrate:dev)"
          "Bash(pnpm prisma:migrate:deploy)"
          "Bash(pnpm audit)"
          "Bash(pnpm audit *)"
          "Bash(pnpm list)"
          "Bash(pnpm list *)"
          "Bash(pnpm ls)"
          "Bash(pnpm ls *)"
          "Bash(pnpm view *)"
          "Bash(pnpm why *)"
          "Bash(pnpm outdated)"
          "Bash(pnpm outdated *)"
          "Bash(pnpm search *)"
          "Bash(npm view *)"
          "Bash(npm info *)"
          "Bash(npm search *)"

          # ── Formatter (direct prettier invocation) ───────────────────────

          # `pnpm format` / `pnpm exec *` are covered above. These cover direct
          # prettier runs — including the ./node_modules/.bin form used when the
          # rtk hook mangles bare `prettier` / `npx prettier` (returns no output).

          "Bash(prettier *)"
          "Bash(npx prettier *)"
          "Bash(./node_modules/.bin/prettier *)"

          # ── Pipeline scripts (global home-manager path) ──────────────────

          # The broad pattern covers any pipeline script invocation; specific
          # patterns kept for documentation of common entry points.

          "Bash(bash $HOME/.claude/pipeline/scripts/*)"
          "Bash($HOME/.claude/pipeline/scripts/*)"

          # Env-prefixed form: only scaffold-ticket/openapi/component.sh read

          # PIPELINE_HOME; an agent may prepend the correct value when the
          # inherited env var is stale. Safe — it only sets PIPELINE_HOME and then
          # runs an already-allow-listed pipeline script. (The leading assignment
          # otherwise breaks the prefix-match above and forces an approval prompt.)

          "Bash(PIPELINE_HOME=* bash $HOME/.claude/pipeline/scripts/*)"
          "Bash(PIPELINE_HOME=* $HOME/.claude/pipeline/scripts/*)"
          "Bash(bash $HOME/.claude/pipeline/scripts/validate-scripts.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/check-env-compose-drift.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/check-ports.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/pipeline-status.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/quality-gate.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/dev-up.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/dev-up.sh *)"
          "Bash(bash $HOME/.claude/pipeline/scripts/dev-db-setup.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/pipeline-gc.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/pipeline-gc.sh *)"
          "Bash(bash $HOME/.claude/pipeline/scripts/graphify-here.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/graphify-here.sh *)"
          "Bash(bash $HOME/.claude/pipeline/scripts/update-skills.sh)"
          "Bash(bash $HOME/.claude/pipeline/scripts/update-skills.sh *)"

          # ── Pipeline KG / RAG / graphify direct node invocation ──────────

          # The kg/ingest.js + scripts/check-*.mjs are invoked directly with
          # `node` for CLI testing / debugging; the MCP server invokes them
          # internally and doesn't need an allow entry.

          "Bash(node $HOME/.claude/pipeline/kg/*)"
          "Bash(node $HOME/.claude/pipeline/kg/ingest.js *)"
          "Bash(node $HOME/.claude/pipeline/scripts/*)"
          "Bash(graphify *)"

          # ── External tools (assets, security, validation, local probes) ──

          "Bash(sqlite3 *)"
          "Bash(ffmpeg *)"
          "Bash(svgo *)"
          "Bash(oxipng *)"
          "Bash(sharp *)"
          "Bash(mozjpeg *)"
          "Bash(gitleaks *)"
          "Bash(spectral *)"
          "Bash(npx spectral *)"
          "Bash(curl http://localhost:*)"
          "Bash(curl -s http://localhost:*)"
          "Bash(curl -sS http://localhost:*)"
          "Bash(curl -sI http://localhost:*)"
          "Bash(curl -o /dev/null *)"

          # ── Performance audit tooling (Phase 10 — measurement + localhost...

          # ── Performance audit tooling (Phase 10 — measurement + localhost load) ──
          # Scoped to the perf surfaces, NOT blanket `node *` / `npx *`. The perf
          # harnesses (autocannon, lighthouse Node API) live under tests/performance/;
          # bundle size is measured via `gzip -c … | wc -c` (both segments now allow-
          # listed, so the compound auto-approves); load tests hit localhost/127.0.0.1;
          # the dev server is started (`pnpm start`, allowed) and killed around the run.
          # (`pnpm exec lhci|autocannon|size-limit` is already covered by `pnpm exec *`.)

          "Bash(node tests/*)"
          "Bash(gzip *)" # reversible compression — gzip-size measurement, not destructive
          "Bash(gunzip *)"
          "Bash(zcat *)"
          "Bash(curl http://127.0.0.1:*)"
          "Bash(curl -s http://127.0.0.1:*)"
          "Bash(curl -sS http://127.0.0.1:*)"
          "Bash(curl -sI http://127.0.0.1:*)"
          "Bash(npx lhci *)"
          "Bash(npx autocannon *)"
          "Bash(npx size-limit *)"
          "Bash(npx lighthouse *)"
          "Bash(kill *)" # stop the backgrounded dev server after the load test
          "Bash(pkill *)"

          # ── Docker (read-only) ───────────────────────────────────────────

          "Bash(docker ps)"
          "Bash(docker ps *)"
          "Bash(docker logs *)"
          "Bash(docker compose ps)"
          "Bash(docker compose ps *)"
          "Bash(docker compose logs)"
          "Bash(docker compose logs *)"
          "Bash(docker compose config)"
          "Bash(docker compose config *)"

          # compose lifecycle (write). NOTE: `down -v` destroys volumes —...

          # compose lifecycle (write). NOTE: `down -v` destroys volumes — accepted;
          # the dev loop normally goes through the allowed `make dev-up/dev-down`.

          "Bash(docker compose up)"
          "Bash(docker compose up *)"
          "Bash(docker compose down)"
          "Bash(docker compose down *)"
          "Bash(docker images)"
          "Bash(docker images *)"
          "Bash(docker version)"
          "Bash(docker info)"

          # ── Nix / system management ──────────────────────────────────────

          "Bash(darwin-rebuild switch *)"
          "Bash(sudo darwin-rebuild switch *)"
          "Bash(nix flake check *)"
          "Bash(nix flake show *)"
          "Bash(nix flake metadata *)"
          "Bash(nix-store --query *)"
          "Bash(nix-instantiate --parse *)" # syntax-check a .nix file (parse only — no eval/build)

          # ── macOS launchd (read-only introspection) ──────────────────────

          # getenv/list only. setenv/unsetenv/bootout/kickstart mutate → still prompt.

          "Bash(launchctl getenv *)"
          "Bash(launchctl list)"
          "Bash(launchctl list *)"

          # ── Claude Code self-introspection (read-only) ───────────────────

          # `claude mcp list/get` only. `claude mcp add/remove` mutate config → prompt.
          # NEVER `claude *` (could spawn nested sessions).

          "Bash(claude mcp list)"
          "Bash(claude mcp list *)"
          "Bash(claude mcp get *)"

          # ── MCP: Pencil ──────────────────────────────────────────────────

          "mcp__pencil__open_document"
          "mcp__pencil__get_editor_state"
          "mcp__pencil__get_screenshot"
          "mcp__pencil__get_variables"
          "mcp__pencil__batch_get"
          "mcp__pencil__snapshot_layout"
          "mcp__pencil__get_guidelines"
          "mcp__pencil__find_empty_space_on_canvas"
          "mcp__pencil__search_all_unique_properties"
          "mcp__pencil__export_nodes"
          "mcp__pencil__batch_design"
          "mcp__pencil__set_variables"
          "mcp__pencil__replace_all_matching_properties"

          # ── MCP: Pipeline RAG ────────────────────────────────────────────

          "mcp__pipeline-rag__query"
          "mcp__pipeline-rag__list_documents"
          "mcp__pipeline-rag__reindex"

          # ── MCP: Pipeline KG ─────────────────────────────────────────────

          "mcp__pipeline-kg__stats"
          "mcp__pipeline-kg__list"
          "mcp__pipeline-kg__context"
          "mcp__pipeline-kg__related"
          "mcp__pipeline-kg__impact"
          "mcp__pipeline-kg__coverage"
          "mcp__pipeline-kg__orphans"
          "mcp__pipeline-kg__usages"
          "mcp__pipeline-kg__path"
          "mcp__pipeline-kg__drift"
          "mcp__pipeline-kg__reindex"

          # ── MCP: OpenAPI ─────────────────────────────────────────────────

          "mcp__openapi__list_endpoints"
          "mcp__openapi__get_endpoint"
          "mcp__openapi__list_schemas"
          "mcp__openapi__get_schema"
          "mcp__openapi__info"
          "mcp__openapi__create"
          "mcp__openapi__validate"

          # ── MCP: Stack ───────────────────────────────────────────────────

          "mcp__stack__get"
          "mcp__stack__frontmatter"
          "mcp__stack__yaml_block"
          "mcp__stack__table"
          "mcp__stack__list"
          "mcp__stack__create"
          "mcp__stack__set"
          "mcp__stack__set_yaml_block"
          "mcp__stack__add_section"
          "mcp__stack__batch"
          "mcp__stack__validate"

          # ── MCP: Progress ────────────────────────────────────────────────

          "mcp__progress__read"
          "mcp__progress__set_phase_status"
          "mcp__progress__add_artifact"
          "mcp__progress__add_decision"
          "mcp__progress__add_waiver"
          "mcp__progress__add_pending"
          "mcp__progress__set_next_step"
          "mcp__progress__set_design_track"
          "mcp__progress__batch"
          "mcp__progress__validate"

          # ── MCP: Storybook ───────────────────────────────────────────────

          "mcp__storybook__preview-stories"
          "mcp__storybook__get-storybook-story-instructions"
          "mcp__storybook__list-all-documentation"
          "mcp__storybook__get-documentation"
          "mcp__storybook__get-documentation-for-story"
          "mcp__storybook__run-story-tests"

          # ── MCP: Playwright (wildcard — unsafe variant explicitly denied) ─

          "mcp__playwright__*"

          # ── MCP: Claude Preview ──────────────────────────────────────────

          "mcp__Claude_Preview__preview_screenshot"
          "mcp__Claude_Preview__preview_resize"
          "mcp__Claude_Preview__preview_console_logs"
          "mcp__Claude_Preview__preview_snapshot"
          "mcp__Claude_Preview__preview_inspect"
          "mcp__Claude_Preview__preview_logs"
          "mcp__Claude_Preview__preview_network"
          "mcp__Claude_Preview__preview_list"
          "mcp__Claude_Preview__preview_start"

          # ── MCP: Serena (code-symbol navigation + memory + editing) ──────

          # Read-only navigation:

          "mcp__serena__find_declaration"
          "mcp__serena__find_file"
          "mcp__serena__find_implementations"
          "mcp__serena__find_referencing_symbols"
          "mcp__serena__find_symbol"
          "mcp__serena__get_current_config"
          "mcp__serena__get_diagnostics_for_file"
          "mcp__serena__get_symbols_overview"
          "mcp__serena__initial_instructions"
          "mcp__serena__list_dir"
          "mcp__serena__list_memories"
          "mcp__serena__read_file"
          "mcp__serena__read_memory"
          "mcp__serena__search_for_pattern"

          # Editing (LSP-precise structural ops; same safety class as...

          # Editing (LSP-precise structural ops; same safety class as Edit/Write):

          "mcp__serena__insert_after_symbol"
          "mcp__serena__insert_before_symbol"
          "mcp__serena__replace_symbol_body"
          "mcp__serena__rename_symbol"
          "mcp__serena__safe_delete_symbol"
          "mcp__serena__replace_content"

          # Memory write/edit:

          "mcp__serena__write_memory"
          "mcp__serena__edit_memory"
          "mcp__serena__delete_memory"
          "mcp__serena__rename_memory"

          # Onboarding (writes initial memory):

          "mcp__serena__onboarding"

          # ── MCP: Vercel ──────────────────────────────────────────────────

          # Read-only listings + getters

          "mcp__vercel__list_projects"
          "mcp__vercel__list_deployments"
          "mcp__vercel__list_environments"
          "mcp__vercel__list_env_vars"
          "mcp__vercel__list_domains"
          "mcp__vercel__list_teams"
          "mcp__vercel__get_project"
          "mcp__vercel__get_deployment"
          "mcp__vercel__get_deployment_logs"
          "mcp__vercel__get_deployment_events"
          "mcp__vercel__get_env_var"
          "mcp__vercel__get_domain"
          "mcp__vercel__get_speed_insights"
          "mcp__vercel__get_web_analytics"

          # Auth (OAuth flow opens browser; not a destructive op)

          "mcp__vercel__authenticate"
          "mcp__vercel__complete_authentication"
        ];

        deny = [

          # ── Sensitive file paths (Edit) ──────────────────────────────────

          "Edit(~/.ssh/**)"
          "Edit(~/.aws/**)"
          "Edit(~/.gcp/**)"
          "Edit(~/.config/gcloud/**)"
          "Edit(~/.npmrc)"
          "Edit(~/.yarnrc)"
          "Edit(~/.bashrc)"
          "Edit(~/.zshrc)"
          "Edit(~/.profile)"
          "Edit(~/.bash_profile)"
          "Edit(~/.zprofile)"
          "Edit(~/.gitconfig)"
          "Edit(/etc/**)"

          # ── Shell-pipe-execute (untrusted code from network) ─────────────

          "Bash(curl * | sh*)"
          "Bash(curl * | bash*)"
          "Bash(wget * | sh*)"
          "Bash(wget * | bash*)"
          "Bash(eval *)"

          # ── Privilege escalation (except darwin-rebuild allowed above) ───

          "Bash(sudo cat *)"
          "Bash(sudo cp *)"
          "Bash(sudo mv *)"
          "Bash(sudo rm *)"
          "Bash(sudo chmod *)"
          "Bash(sudo chown *)"

          # ── Catastrophic file deletion ───────────────────────────────────

          # Block only the patterns that cannot be legitimate. Patterns that
          # *could* hit a real project path (`rm -rf /Users/*`, `rm -rf ~/*`,
          # `rm -rf $HOME/*`) are intentionally NOT denied — the prompt
          # interception is preferable to a false-positive block on legitimate
          # project-internal rm-rf calls (e.g. `rm -rf <project>/build/`).

          "Bash(rm -rf /)"
          "Bash(rm -rf /*)"
          "Bash(rm -rf ~)"
          "Bash(rm -rf $HOME)"
          "Bash(rm -rf -- /*)"
          "Bash(rm -rf /System/*)"
          "Bash(rm -rf /Library/*)"
          "Bash(rm -rf /Applications/*)"

          # ── Permission destruction ───────────────────────────────────────

          "Bash(chmod 777 *)"
          "Bash(chmod -R 777 *)"
          "Bash(chown -R *)"

          # ── Disk / filesystem destruction ────────────────────────────────

          "Bash(dd if=* of=/dev/*)"
          "Bash(mkfs.*)"
          "Bash(mkfs *)"
          "Bash(fdisk *)"
          "Bash(diskutil eraseDisk *)"
          "Bash(diskutil eraseVolume *)"

          # ── Destructive git (history rewrites, hard reset) ──────────────

          # NOTE: push is intentionally NOT denied. Destructive push (--force / -f /
          # --delete) prompts for approval instead (per user: ask, don't block). Safe
          # push forms (normal + --force-with-lease) are allowed per-project in
          # settings.local.json; --force / --delete fall through to a prompt.

          "Bash(git reset --hard *)"
          "Bash(git reset --hard)"
          "Bash(git filter-branch *)"
          "Bash(git filter-repo *)"
          "Bash(git checkout --orphan *)"
          "Bash(git clean -fdx *)"
          "Bash(git clean -fdX *)"

          # `-C <path>` variants of the destructive set above — must mirror

          # because the broad `Bash(git -C *)` allow otherwise lets these
          # through against a different repo's path.

          "Bash(git -C * reset --hard *)"
          "Bash(git -C * reset --hard)"
          "Bash(git -C * filter-branch *)"
          "Bash(git -C * filter-repo *)"
          "Bash(git -C * checkout --orphan *)"
          "Bash(git -C * clean -fdx *)"
          "Bash(git -C * clean -fdX *)"

          # ── cp / mv from sensitive sources (paired with broad cp/mv allow) ──

          "Bash(cp ~/.ssh/* *)"
          "Bash(cp ~/.aws/* *)"
          "Bash(cp ~/.gcp/* *)"
          "Bash(cp ~/.config/gcloud/* *)"
          "Bash(cp /etc/* *)"
          "Bash(mv ~/.ssh/* *)"
          "Bash(mv ~/.aws/* *)"
          "Bash(mv ~/.gcp/* *)"
          "Bash(mv ~/.config/gcloud/* *)"
          "Bash(mv /etc/* *)"
          "Bash(mv ~/.gitconfig *)"

          # ── Accidental package publishing ────────────────────────────────

          "Bash(npm publish *)"
          "Bash(pnpm publish *)"
          "Bash(yarn publish *)"
          "Bash(npm publish)"
          "Bash(pnpm publish)"
          "Bash(yarn publish)"

          # ── MCP escape hatches that can execute arbitrary code ───────────

          "mcp__playwright__browser_run_code_unsafe"
          "mcp__serena__execute_shell_command"
          "mcp__Claude_in_Chrome__javascript_tool"
        ];
      };
      hooks = {
        Notification = [
          {
            matcher = "*";
            hooks = [
              {
                type = "command";
                command = "${lib.getExe emacs-state} needs-input";
                async = true;
                description = "Emacs: mark this session as waiting on the user in the manager sidebar";
              }
            ];
          }
        ];
        Stop = [
          {
            hooks = [
              {
                type = "command";
                command = "${lib.getExe emacs-state} done";
                async = true;
                description = "Emacs: mark this session as finished in the manager sidebar";
              }
            ];
          }
        ];
        UserPromptSubmit = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "${lib.getExe emacs-state} working";
                async = true;
                description = "Emacs: mark this session as working in the manager sidebar";
              }
            ];
          }
        ];

        # Hooks name their programs by path, never by PATH

        # A hook runs under =/bin/sh= with the environment Claude Code was started
        # with, which here descends from the Emacs daemon under launchd rather than
        # from a login shell. =/opt/homebrew/bin= is on no PATH this config sets, and
        # node comes from mise, which shims itself into interactive shells only. A
        # hook calling either by name gets =command not found= and reports it as a
        # non-blocking status code on every single tool call.

        # So rtk is named at its Homebrew prefix -- fixed at =/opt/homebrew= on Apple
        # Silicon, and the formula is declared in homebrew.brews -- and node comes from
        # the store, where it needs no PATH at all.

        # Naming the hook's own copy is only half of it. What the hook returns is an
        # =updatedInput= of =rtk <the original command>=, and that runs in the same
        # kind of shell the hook did, so rtk has to answer to its bare name as well.
        # =rtk-shim= puts it in the profile, which is on every PATH here, rather than
        # =/opt/homebrew/bin= as a whole: that directory holds 210 entries, ffmpeg and
        # openssl and gettext among them, and none of those should be shadowing the
        # store's copies.

        # That rule is what lets a second gate live here as one line. =mr-size= asks
        # whether a change can be reviewed in a sitting; it says nothing about
        # whether it should be. The guardrails that answer that -- mutation testing
        # on the new tests, the linter's preview band, dead code and complexity,
        # semgrep against GitLab's own SAST rules, the dependency audit -- are not
        # enforced on the projects themselves yet, so until they are they run where
        # the work is done and shape it there, rather than turning up months later
        # as debt. They live outside this repository, in a local lab whose path
        # comes from =work-extras.nix=, because nothing they need may ever land in a
        # project: no Stryker, no fast-check, no fallow, no config and no report.
        # The hook is the only part of them named here, and it is a path, not a
        # copy.

        # What the command about to run means decides how much is owed. A =git
        # commit= is mid-work and happens constantly, so it gets only the checks
        # that cost seconds: format, the linter at the enforced level, and dead code
        # and complexity over the changed lines. That tier is under two seconds on a
        # Nuxt app, which is what keeps it from becoming the thing you switch off,
        # and a failure there is denied rather than asked about -- these are
        # mechanical, and the agent fixes them and retries. A =git push= or an MR
        # creation is the work leaving your hands, so everything is owed: typecheck,
        # mutation on the new tests, semgrep on the changed lines, the dependency
        # audit. That tier runs for minutes and cannot sit inside a hook, so the
        # hook does not run it. It runs the fast tier anyway -- a lint error should
        # still stop a push -- and then asks whether a full run already covers what
        # is about to leave.

        # It answers that from a receipt the gate leaves behind, keyed by the sha256
        # of the whole merge-base-to-worktree diff. Comparing against the merge base
        # rather than =HEAD= is what makes the receipt survive the commit: staging
        # and committing the same content leaves that diff untouched, so a run done
        # before committing still covers the push that follows, while one character
        # changed afterwards invalidates it. A receipt counts only if it is the full
        # tier, matches, was not blocked, and holds no check that could not run -- a
        # scan that loaded no rules is not a scan, and a receipt claiming otherwise
        # would be exactly the false pass these checks exist to catch. For the same
        # reason a hook that crashes, or overruns its ninety seconds, asks rather
        # than falling silent.

        # Findings that do not block are said once and then only again when they
        # change, since the fast tier measures the whole branch and would otherwise
        # repeat itself on every commit of a long one; a failure is never quieted.
        # Setting =GATE_SKIP= in front of the command passes once, =git config
        # gate.enabled false= stops it for a repository and =git config
        # branch.<name>.gateOverride true= for a branch. Repositories with neither
        # a =package.json= nor a =composer.json= are left alone, and so is the lab
        # itself.

        PreToolUse = [
          {
            matcher = "Bash";
            hooks = [
              {
                type = "command";
                command = "/opt/homebrew/bin/rtk hook claude";
                description = "RTK token-killer proxy — rewrites Bash calls for token savings";
              }
              {
                type = "command";
                command = "bash $HOME/.claude/pipeline/scripts/hook-allow-safe-compound.sh 2>/dev/null || true";
                description = "Pipeline (optional): auto-approve compound commands (A|B, A&&B, A;B) whose every segment is allow-listed or a vetted read-only command, and none matches a deny rule; default-deny, no-op when pipeline not installed";
              }
              {
                type = "command";
                command = "${lib.getExe mr-size} claude-pre";
                timeout = 20;
                description = "MR size gate: block push/MR creation when the branch's MR would exceed the reviewable size, until the user decides";
              }
            ]
            ++ lib.optional (guardrailsDir != null) {
              type = "command";
              command = "${lib.getExe pkgs.nodejs} ${guardrailsDir}/bin/gate-hook.mjs";
              timeout = 120;
              description = "Pre-delivery gate: the fast guardrails on the changed lines before a commit, and a full gate run before a push or an MR";
            };
          }
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "${serenaHook} remind --client=claude-code";
                description = "Serena: general drift-prevention reminder before every tool use";
              }
            ];
          }
          {
            matcher = "mcp__serena__*";
            hooks = [
              {
                type = "command";
                command = "${serenaHook} auto-approve --client=claude-code";
                description = "Serena: auto-approve safe Serena MCP tool calls";
              }
            ];
          }
        ];
        SessionStart = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "${serenaHook} activate --client=claude-code";
                description = "Serena: prompt project activation at session start";
              }
              {
                type = "command";
                command = "${herdrSessionLabel}";
                description = "Herdr: label this terminal with the session, so it can be paused and resumed";
              }
            ];
          }
        ];
        SessionEnd = [
          {
            matcher = "";
            hooks = [
              {
                type = "command";
                command = "${serenaHook} cleanup --client=claude-code";
                description = "Serena: cleanup on session end";
              }
            ];
          }
        ];
        PostToolUse = [
          {
            matcher = "Edit|MultiEdit|Write";
            hooks = [
              {
                type = "command";
                command = "${lib.getExe pkgs.nodejs} $HOME/.claude/hooks/enforce-comment-policy.mjs";
                timeout = 15;
                description = "Enforce the code-comment policy: flag added non-conforming comments (JSDoc / directives / tooling markers / obscure-only)";
              }
            ];
          }
          {
            matcher = "Edit|MultiEdit|Write|NotebookEdit|Bash";
            hooks = [
              {
                type = "command";
                command = "${lib.getExe mr-size} claude-post";
                timeout = 20;
                description = "MR size gate: warn the agent once its work in progress outgrows one reviewable MR";
              }
            ];
          }
        ];
      };
      agentPushNotifEnabled = true;
      theme = "dark-ansi";
      statusLine = {
        type = "command";
        command = "${statusLine}";
      };
    };
  };

  home.file.".claude/hooks/enforce-comment-policy.mjs" = {
    force = true;
    source = "${commentPolicy}/enforce-comment-policy.mjs";
  };

  # The reporting side of the same install

  # `claude-stats` reads the transcripts this configuration produces and says
  # where the tokens went: per tool, per skill, per rule file, per subagent, per
  # hook. It is a package of its own so it can be run anywhere (see
  # =pkgs/claude-stats.org=); installed here because the questions it answers are
  # about this configuration.

  home.packages = [
    (pkgs.callPackage ../../../../pkgs/claude-stats.nix { })
    rtk-shim
    serena-shared
    mr-size
    claudeWork
  ]
  ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin limitResets;

  # The limit-reset count, kept fresh

  # =claude-limit-resets= (above, on the Macs: it reads the macOS keychain) runs
  # at login and every fifteen minutes after, at background priority. Only what
  # goes wrong is logged, to =~/Library/Logs/claude-limit-resets.log=; a run by
  # hand prints the count.

  launchd.agents.claude-limit-resets = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      ProgramArguments = [ (lib.getExe limitResets) ];
      StartInterval = 900;
      RunAtLoad = true;
      ProcessType = "Background";
      StandardOutPath = "/dev/null";
      StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/claude-limit-resets.log";
    };
  };

  # Ensure uv-installed tools (serena-hooks, etc.) are on PATH for

  # Claude Code hook subshells (/bin/sh -c …) and login shells.

  home.sessionPath = [ "$HOME/.local/bin" ];

  # Serena from PyPI through uv, at serenaVersion

  # Its hooks and =serena-shared= run =~/.local/bin/serena= and =serena-hooks=, which
  # uv installs from the =serena-agent= package. Activation installs that release
  # when the binary is missing or reports another version, so every host that
  # gets the hooks also gets what they run. Without a network the install fails
  # quietly and the hooks stay inert, because each one exits when its binary is
  # absent. The MCP registration stays a manual =claude mcp add=, as above.

  home.activation.serenaTools = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    want="Serena ${serenaVersion}"
    have=$("$HOME/.local/bin/serena" --version 2>/dev/null || true)
    if [ "$have" != "$want" ]; then
      run ${pkgs.uv}/bin/uv tool install --force "serena-agent==${serenaVersion}" \
        || echo "serena: could not install serena-agent ${serenaVersion}; its hooks stay inert" >&2
    fi
  '';

  # Orca's agents get these settings at the next switch, not the next account change

  # Orca runs Claude from a profile directory per account, and that profile's
  # settings.json is Orca's own copy of =~/.claude/settings.json= with Orca's
  # hooks added (every one of them talks to =ORCA_AGENT_HOOK_PORT=). The copy is
  # made when Orca sees fit -- an account selection redoes it on one host and
  # not on another -- and not when this file changes, so a switch that adds a
  # hook or a permission, or moves a hook to a new store path, would reach
  # Orca's agents late or never. Activation therefore rebuilds each profile's
  # copy the way Orca builds it: these settings, plus the hook entries Orca
  # added, plus any top-level key only the profile has. A profile already up to
  # date is left alone, and sessions already running keep the settings they
  # started with. macOS can refuse writes under =~/Library/Application Support=
  # depending on which app ran the rebuild, so a refusal is reported rather
  # than failing the switch.

  home.activation.orcaClaudeSettings =
    lib.hm.dag.entryAfter
      [
        "claudeCodeSettings"
        "linkGeneration"
      ]
      ''
        jq=${lib.getExe pkgs.jq}
        for settings in "$HOME/Library/Application Support/orca/claude-profiles"/*/home/settings.json; do
          [ -f "$settings" ] && [ ! -L "$settings" ] && [ -f "$HOME/.claude/settings.json" ] || continue
          merged=$("$jq" --slurpfile home "$HOME/.claude/settings.json" '
            . as $profile
            | ($profile + $home[0])
            | .hooks = reduce (($profile.hooks // {}) | to_entries[]) as $event
                (($home[0].hooks // {});
                 .[$event.key] = ((.[$event.key] // []) as $mine
                   | $mine + [ $event.value[]
                       | select(tostring | contains("ORCA_AGENT_HOOK_PORT"))
                       | select(. as $entry | any($mine[]; . == $entry) | not) ]))
          ' "$settings") || { warnEcho "orca: could not read $settings"; continue; }
          if [ "$("$jq" -S . <<<"$merged")" != "$("$jq" -S . "$settings")" ]; then
            if [ -z "''${DRY_RUN:-}" ]; then
              (umask 077 && printf '%s\n' "$merged" > "$settings.nix-new") \
                && mv "$settings.nix-new" "$settings" \
                || warnEcho "orca: could not refresh $settings"
            fi
            verboseEcho "orca: refreshed $settings"
          fi
        done
      '';

  # The work account's command and folder

  # =claude-work= (in =home.packages= above) is =claude= forced onto the work
  # account wherever it runs: the way to sign in (=claude-work auth login=) and to start a work session outside
  # the work folders. The folder's links are made on every switch, after the
  # personal folder's own files are in place.

  home.activation.claudeWorkFolder =
    lib.hm.dag.entryAfter [ "claudeCodeSettings" "linkGeneration" ]
      ''
        work="$HOME/.claude-work"
        run mkdir -p "$work"
        for entry in ${lib.escapeShellArgs sharedEntries}; do
          if [ ! -e "$work/$entry" ] && [ ! -L "$work/$entry" ]; then
            run ln -s "$HOME/.claude/$entry" "$work/$entry"
          fi
        done
      '';
}
