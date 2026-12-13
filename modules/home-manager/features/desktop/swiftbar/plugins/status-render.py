"""Render the SwiftBar status item from probe results passed in the environment.

Lines before the first `---` rotate in the menu bar, so vitals, health and the
current track share one slot. Everything else goes in the dropdown, grouped
into submenus with `--`.
"""

import atexit
import datetime
import io
import json
import os
import re
import shutil
import sys
import urllib.parse

def parse_rfc3339(ts):
    """Parse an RFC3339 timestamp on the Python this actually runs under.

    /usr/bin/python3 is 3.9 on macOS, and its fromisoformat accepts fractional
    seconds only in exactly 3 or 6 digits, and refuses a trailing Z. restic
    emits whatever precision it happens to have, so a snapshot stamped
    .04566 -- five digits -- crashed the plugin outright and the menu bar
    showed a traceback instead of a status. Pad the fraction to six and spell
    Z out, then 3.9 is happy and 3.11+ is unaffected.
    """
    ts = ts.strip()
    if ts[-1:] in ("Z", "z"):
        ts = ts[:-1] + "+00:00"
    m = re.match(r"^(.*\d{2}:\d{2}:\d{2})\.(\d+)(.*)$", ts)
    if m:
        ts = "{}.{}{}".format(m.group(1), (m.group(2) + "000000")[:6], m.group(3))
    return datetime.datetime.fromisoformat(ts)


def quote_url(url):
    """SwiftBar splits a menu row on whitespace to find its parameters, so a
    href with a space in it loses everything after the space."""
    return urllib.parse.quote(url, safe="/:=?&%#+")


# SwiftBar 2.1.1 greys out a submenu parent once its title changes. It updates
# an open menu in place, and patching a row that has no action of its own also
# clears the routing AppKit gave it for opening the submenu -- so "Segunda
# mano 5" goes dead the first time it becomes "Segunda mano 6", and the
# nix-config row the first time a commit moves its counts. Rows whose titles
# never change, like System, are never patched and never notice. The 2.1.2
# betas fix it (swiftbar/SwiftBar#518); until a release does, every parent gets
# an action of its own, and refresh is the one that does no harm.
#
# Applied to the finished menu rather than at each print, so a section added
# later is covered without anyone remembering to.
ACTIONS = ("href=", "bash=", "stdin=", "refresh=true")


def keep_parents_enabled(lines):
    """Give every submenu parent in LINES an action, so SwiftBar keeps it enabled."""
    def depth(line):
        return (len(line) - len(line.lstrip("-"))) // 2

    def separator(line):
        return not line.strip("-")

    for i, line in enumerate(lines[:-1]):
        child = lines[i + 1]
        if separator(line) or separator(child) or depth(child) != depth(line) + 1:
            continue
        title, bar, params = line.partition(" | ")
        if not any(action in params for action in ACTIONS):
            lines[i] = f"{title} | {params} refresh=true" if bar else f"{line} | refresh=true"
    return lines


_menu = io.StringIO()
sys.stdout = _menu


@atexit.register
def _emit_menu():
    sys.stdout = sys.__stdout__
    sys.stdout.write("\n".join(keep_parents_enabled(_menu.getvalue().split("\n"))))


env = os.environ.get


def num(name, default=0):
    try:
        return int(env(name) or default)
    except ValueError:
        return default


metrics = {}
try:
    metrics = json.loads(env("METRICS") or "")
except Exception:
    pass

tail = {}
try:
    tail = json.loads(env("TS_JSON") or "")
except Exception:
    pass

secondhand = {}
try:
    secondhand = json.loads(env("SECONDHAND") or "")
except Exception:
    pass
secondhand_items = secondhand.get("items") or []
# The probe's answer is cached for fifteen minutes, so a listing hidden from
# the menu is also dropped here, at once, rather than on the next search.
try:
    with open(os.path.expanduser("~/.config/swiftbar/secondhand-hidden.json"), encoding="utf-8") as fh:
        _hidden = json.load(fh)
except (OSError, ValueError):
    _hidden = {}
if isinstance(_hidden, dict) and _hidden:
    secondhand_items = [i for i in secondhand_items if str(i.get("id", "")) not in _hidden]
