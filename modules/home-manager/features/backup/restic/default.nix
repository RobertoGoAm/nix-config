# Automatic restic backup of this machine (prometheus, the work...

# Automatic restic backup of this machine (prometheus, the work laptop) -> vulcan,
# over Tailscale, every 30 min. Incremental + client-side encrypted; then a
# rewind-friendly prune. vulcan separately copies the repo OFFSITE to Backblaze
# B2 (that half lives in the private vulcan-services layer, since it holds the B2
# credentials).

# There are ZERO secrets in this file, so it's safe in the public repo. All
# instance data lives in two runtime files the user drops in (Bitwarden-synced),
# and the agent NO-OPS until they exist — so importing/rebuilding never breaks:

#   ~/.config/restic/repository  — e.g. sftp:USER@vulcan.<tailnet>:Backups/restic/prometheus
#   ~/.config/restic/password    — the repo password (chmod 600). LOSE THIS = the
#                                  backups are unrecoverable, so store it in Bitwarden.

# First-time setup (once):
#   1. On vulcan: `mkdir -p ~/Backups/restic`
#   2. `ssh USER@vulcan.<tailnet>` once so its host key is trusted (the agent runs
#      non-interactively and can't accept it).
#   3. Create the two files above.
#   4. Seed on the LAN by running the agent's script by hand once (it auto-inits
#      the repo). After that the 30-min agent just does incrementals.

