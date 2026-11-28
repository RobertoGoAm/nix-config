"""atlas-mode: atlas is a CI host until someone wants to play.

The mode is one file, $XDG_RUNTIME_DIR/atlas-ci/gaming: there while atlas is
gaming, absent while it runs CI; this daemon is the only writer. Each switch
also runs ~/.config/atlas-mode/hook, when it exists, with the new mode (gaming
or ci) and the reason: the runners, which live outside nix-config, hook in
there. It polls every two seconds, which is quick enough for a controller
switched on from the sofa and costs nothing next to a CI job.

Gaming starts when
  - an Xbox controller connects, which also opens Steam's Big Picture, or
  - a Steam game starts, however it was launched.
It ends, and CI resumes, when
  - the computer wakes from sleep,
  - Big Picture closes with no game running,
  - the last game closes and none starts again within GRACE seconds, or
  - a controller opened gaming and Big Picture never showed up.
A controller that stays connected doesn't start gaming again; switching it
off and on does.
"""

import os
import re
import subprocess
import sys
import time

POLL = 2
GRACE = int(os.environ.get("ATLAS_MODE_GRACE", "90"))
BIG_PICTURE_TIMEOUT = 60
# Microsoft's USB vendor ID, which Xbox controllers report over USB, the
# wireless adapter and Bluetooth alike. Only these count: the motherboard's
# RGB controller also registers as a joystick.
VENDORS = set(os.environ.get("ATLAS_MODE_VENDORS", "045e").split(","))
BIG_PICTURE = os.environ.get("ATLAS_MODE_BIG_PICTURE", "Steam Big Picture Mode")

runtime = os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
flag = os.path.join(runtime, "atlas-ci", "gaming")
config = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
hook = os.path.join(config, "atlas-mode", "hook")


def log(message):
    print(message, flush=True)


def notify(message):
    subprocess.run(
        ["notify-send", "--app-name=atlas", "--icon=input-gaming", "atlas", message],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )


def controller():
    """Whether a real (not virtual) Xbox controller is connected."""
    base = "/sys/class/input"
    for name in os.listdir(base):
        if not name.startswith("js"):
            continue
        path = os.path.realpath(os.path.join(base, name))
        if "/virtual/" in path:
            continue
        try:
            with open(os.path.join(base, name, "device", "id", "vendor")) as f:
                if f.read().strip().lower() in VENDORS:
                    return True
        except OSError:
            pass
    return False


GAME = re.compile(rb"SteamLaunch\x00AppId=\d+")


def game():
    """Whether a Steam game is running: Steam starts each under a reaper process."""
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                if GAME.search(f.read()):
                    return True
        except OSError:
            pass
    return False


def big_picture():
    """Whether Big Picture's window is open. Steam draws it through XWayland."""
    result = subprocess.run(
        ["xdotool", "search", "--name", f"^{re.escape(BIG_PICTURE)}$"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode == 0


def slept():
    """Seconds spent asleep since the last call: boot time counts them, monotonic time doesn't."""
    now = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
    gap = now - slept.last
    slept.last = now
    return gap


slept.last = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()


def run_hook(mode, why):
    if os.access(hook, os.X_OK):
        result = subprocess.run([hook, mode, why], check=False)
        if result.returncode != 0:
            log(f"hook exited {result.returncode} for {mode}")


def set_gaming(on, why):
    if on:
        os.makedirs(os.path.dirname(flag), exist_ok=True)
        open(flag, "w").close()
        log(f"gaming: {why}")
        notify(f"Gaming: {why}.")
        run_hook("gaming", why)
    else:
        try:
            os.remove(flag)
        except FileNotFoundError:
            pass
        log(f"ci: {why}")
        notify(f"Back to CI: {why}.")
        run_hook("ci", why)


def main():
    # A restart starts in CI mode, so a crash never leaves the runners paused.
    set_gaming(False, "atlas-mode started")
    gaming = False
    had_pad, had_game = controller(), game()
    since = seen_picture = played = ended = None

    while True:
        time.sleep(POLL)
        pad, playing, picture = controller(), game(), big_picture()
        now = time.monotonic()

        if gaming:
            if slept() > 5:
                gaming = False
                set_gaming(False, "woke from sleep")
            else:
                if picture:
                    seen_picture = True
                if playing:
                    played, ended = True, None
                elif played and ended is None:
                    ended = now

                if played and ended is not None and now - ended >= GRACE:
                    gaming = False
                    set_gaming(False, "the game closed")
                elif seen_picture and not picture and not playing:
                    gaming = False
                    set_gaming(False, "Big Picture closed")
                elif not seen_picture and not played and now - since >= BIG_PICTURE_TIMEOUT:
                    gaming = False
                    set_gaming(False, "Big Picture didn't open")
        else:
            slept()
            if pad and not had_pad:
                gaming = True
                since, seen_picture, played, ended = now, picture, False, None
                set_gaming(True, "controller connected")
                if not picture:
                    subprocess.Popen(
                        ["steam", "steam://open/bigpicture"],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        start_new_session=True,
                    )
            elif playing and not had_game:
                gaming = True
                since, seen_picture, played, ended = now, picture, True, None
                set_gaming(True, "a game started")

        had_pad, had_game = pad, playing


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