PLATFORM_NAMES = {"wallapop": "Wallapop", "milanuncios": "Milanuncios", "vinted": "Vinted"}

preflight = {}
try:
    preflight = json.loads(env("PREFLIGHT") or "")
except Exception:
    pass


def ago(seconds):
    return (f"{seconds/60:.0f}m" if seconds < 7200
            else f"{seconds/3600:.0f}h" if seconds < 86400
            else f"{seconds/86400:.0f}d")

# ---- health ---------------------------------------------------------------
problems = []

backup_line, backup_age_h = "unknown", None
ts = env("BACKUP_TS", "").strip()
if ts and ts not in ("none", "n/a"):
    age = (datetime.datetime.now(datetime.timezone.utc)
           - parse_rfc3339(ts)).total_seconds()
    backup_age_h = age / 3600
    backup_line = (f"{age/60:.0f}m ago" if age < 7200
                   else f"{age/3600:.0f}h ago" if age < 86400
                   else f"{age/86400:.0f}d ago")
    if backup_age_h > 12:
        problems.append(f"backup {backup_line}")
else:
    problems.append("backup unreadable")

if env("NET_CODE") != "204":
    problems.append("no internet")
elif env("FILTERED") != "0.0.0.0":
    problems.append("DNS unfiltered")

online = (tail.get("Self") or {}).get("Online")
peers = list((tail.get("Peer") or {}).values())
if tail and not online:
    problems.append("tailscale offline")

pins_stale = num("PINS_STALE")
if pins_stale:
    problems.append(f"{pins_stale} pins stale")

# An update that would not evaluate belongs here rather than in the nix-config
# section alone: it is the one preflight verdict that is a fault and not just a
# cost, and it means `nix-update` will rewrite the lock file and then fail.
if preflight.get("verdict") == "broken":
    problems.append("update would not evaluate")

# Containers: exited ones are not a fault — one here has been down six weeks by
# choice — but an unhealthy one means a health check is actively failing.
containers = [l.split("\t") for l in (env("CONTAINERS") or "").splitlines() if "\t" in l]
running = [c[0] for c in containers if c[1] == "running"]
stopped = [c[0] for c in containers if c[1] != "running"]
unhealthy = (env("UNHEALTHY") or "").split()
if unhealthy:
    problems.append(f"unhealthy: {' '.join(unhealthy)}")

# vulcan reports "disk|..." and one "job|name|minutes" line per backup job.
vulcan_disk, vulcan_jobs = "", []
for line in (env("VULCAN") or "").splitlines():
    parts = line.split("|")
    if parts[0] == "disk" and len(parts) > 1:
        vulcan_disk = parts[1].strip()
    elif parts[0] == "job" and len(parts) > 2:
        vulcan_jobs.append((parts[1], int(parts[2])))
try:
    if vulcan_disk and int(vulcan_disk.split("%")[0]) > 90:
        problems.append(f"vulcan disk {vulcan_disk}")
except ValueError:
    pass

# Roll helper processes up into their parent app: Chrome's twenty renderers
# individually say nothing, their total says a lot. The first ".app" in the
# path is the outermost bundle, which is the name worth showing.
#
# These are RSS sums, which is the right shape for ranking but will not match
# Activity Monitor: RSS counts shared pages once per process, so a
# many-process app reads high, and Activity Monitor reports physical footprint
# instead. Treat the order as accurate and the absolute numbers as an upper
# bound.
usage = {}
for line in (env("PS_DATA") or "").splitlines():
    parts = line.split(None, 2)
    if len(parts) < 3:
        continue
    try:
        rss_kib, pcpu = int(parts[0]), float(parts[1])
    except ValueError:
        continue
    path = parts[2]
    if ".app/" in path:
        name = path.split(".app/")[0].split("/")[-1]
    else:
        name = path.split("/")[-1]
    total = usage.setdefault(name, [0, 0.0])
    total[0] += rss_kib
    total[1] += pcpu