{
  config,
  lib,
  pkgs,
  ...
}:
let
  enable = pkgs.stdenv.hostPlatform.isDarwin;

  # The reproducible bulk — dependencies, build output, bytecode,...

  # The reproducible bulk — dependencies, build output, bytecode, caches. `.git`
  # is deliberately KEPT (that's your uncommitted work). Mostly base-name patterns
  # so they match at any depth; we verify real coverage with `--dry-run` at seed.

  excludes = pkgs.writeText "restic-excludes.txt" ''
    # dependencies / vendored
    node_modules
    .venv
    venv
    vendor
    Pods
    .terraform
    .direnv
    # build output / bytecode
    target
    __pycache__
    *.pyc
    *.class
    DerivedData
    CoreSimulator
    *.xcarchive
    # tool caches (whole dirs — reproducible)
    .gradle
    .m2
    .cargo
    .rustup
    .npm
    .pnpm-store
    .cache
    Caches
    .pytest_cache
    .mypy_cache
    # macOS / orbstack junk
    .DS_Store
    .Trash
    .orbstack
    # ~/.claude keeps its settings, skills, agents and plugins; these three are
    # the parts that are either regenerable or enormous. projects/ is the session
    # transcripts: 1.1G of the directory's 1.1G, appended to all day. Object lock
    # holds every snapshot for 90 days, so anything sent there cannot be taken
    # back out -- which is the whole argument for leaving them until asked for.
    ${config.home.homeDirectory}/.claude/projects
    ${config.home.homeDirectory}/.claude/shell-snapshots
    ${config.home.homeDirectory}/.claude/image-cache
    # Herdr's desktop app writes a 776K type file into every mod folder it
    # checks (23M across them) and keeps the media of its release notes; both
    # come back on their own. Its own data beside them -- shared.json,
    # view.json, layouts/.state, data/ -- is small and stays in.
    gpui-kit.d.ts
    ${config.home.homeDirectory}/.config/herdr-app/update-notes-media
  '';

  backup = pkgs.writeShellScript "restic-backup" ''
    set -u
    export PATH=${
      lib.makeBinPath [
        pkgs.restic
        pkgs.openssh
        pkgs.rsync
      ]
    }:/usr/bin:/bin

    # The script keeps its own log rather than launchd, which only ever
    # appends: past 10 MB the log is cut to its last megabyte before the run
    # adds to it. Errors still go to launchd's restic-backup.err.log.
    LOG="$HOME/Library/Logs/restic-backup.out.log"
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 10485760 ]; then
      tail -c 1048576 "$LOG" > "$LOG.new" && mv -f "$LOG.new" "$LOG"
    fi
    exec >>"$LOG"

    REPO_FILE="$HOME/.config/restic/repository"
    export RESTIC_PASSWORD_FILE="$HOME/.config/restic/password"

    # Not configured yet -> no-op, so importing this feature never breaks a rebuild.
    if [ ! -r "$REPO_FILE" ] || [ ! -r "$RESTIC_PASSWORD_FILE" ]; then
      echo "restic-backup: ~/.config/restic/{repository,password} missing; skipping"
      exit 0
    fi
    export RESTIC_REPOSITORY="$(cat "$REPO_FILE")"
    # Optional healthchecks.io dead-man's switch. Secret-free: the ping URL lives in the
    # runtime file ~/.config/restic/healthchecks.env (HC_PROMETHEUS), so nothing sensitive
    # is in this public module. Absent -> no ping (the pinging is simply skipped).
    [ -r "$HOME/.config/restic/healthchecks.env" ] && { set -a; . "$HOME/.config/restic/healthchecks.env"; set +a; }

    # The launchd agent has no ssh-agent, so an sftp repo must be reached with an
    # on-disk key (e.g. a sops-decrypted one) — the default identity search in the
    # background otherwise hits the (approval-gated) Bitwarden agent and fails. If
    # ~/.config/restic/ssh_key names a private key, force it for the transport;
    # otherwise fall back to default ssh (non-sftp repos ignore this entirely).
    SFTP_CMD=""
    REMOTE=""
    SSH="ssh -o BatchMode=yes -o ConnectTimeout=10"
    SSHKEY_FILE="$HOME/.config/restic/ssh_key"
    case "$RESTIC_REPOSITORY" in
      sftp:*)
        REMOTE="''${RESTIC_REPOSITORY#sftp:}"; REMOTE="''${REMOTE%%:*}"   # user@host
        if [ -r "$SSHKEY_FILE" ]; then
          KEY="$(cat "$SSHKEY_FILE")"
          SFTP_CMD="ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes $REMOTE -s sftp"
          SSH="$SSH -i $KEY -o IdentitiesOnly=yes"
        fi ;;
    esac
    # restic wrapper that injects the forced-key sftp.command when one is set.
    rr() { if [ -n "$SFTP_CMD" ]; then restic -o "sftp.command=$SFTP_CMD" "$@"; else restic "$@"; fi; }

    # vulcan's own state, pulled in so it reaches Backblaze too.
    #
    # restic runs on this machine only. vulcan is the repository host, not a
    # client, so the services it runs -- readeck and calibre-web -- had their
    # data on exactly one disk. Mirroring it here
    # is what puts it in the encrypted repo, and vulcan's own copy of that repo
    # to B2 is what then puts it offsite and immutable. Four megabytes.
    #
    # Directories rather than an archive, deliberately: restic dedups unchanged
    # files to nothing, where a fresh tarball every thirty minutes would store
    # the whole lot again each time.
    #
    # SQLite is the catch. readeck's database runs in WAL mode, so the file on
    # disk is not a consistent database by itself and copying it live can yield
    # something that will not open. `.backup' on the far side makes a real
    # snapshot and that is what travels; the live files come too, but db/ is
    # the copy to restore from.
    #
    # Every step is non-fatal: vulcan being asleep must not fail the backup of
    # this machine, and a failed mirror keeps the previous copy rather than
    # deleting it.
    MIRROR="$HOME/.local/state/vulcan"
    if [ -n "$REMOTE" ]; then
      mkdir -p "$MIRROR"
      $SSH "$REMOTE" '
        set -eu
        R="$HOME/Library/Application Support/reading"
        S="$HOME/.cache/reading-consistent"
        mkdir -p "$S"
        for db in "$R"/*/*.db "$R"/*/*.sqlite3; do
          [ -f "$db" ] || continue
          /usr/bin/sqlite3 "$db" ".backup $S/$(basename "$(dirname "$db")")-$(basename "$db")"
        done' 2>/dev/null \
        || echo "restic-backup: could not snapshot vulcan databases; mirroring live files only"

      for pair in ".cache/reading-consistent/|db" \
                  "Library/Application Support/reading/|reading" \
                  "books/|books"; do
        SRC="''${pair%%|*}"; DST="''${pair##*|}"
        rsync -a --delete -e "$SSH" "$REMOTE:$SRC" "$MIRROR/$DST/" 2>/dev/null \
          || echo "restic-backup: mirror of vulcan:$SRC failed; keeping the previous copy"
      done
    fi

    # Only the paths that actually exist (a missing ~/.aws etc. must not be fatal).
    #
    # finance is the hledger journal: small, hand-typed, and the one thing here
    # that cannot be re-downloaded or regenerated from anywhere.
    #
    # books carries the reading notes. The EPUBs in it are replaceable and the
    # Calibre library proper lives on vulcan, so this is mostly the notes tree
    # -- but excluding the books would mean maintaining a second exclude rule
    # for a directory measured in megabytes.
    #
    # herdr-core is the server under Herdr: its state names every space and tab,
    # the machines it reaches and what each terminal last showed, in about a
    # hundred kilobytes. The binaries it updates itself into ~/.local/share are
    # downloads, and stay out.
    PATHS=""
    for p in Development Documents Desktop Pictures finance books \
             .local/state/vulcan .local/state/herdr-core .local/state/herdr \
             .config .claude .ssh .gnupg .aws .kube; do
      [ -e "$HOME/$p" ] && PATHS="$PATHS $HOME/$p"
    done
    [ -n "$PATHS" ] || { echo "restic-backup: nothing to back up"; exit 0; }

    # Clear stale locks FIRST, before anything that needs the repo. Order here has
    # now caused two separate multi-day outages, in both directions:
    #
    #   unlock only when the probe fails -> a stale NON-exclusive lock does not
    #     fail `cat config`, so the probe passed, backups kept succeeding and
    #     pinging the dead-man's switch, and only forget/prune were blocked. Five
    #     days of silently dead retention.
    #   unlock only after the probe passes -> a stale EXCLUSIVE lock (left by a
    #     crashed prune) DOES fail `cat config`, so the probe fell straight to
    #     `init`, failed, and exited before ever reaching the recovery. Five days
    #     of no backups at all, reported as "repo unreachable".
    #
    # Unconditional and first is the only ordering that survives both. `restic
    # unlock` removes only locks whose owning process is gone (same host, dead
    # PID) and never a live one, so it is safe even when another run is genuinely
    # in flight, and a no-op on an unreachable repo.
    LOCKS="$(rr unlock 2>&1)"
    case "$LOCKS" in
      ""|*"removed 0 locks"*) ;;
      *) echo "restic-backup: $LOCKS (stale lock from a crashed run)" ;;
    esac

    # Now the probe means what it says: with locks cleared, a failure here is a
    # genuinely unreachable or uninitialised repo.
    if ! rr cat config >/dev/null 2>&1; then
      if rr init >/dev/null 2>&1; then
        echo "restic-backup: initialised a new repository"
      else
        echo "restic-backup: repo unreachable (network, host key or credentials); skipping"
        exit 0
      fi
    fi

    # --skip-if-unchanged (restic >=0.17) avoids identical 30-min snapshots; probe
    # for it so an older restic doesn't hard-fail on an unknown flag.
    SKIP=""; restic backup --help 2>&1 | grep -q -- --skip-if-unchanged && SKIP="--skip-if-unchanged"

    # shellcheck disable=SC2086
    rr backup $PATHS $SKIP --exclude-file=${excludes} --tag auto 2>&1 \
      || { echo "restic-backup: backup failed after a successful repo probe; see the error above"; exit 0; }

    # Backup to vulcan succeeded -> ping the dead-man's switch. (The offsite B2 copy is
    # vulcan's own agent, watched by its own healthchecks check.)
    [ -n "''${HC_PROMETHEUS:-}" ] && curl -fsS -m10 --retry 2 "$HC_PROMETHEUS" >/dev/null 2>&1 || true

    # Fast: trim the snapshot list to the rewind-friendly policy (no repack here).
    # --tag auto so any manual pre-refactor snapshots you make are left untouched.
    # Non-fatal, but never silent: a swallowed failure here is invisible for as
    # long as it lasts, because the backup itself keeps succeeding. Quiet, as
    # its table of every snapshot kept, run after run, is what filled the log.
    rr forget --quiet --tag auto \
      --keep-within 3d --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --keep-yearly 2 \
      2>&1 || echo "restic-backup: forget FAILED — retention is not being applied"

    # Expensive repack at most ~once/day.
    STAMP="$HOME/.config/restic/.last-prune"
    if [ ! -f "$STAMP" ] || find "$STAMP" -mmin +1200 2>/dev/null | grep -q .; then
      if rr prune 2>&1; then
        : > "$STAMP"
      else
        echo "restic-backup: prune FAILED — reclaimable space is not being freed"
      fi
    fi
  '';
in
lib.mkIf enable {
  home.packages = [ pkgs.restic ];

  # Every 30 min, at login, background + low-IO so it never gets in...

  # Every 30 min, at login, background + low-IO so it never gets in your way.

  launchd.agents.restic-backup = {
    enable = true;
    config = {
      ProgramArguments = [ "${backup}" ];
      RunAtLoad = true;
      StartInterval = 1800;
      ProcessType = "Background";
      LowPriorityIO = true;
      StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/restic-backup.err.log";
    };
  };
}
