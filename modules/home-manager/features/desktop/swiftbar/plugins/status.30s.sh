#!/bin/sh
# One menu bar item for everything. SwiftBar rotates through the lines before
# the first `---`, so vitals, health and the current track share a single slot
# instead of taking three.
#
# Cost matters at this cadence: the cheap probes run every time, the slow ones
# (restic over the network, check-pins' ~15 API calls) are cached and only
# refreshed at their own interval. Without that, a 30s plugin would hammer
# vulcan and the marketplace all day.
#
# PATH traps, both of which cost a rewrite: this profile's `date` and `stat` are
# GNU coreutils, not BSD, and `route` lives in /sbin.
set -eu
export PATH="/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:/usr/local/bin:/sbin:/usr/sbin:/usr/bin:/bin"

CACHE="${TMPDIR:-/tmp}/swiftbar-status"; mkdir -p "$CACHE"

# cached <name> <max-age-seconds> <command...>
cached() {
  name="$1"; max="$2"; shift 2
  f="$CACHE/$name"
  stale=$(python3 -c "
import os,sys,time
p=sys.argv[1]
print(1 if not os.path.exists(p) or time.time()-os.path.getmtime(p) > float(sys.argv[2]) else 0)
" "$f" "$max")
  if [ "$stale" = "1" ]; then
    # $$ in the temp name: SwiftBar's scheduled run and a manual one can
    # overlap, and with a shared "$f.tmp" the first mv wins while the second
    # fails on a file that is already gone.
    t="$f.$$.tmp"
    if "$@" >"$t" 2>/dev/null; then
      mv -f "$t" "$f"
    else
      # Keep the previous value rather than blanking it. A failed probe here
      # is nearly always transient -- a network blip, a daemon restarting --
      # and truncating meant one bad run made a whole menu section vanish
      # until the TTL expired. mtime is deliberately left stale so the next
      # run retries instead of waiting out the TTL on a value it never got --
      # which takes backdating the empty placeholder when there was no
      # previous value, or the file it creates looks fresh and the section
      # stays blank for the whole TTL.
      rm -f "$t"
      [ -e "$f" ] || { : >"$f" && touch -t 200001010000 "$f"; }
    fi
  fi
  cat "$f" 2>/dev/null || true
}

# ---- slow probes, cached -------------------------------------------------
# An sftp repo needs the on-disk key named by ~/.config/restic/ssh_key, the
# same one restic-backup forces. SwiftBar's plugins run without an ssh-agent,
# so the default identity search reaches the approval-gated Bitwarden agent
# and the transport is refused -- and a refused probe keeps the last good
# value, which then just ages.
backup_age() {
  conf="$HOME/.config/restic"
  [ -r "$conf/repository" ] && [ -r "$conf/password" ] || { echo "n/a"; return; }
  repo="$(cat "$conf/repository")"
  opts=""
  case "$repo" in
    sftp:*)
      if [ -r "$conf/ssh_key" ]; then
        remote="${repo#sftp:}"; remote="${remote%%:*}"
        opts="-o sftp.command=ssh -i $(cat "$conf/ssh_key") -o IdentitiesOnly=yes -o BatchMode=yes $remote -s sftp"
      fi ;;
  esac
  # `--latest 1' is one snapshot per host and path set, so adding a directory
  # to the backup starts a second group and the array holds one entry per set
  # the repo still has. The newest of them is the answer; the first is
  # whichever group happens to sort first.
  RESTIC_REPOSITORY="$repo" RESTIC_PASSWORD_FILE="$conf/password" \
    restic ${opts:+"$opts"} snapshots --no-lock --latest 1 --json 2>/dev/null \
    | jq -r 'if length == 0 then "none" else (max_by(.time) | .time) end'
}
pins_state() { check-pins "$HOME/nix-config" --quiet 2>/dev/null | grep -c STALE || echo 0; }
# Free space on the backup target. A full vulcan fails backups with a different
# error than a stale lock, and the health line would just call it "unreadable".
# One SSH round trip for everything vulcan knows: free space on the backup
# target, and how long ago each of its own backup jobs last wrote a log. Those
# jobs (Home Assistant, network config) have their own healthchecks but are
# otherwise invisible from this machine.
vulcan_state() {
  ssh -o BatchMode=yes -o ConnectTimeout=8 vulcan.tail5ec262.ts.net '
    df -h ~/Backups 2>/dev/null | tail -1 | awk "{print \"disk|\"\$5\" used, \"\$4\" free\"}"
    now=$(date +%s)
    for f in ~/Library/Logs/*backup*.out.log; do
      [ -e "$f" ] || continue
      printf "job|%s|%s\n" "$(basename "$f" .out.log)" "$(( (now - $(date -r "$f" +%s)) / 60 ))"
    done
  ' 2>/dev/null
}

# Second-hand gear worth being told about. 15 minutes, not 30 seconds: a dozen
# searches at the plugin's own cadence would be well over a thousand requests
# an hour to other people's sites to learn nothing new, and listings do not
# appear that fast.
# An edited search list, or a new probe after a rebuild, searches again at once
# rather than when the fifteen minutes are up. The list is a plain file, so its
# mtime says when it changed. The probe is a store path, and every store file is
# dated 1970, so it is told apart by where it resolves to instead: a rebuild
# that changes it gives it a new store path.
_sh_probe="$(readlink -f "$HOME/.config/swiftbar/lib/secondhand" 2>/dev/null || true)"
if [ -n "$(find "$HOME/.config/swiftbar/secondhand-searches.json" -newer "$CACHE/secondhand" 2>/dev/null)" ] ||
  [ "$_sh_probe" != "$(cat "$CACHE/secondhand.probe" 2>/dev/null || true)" ]; then
  rm -f "$CACHE/secondhand"
  printf '%s' "$_sh_probe" >"$CACHE/secondhand.probe"
fi
SECONDHAND="$(cached secondhand 900 python3 "$HOME/.config/swiftbar/lib/secondhand/probe.py")"

BACKUP_TS="$(cached backup 300 backup_age)"
# 30 min, not 6 h: the pin count is cheap to compute (concurrent lookups,
# well under a second) and a long TTL made the panel contradict itself —
# it kept showing "1 pin stale" for hours after the pin had been bumped,
# with nothing on screen to say the number was old.
PINS_STALE="$(cached pins 1800 pins_state)"
VULCAN="$(cached vulcan 1800 vulcan_state)"

# ---- cheap probes, every run --------------------------------------------
IFACE="$(route -n get default 2>/dev/null | awk '/interface:/{print $2}' || true)"
# getairportnetwork reports "not associated" on an iPhone hotspot; getsummary
# still knows the SSID, and knowing which network you are on is the first
# question when the internet is missing.
SSID="$(ipconfig getsummary en0 2>/dev/null | awk -F' SSID : ' '/ SSID : /{print $2; exit}' || true)"
NET_CODE="$(curl -s -m 5 -o /dev/null -w '%{http_code}' https://connectivitycheck.gstatic.com/generate_204 2>/dev/null || true)"
FILTERED="$(dig +short +time=2 +tries=1 tunnel.ngrok.com 2>/dev/null | head -1 || true)"
TS_JSON="$(tailscale status --json 2>/dev/null || true)"
AWAKE="$(pmset -g assertions 2>/dev/null | awk '/PreventUserIdleDisplaySleep/{print $2; exit}')"
HOLDER="$(pmset -g assertions 2>/dev/null | awk -F'[()]' '/PreventUserIdleDisplaySleep.*named/{print $2; exit}')"
DISK="$(df -h / 2>/dev/null | awk 'NR==2{print $4" free, "$5" used"}')"
METRICS="$(macmon pipe --samples 1 2>/dev/null || true)"
# Containers: show what is up and what is not. Exited containers are not
# flagged — one here has been down six weeks on purpose — but a running one
# whose health check fails is unambiguous. Only running ones: a container
# stopped by hand keeps the last health result it had, and its check fails
# as it shuts down, so it would read as unhealthy for as long as it is off.
CONTAINERS="$(timeout 8 docker ps -a --format '{{.Names}}\t{{.State}}' 2>/dev/null || true)"
# Distinguish "no containers" from "could not ask": with OrbStack closed the
# section used to vanish silently, which reads exactly like everything is fine.
DOCKER_UP=$(timeout 8 docker info >/dev/null 2>&1 && echo 1 || echo 0)
UNHEALTHY="$(timeout 8 docker ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null | tr '\n' ' ' || true)"

# /bin/ps explicitly: this profile's ps is procps, whose flags differ. rss is
# KiB, pcpu is a percentage, and comm is a full path that contains spaces — so
# the renderer splits on the first two fields only.
#
# No head cap here. An earlier version took the first 400 lines, but ps orders
# by PID, so that dropped an arbitrary third of 630 processes and reported
# Chrome at 1.10G instead of 2.64G. Aggregating by app needs every process.
PS_DATA="$(/bin/ps -Ao rss=,pcpu=,comm= 2>/dev/null || true)"

REPO="$HOME/nix-config"
DIRTY="$(git -C "$REPO" status --porcelain 2>/dev/null | grep -vc '^??' || echo 0)"
AHEAD="$(git -C "$REPO" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)"

# What `nix-update` would cost. A cat, not a probe: working the answer out means
# updating a flake and evaluating a whole darwin system, minutes of CPU, so a
# launchd agent does it every six hours and leaves the verdict here. See
# features/cli/nix-preflight.nix.
PREFLIGHT="$(cat "$HOME/.cache/nix-preflight/report.json" 2>/dev/null || true)"

# Now-playing over the Web API rather than AppleScript, so this works with no
# desktop app: it reports whatever Connect device is active, normally the
# headless librespot agent. spotify-ctl prints nothing and exits 0 when it has
# no credentials or nothing is playing, so the section simply disappears.
SPOT_STATE=""; SPOT_TRACK=""; SPOT_ARTIST=""
SPOT_LINE="$(cached spotify 25 spotify-ctl now)"
# Cached longer than now-playing: the device list changes when a machine wakes
# or librespot restarts, not between tracks.
SPOT_DEVICES="$(cached spotify-devices 120 spotify-ctl devices)"
if [ -n "$SPOT_LINE" ]; then
  SPOT_STATE="$(printf '%s' "$SPOT_LINE" | cut -f1)"
  SPOT_ARTIST="$(printf '%s' "$SPOT_LINE" | cut -f2)"
  SPOT_TRACK="$(printf '%s' "$SPOT_LINE" | cut -f3)"
fi

export SECONDHAND BACKUP_TS PINS_STALE PREFLIGHT VULCAN SSID PS_DATA CONTAINERS DOCKER_UP UNHEALTHY IFACE NET_CODE FILTERED TS_JSON AWAKE HOLDER DISK METRICS DIRTY AHEAD SPOT_STATE SPOT_TRACK SPOT_ARTIST SPOT_DEVICES
python3 "$HOME/.config/swiftbar/lib/status-render.py"