# ---- Claude limits ----------------------------------------------------------
# Claude Code's status line writes each account's limits to usage.json in the
# config folder that account runs under (claude.org): a used percentage and a
# reset time for the five-hour and the weekly window. Nothing else states them,
# so these are as fresh as the last Claude session on that account, and a
# window whose reset time has passed since then reads as reset rather than as
# its old percentage.
CLAUDE_ACCOUNTS = (("Personal", "~/.claude"), ("Work", "~/.claude-work"))
WINDOWS = (("seven_day", "week"), ("five_hour", "5h"))


def until(seconds):
    days, rest = divmod(int(seconds), 86400)
    hours, rest = divmod(rest, 3600)
    return f"{days}d {hours}h" if days else f"{hours}h {rest // 60}m" if hours else f"{rest // 60}m"


claude = []
now_s = datetime.datetime.now().timestamp()
for label, folder in CLAUDE_ACCOUNTS:
    try:
        with open(os.path.expanduser(f"{folder}/usage.json")) as f:
            data = json.load(f)
    except Exception:
        continue
    limits = {}
    for key, short in WINDOWS:
        window = (data.get("rate_limits") or {}).get(key)
        if not window:
            continue
        resets = window.get("resets_at")
        if resets and resets <= now_s:
            limits[short] = (0, None)
        else:
            limits[short] = (window.get("used_percentage", 0), resets)
    if limits:
        claude.append((label, limits, data.get("at")))

# ---- rotating title lines -------------------------------------------------
if metrics:
    mem = metrics["memory"]
    used_gib = mem["ram_usage"] / 2**30
    used_pct = mem["ram_usage"] / mem["ram_total"] * 100
    temp = metrics["temp"]["cpu_temp_avg"]
    icon = "☕" if env("AWAKE") == "1" else "☾"
    hot = used_pct > 90 or temp > 90
    # GiB rather than a bare percentage: "84%" gives no clue what it measures,
    # which was the same complaint as the unlabelled coffee cup.
    print(f"{icon} {used_gib:.1f}G {temp:.0f}°" + (" | color=red" if hot else ""))

# Only shown when something is wrong. A permanent green tick would eat a third
# of the rotation to say nothing, and a line that is always there stops being
# read — the appearance of this line is meant to be the signal.
if problems:
    print(f"⚠ {problems[0]} | color=red")

if backup_age_h is not None:
    # Without the "ago": the clock icon and the word already say that this is
    # an age, and in a rotating slot four characters of nothing is four
    # characters everything to the left of the item shifts by.
    print(f"⏱ backup {backup_line.removesuffix(' ago')}")

# A weekly limit three-quarters spent is worth a glance before starting
# something long; below that it would only be a number that never changes. The
# fullest account, with when it resets, as the weekday alone: the day is what
# decides whether to wait, and the hour is one click away below.
tight = [(used, label, resets) for label, limits, _ in claude
         for short, (used, resets) in limits.items() if short == "week" and used >= 75]
if tight:
    used, label, resets = max(tight)
    day = datetime.datetime.fromtimestamp(resets).strftime("%a") if resets else "?"
    print(f"✳ {label[0]} {used:.0f}% ↻{day}" + (" | color=red" if used >= 90 else ""))

# The heaviest thing on the machine right now — the question you actually have
# when the fans spin up, answered without opening anything.
if usage:
    top_cpu = max(usage.items(), key=lambda kv: kv[1][1])
    if top_cpu[1][1] >= 5:
        # Capped, because this name is whatever the busiest process calls
        # itself and some of them are long. The lines here rotate through one
        # slot, so the longest of them decides how wide the item is and how far
        # the icons to its left jump when it comes round.
        name = top_cpu[0] if len(top_cpu[0]) <= 14 else top_cpu[0][:13] + "…"
        print(f"⚡ {name} {top_cpu[1][1]:.0f}%")

# The track is read here for the dropdown, and deliberately not printed in the
# rotation. It was the widest line by a long way -- forty characters against
# eleven for the vitals -- and because these lines rotate through one slot, the
# widest of them sets how much of the menu bar the item claims and how far
# everything to its left jumps every few seconds. The whole of it, with the
# controls, is still one click away below.
track, artist = env("SPOT_TRACK", ""), env("SPOT_ARTIST", "")

# Only when there is something to look at. A tracker that says "0" all week is
# a line you stop reading, and then it says "3" and you still do not read it.
#
# The count alone, with no title. A listing title in the menu bar is a stranger's
# free text rendered at whatever width it happens to be, which pushes the rest of
# the rotation around and reads as noise; the count is the only part that says
# whether opening the menu is worth it.
if secondhand_items:
    print(f"🛒 {len(secondhand_items)}")

# Nothing above is guaranteed: with macmon unavailable and nothing wrong, the
# item would render blank and look broken. The track no longer counts towards
# this -- it is not in the rotation any more, so music playing does not save
# the title from being empty.
if not metrics and not problems:
    print("✓ | color=green")

# ---- dropdown -------------------------------------------------------------
print("---")

if problems:
    for p in problems:
        print(f"⚠ {p} | color=red")
    print("---")

print(f"Backup {backup_line} | bash=/bin/sh param1=-c param2='tail -40 ~/Library/Logs/restic-backup.out.log' terminal=true")
if vulcan_disk:
    print(f"--Target: vulcan {vulcan_disk}")
# Ages only, no verdict: a log's mtime says when the job last spoke, not
# whether it succeeded. Each job has its own healthchecks for that.
for name, mins in vulcan_jobs:
    age = f"{mins}m" if mins < 120 else f"{mins//60}h" if mins < 2880 else f"{mins//1440}d"
    print(f"--vulcan {name}: {age} ago")
print(f"--Run now | bash=/bin/launchctl param1=kickstart param2=-k param3=gui/{os.getuid()}/org.nix-community.home.restic-backup terminal=false refresh=true")
print("--Open log | bash=/bin/sh param1=-c param2='tail -40 ~/Library/Logs/restic-backup.out.log' terminal=true")

if claude:
    summary = " · ".join(f"{label[0]} {limits['week'][0]:.0f}%" for label, limits, _ in claude if "week" in limits)
    print(f"Claude week {summary}")
    for label, limits, at in claude:
        print(f"--{label}" + (f" · seen {ago(now_s - at)} ago" if at else ""))
        for short in ("week", "5h"):
            if short not in limits:
                continue
            used, resets = limits[short]
            colour = " | color=red" if used >= 90 else " | color=orange" if used >= 75 else ""
            if resets is None:
                print(f"----{short}: reset since last seen")
            else:
                when = datetime.datetime.fromtimestamp(resets).strftime("%a %d %b %H:%M")
                print(f"----{short}: {used:.0f}% used, {100 - used:.0f}% left · resets {when} (in {until(resets - now_s)}){colour}")

net_ok = env("NET_CODE") == "204"
print(f"Network {env('IFACE','?')} {'ok' if net_ok else 'DOWN'}")
if env("SSID"):
    print(f"--Network: {env('SSID')}")
print(f"--Probe: {env('NET_CODE') or 'timeout'}")
print(f"--DNS filter: {'active' if env('FILTERED') == '0.0.0.0' else 'NOT filtering'}")

if tail:
    up = sum(1 for p in peers if p.get("Online"))
    print(f"Tailnet {up} up")
    for p in sorted(peers, key=lambda p: p.get("HostName") or ""):
        mark = "●" if p.get("Online") else "○"
        print(f"--{mark} {p.get('HostName','?')}  {(p.get('TailscaleIPs') or ['?'])[0]}")

# Caffeination gets its own labelled row: the bar only has room for an icon,
# and an unlabelled icon is a guess.
if env("AWAKE") == "1":
    holder = env("HOLDER", "")
    print(f"☕ Display staying awake{f' — {holder}' if holder else ''}")
else:
    print("☾ Display will sleep normally")
print("--Keep awake 1 hour | bash=/usr/bin/caffeinate param1=-d param2=-t param3=3600 terminal=false")
print("--Keep awake 4 hours | bash=/usr/bin/caffeinate param1=-d param2=-t param3=14400 terminal=false")
print("--Stop keeping awake | bash=/usr/bin/pkill param1=-f param2=caffeinate terminal=false refresh=true")
print("--(only stops caffeinate — an app holding the assertion keeps it)")

if metrics:
    mem = metrics["memory"]
    print("System")
    print(f"--CPU  E {metrics['ecpu_usage'][1]*100:.0f}%   P {metrics['pcpu_usage'][1]*100:.0f}%   GPU {metrics['gpu_usage'][1]*100:.0f}%")
    print(f"--Temp  CPU {metrics['temp']['cpu_temp_avg']:.0f}°C   GPU {metrics['temp']['gpu_temp_avg']:.0f}°C")
    print(f"--RAM  {mem['ram_usage']/2**30:.1f} / {mem['ram_total']/2**30:.0f} GiB   swap {mem['swap_usage']/2**30:.1f} GiB")
    print(f"--Power  {metrics['all_power']:.1f} W")
    print(f"--Disk  {env('DISK','?')}")

if env("DOCKER_UP") != "1":
    print("Containers — OrbStack not running")
elif containers:
    print(f"Containers {len(running)} up" + (f", {len(stopped)} stopped" if stopped else ""))
    for name in running:
        print(f"--● {name}")
    for name in stopped:
        print(f"--○ {name}")


if usage:
    for label, key, fmt in (
        ("Top CPU", lambda kv: kv[1][1], lambda kv: f"{kv[1][1]:5.1f}%  {kv[0]}"),
        ("Top RAM", lambda kv: kv[1][0], lambda kv: f"{kv[1][0]/2**20:5.2f}G  {kv[0]}"),
    ):
        print(label)
        for entry in sorted(usage.items(), key=key, reverse=True)[:10]:
            print(f"--{fmt(entry)}")

dirty, ahead = num("DIRTY"), num("AHEAD")
state = "clean" if not (dirty or ahead) else f"{dirty}△ {ahead}↑"
# The verdict rides on the parent row only when it is not "clear": on a good day
# the row should read the same as it always did, and the whole point of the
# check is to be silent until it has something to say.
verdict = preflight.get("verdict")
if verdict and verdict != "clear":
    state += " · update " + {"heavy": "heavy", "big": "long", "broken": "broken"}.get(verdict, verdict)
print(f"nix-config {state}")
print(f"--Uncommitted: {dirty}    Unpushed: {ahead}")
print(f"--Pins stale: {pins_stale}")

# What `nix-update` would cost, from the report the launchd agent leaves behind.
# Nothing is printed when there is no report yet -- a machine that has never run
# the agent should not grow an empty section.
if preflight:
    age = ago(max(0, int(datetime.datetime.now().timestamp()) - preflight.get("checked", 0)))
    builds = preflight.get("builds") or []
    heavy = preflight.get("heavy") or []
    moved = preflight.get("updated") or []
    if verdict == "broken":
        print(f"--Update: would not evaluate ({age} ago) | color=red")
        print(f"----{preflight.get('error') or 'no message'}")
    else:
        mib = preflight.get("download_mb") or 0
        summary = f"{len(builds)} to build, {mib/1024:.1f} GiB to fetch" if mib >= 1024 \
            else f"{len(builds)} to build, {mib:.0f} MiB to fetch"
        print(f"--Update: {summary} ({age} ago)" + (" | color=orange" if heavy else ""))
    if verdict != "broken":
        if heavy:
            print(f"----Slow from source: {', '.join(heavy)}")
        # A generation rebuilds dozens of wrappers, activation scripts and
        # link farms whose names say nothing about what the update costs. The
        # first handful is enough to recognise the shape of it; the count
        # carries the rest.
        for name in builds[:8]:
            print(f"----{name}")
        if len(builds) > 8:
            print(f"----... and {len(builds) - 8} more")
    if moved:
        print(f"--Inputs that moved: {', '.join(moved)}")
    print("--Re-check now | bash=/bin/sh param1=-c param2='nix-preflight --out ~/.cache/nix-preflight/report.json' terminal=false refresh=true")
    # The verdict exists to answer "is now a good moment", so the menu offers
    # the thing it is a verdict about. Both are zsh functions, hence the
    # interactive shell, and both re-launch themselves in Apple Terminal when
    # they are not already there -- the TCC grant for writing into ~/Library
    # follows the responsible process, so where a rebuild runs from decides
    # whether it works. NIX_REBUILD_HERE would skip that check and is exactly
    # what must not be set here.
    print("--Run nix-update | bash=/bin/zsh param1=-ic param2='nix-update' terminal=true")
    print("--Rebuild, no input bumps | bash=/bin/zsh param1=-ic param2='nix-build' terminal=true")

print("--Update pins | bash=/bin/sh param1=-c param2='cd ~/nix-config && nix run .#check-pins -- . --update' terminal=true")

# Second-hand listings, in the same item as everything else rather than a slot
# of its own. The parent row carries the count; the listings are one click deep
# because on a good day there are a dozen of them and they would otherwise push
# the whole menu off the screen.
def unpiped(text):
    """A stranger's text with its pipes swapped out: SwiftBar reads everything
    after the first | as the row's parameters."""
    return text.replace("|", "/")


if secondhand:
    failures = secondhand.get("failures", 0)
    label = f"Segunda mano {len(secondhand_items)}"
    if failures:
        label += f" ({failures} searches failed)"
    print(label)
    probe = os.path.expanduser("~/.config/swiftbar/lib/secondhand/probe.py")
    for item in secondhand_items:
        title = unpiped(item["title"].strip().capitalize())
        price = (f"{item['price']:.0f}€" if item.get("currency", "EUR") == "EUR"
                 else f"{item['price']:.0f} {item['currency']}")
        where = item.get("city") or ""
        # Spain is the default and goes unsaid; a seller anywhere else is
        # a longer, dearer shipment and says so.
        if item.get("country") and item["country"] != "ES":
            where = f"{where} ({item['country']})" if where else item["country"]
        if item.get("pickup"):
            where += ", a recoger"
        details = f"{price}, {where}" if where else price
        platform = PLATFORM_NAMES.get(item.get("platform"), item.get("platform", ""))
        print(f"--{title} — {details} · {platform} | href={quote_url(item['url'])}")
        if item.get("description"):
            print(f"----{unpiped(item['description'][:300])}")
        if item.get("id"):
            print(f"----Hide this listing | bash={sys.executable} param1={probe} param2=hide "
                  f"param3={item['id']} terminal=false refresh=true")
    if secondhand_items:
        print("-----")
    for note in secondhand.get("notes", []):
        print(f"--{unpiped(note)}")
    # One row per search would be a dozen; they sit a level down.
    if secondhand.get("searches"):
        print("--Buscar")
        for entry in secondhand["searches"]:
            platform = PLATFORM_NAMES.get(entry.get("platform"), entry.get("platform", ""))
            country = entry.get("country")
            suffix = f" ({country})" if country and country != "ES" else ""
            print(f"----{entry['keyword']} · {platform}{suffix} | href={quote_url(entry['url'])}")
    print(f"--Edit searches | bash=/usr/bin/open param1=-t "
          f"param2={os.path.expanduser('~/.config/swiftbar/secondhand-searches.json')} terminal=false")

if track:
    print("---")
    # The controls sit at top level rather than in a submenu: they are the one
    # thing here you actually want to click, and a submenu would put them a
    # hover further away.
    # Controls go through the Web API too. AppleScript would only reach a
    # running Spotify.app, and the point of librespot is not to have one.
    ctl = shutil.which("spotify-ctl") or "spotify-ctl"
    print(f"♫ {artist} — {track} | bash={ctl} param1=playpause terminal=false refresh=true")
    print(f"Play/Pause | bash={ctl} param1=playpause terminal=false refresh=true")
    print(f"Next | bash={ctl} param1=next terminal=false refresh=true")
    print(f"Previous | bash={ctl} param1=previous terminal=false refresh=true")

    # Where it plays. Transferring by NAME rather than id on purpose: librespot
    # gets a fresh device id every restart, and the name is stable, so a menu
    # item built now still works after the agent has bounced.
    devices = [ln.split("\t") for ln in env("SPOT_DEVICES", "").splitlines() if ln.strip()]
    if devices:
        print("Play on...")
        for parts in devices:
            name = parts[1] if len(parts) > 1 else "?"
            active = (len(parts) > 2 and parts[2] == "active")
            mark = "● " if active else "  "
            print(f"--{mark}{name} | bash={ctl} param1=use param2={name!r} "
                  f"terminal=false refresh=true")
    else:
        print(f"Play on Emacs | bash={ctl} param1=use param2=Emacs "
              f"terminal=false refresh=true")
