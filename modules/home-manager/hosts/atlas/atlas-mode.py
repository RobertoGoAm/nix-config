"""atlas-mode: atlas runs CI unless someone plays a game or needs it for AI.

Three modes:
  ci      the default: the runners have the machine, and AI work runs beside them.
  gaming  an Xbox controller connected or a Steam game started.
  ai      asked for, for work that wants every core and all the memory: fine-tuning,
          image or video generation. CI's running jobs finish first.

  atlas-mode ai -- CMD...  wait for CI to make room, run CMD, then hand back to CI
  atlas-mode ai            hold ai mode until `atlas-mode ci`
  atlas-mode ci            drop every hold
  atlas-mode status        the mode, and who holds ai
  atlas-mode daemon        the user service

The daemon is the only one that decides. It keeps the mode in
$XDG_RUNTIME_DIR/atlas-mode/mode, and at each switch runs
~/.config/atlas-mode/hook with the new mode and the reason. The runners live
outside nix-config and hook in there. It waits for the hook only on the way into
ai: the mode reads draining until the hook exits, so the hook should return once
CI's jobs have finished. Other hooks run without being waited for, and a switch
stops a hook still running from the one before.

Gaming starts when an Xbox controller connects, which also opens Big Picture,
or when a Steam game starts. CI resumes when atlas wakes from sleep, when Big
Picture closes with no game running, when the last game closes and none starts
within GRACE seconds, or when a controller opened gaming and Big Picture never
showed up. A controller that stays connected doesn't start gaming again;
switching it off and on does. Nothing automatic interrupts ai: it was asked for.

The daemon polls every two seconds, which is quick enough for a controller
switched on from the sofa and costs nothing next to a CI job.
"""

import os
import re
import signal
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
state = os.path.join(runtime, "atlas-mode")
mode_file = os.path.join(state, "mode")
holds = os.path.join(state, "ai")
config = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
hook = os.path.join(config, "atlas-mode", "hook")


def log(message):
    print(message, flush=True)


# The graphical session's variables, which the user manager learns only once
# KDE starts: the daemon starts at boot, before anyone logs in.
session = {"at": -1e9, "env": dict(os.environ)}


def session_env():
    if time.monotonic() - session["at"] > 10:
        session["at"] = time.monotonic()
        out = subprocess.run(
            ["systemctl", "--user", "show-environment"],
            capture_output=True, text=True, check=False,
        ).stdout
        env = dict(os.environ)
        for line in out.splitlines():
            key, _, value = line.partition("=")
            if key in ("DISPLAY", "WAYLAND_DISPLAY", "XAUTHORITY", "DBUS_SESSION_BUS_ADDRESS"):
                env[key] = value
        session["env"] = env
    return session["env"]


def quietly(argv, wait=True):
    kwargs = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=session_env())
    if not wait:
        return subprocess.Popen(argv, start_new_session=True, **kwargs)
    try:
        return subprocess.run(argv, check=False, timeout=10, **kwargs).returncode
    except (OSError, subprocess.TimeoutExpired):
        return 1


def notify(message):
    quietly(["notify-send", "--app-name=atlas", "--icon=computer", "atlas", message])


def controller():
    """Whether a real (not virtual) Xbox controller is connected."""
    base = "/sys/class/input"
    for name in os.listdir(base):
        if not name.startswith("js"):
            continue
        if "/virtual/" in os.path.realpath(os.path.join(base, name)):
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
    return quietly(["xdotool", "search", "--name", f"^{re.escape(BIG_PICTURE)}$"]) == 0


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def ai_holders():
    """Who holds ai mode: `manual`, or the pids of commands run through it. Dead pids are dropped."""
    try:
        names = os.listdir(holds)
    except FileNotFoundError:
        return []
    held = []
    for name in names:
        if name == "manual" or (name.isdigit() and alive(int(name))):
            held.append(name)
        else:
            try:
                os.remove(os.path.join(holds, name))
            except FileNotFoundError:
                pass
    return held


def read_mode():
    try:
        with open(mode_file) as f:
            return f.read().strip() or "ci"
    except FileNotFoundError:
        return "ci"


def write_mode(mode):
    os.makedirs(state, exist_ok=True)
    tmp = mode_file + ".tmp"
    with open(tmp, "w") as f:
        f.write(mode + "\n")
    os.replace(tmp, mode_file)


class Hook:
    """At most one hook running at a time; a new switch stops the old one."""

    def __init__(self):
        self.proc = None

    def run(self, mode, why):
        self.stop()
        if os.access(hook, os.X_OK):
            self.proc = subprocess.Popen([hook, mode, why], start_new_session=True)

    def stop(self):
        if self.proc and self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGTERM)
            try:
                self.proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(self.proc.pid, signal.SIGKILL)
        self.proc = None

    def finished(self):
        """None while running; else its exit status (0 when there was no hook)."""
        if self.proc is None:
            return 0
        code = self.proc.poll()
        if code is not None and code != 0:
            log(f"hook exited {code}")
        return code


def slept():
    """Seconds spent asleep since the last call: boot time counts them, monotonic time doesn't."""
    now = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
    gap = now - slept.last
    slept.last = now
    return gap


slept.last = 0.0


def daemon():
    hooks = Hook()

    def switch(mode, why):
        log(f"{mode}: {why}")
        if mode == "ai":
            write_mode("draining")
            notify(f"AI: {why}. Waiting for CI's running jobs to finish.")
        else:
            write_mode(mode)
            notify({"ci": "Back to CI", "gaming": "Gaming"}[mode] + f": {why}.")
        hooks.run(mode, why)

    def stop(*_):
        hooks.stop()
        try:
            os.remove(mode_file)
        except FileNotFoundError:
            pass
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)

    # A restart starts over in CI mode, or in ai if it's still held, so a
    # crash never leaves the runners paused for a game that ended.
    slept.last = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
    mode = "ai" if ai_holders() else "ci"
    switch(mode, "atlas-mode started")
    had_pad, had_game = controller(), game()
    since = seen_picture = played = ended = None

    while True:
        time.sleep(POLL)
        asleep = slept() > 5
        held = ai_holders()
        pad, playing = controller(), game()
        picture = big_picture() if mode == "gaming" or (pad and not had_pad) else False
        now = time.monotonic()

        if mode == "ai":
            if not held:
                mode = "ci"
                switch(mode, "AI work finished")
            elif read_mode() == "draining" and hooks.finished() is not None:
                write_mode("ai")
                log("ai: CI has made room")
                notify("AI: CI's jobs are done; atlas is yours.")
        elif held:
            mode = "ai"
            switch(mode, "asked for")
        elif mode == "gaming":
            if picture:
                seen_picture = True
            if playing:
                played, ended = True, None
            elif played and ended is None:
                ended = now

            if asleep:
                mode = "ci"
                switch(mode, "woke from sleep")
            elif played and ended is not None and now - ended >= GRACE:
                mode = "ci"
                switch(mode, "the game closed")
            elif seen_picture and not picture and not playing:
                mode = "ci"
                switch(mode, "Big Picture closed")
            elif not seen_picture and not played and now - since >= BIG_PICTURE_TIMEOUT:
                mode = "ci"
                switch(mode, "Big Picture didn't open")
        elif pad and not had_pad:
            mode = "gaming"
            since, seen_picture, played, ended = now, picture, False, None
            switch(mode, "controller connected")
            if not picture:
                quietly(["steam", "steam://open/bigpicture"], wait=False)
        elif playing and not had_game:
            mode = "gaming"
            since, seen_picture, played, ended = now, picture, True, None
            switch(mode, "a game started")

        had_pad, had_game = pad, playing


def hold(name):
    os.makedirs(holds, exist_ok=True)
    open(os.path.join(holds, name), "w").close()


def release(name):
    try:
        os.remove(os.path.join(holds, name))
    except FileNotFoundError:
        pass


def wait_for_ai():
    told = False
    if not os.path.exists(mode_file):
        print("atlas-mode: the daemon isn't running: systemctl --user start atlas-mode", file=sys.stderr)
    while read_mode() != "ai":
        if not told and read_mode() == "draining":
            print("atlas-mode: waiting for CI's running jobs to finish", file=sys.stderr)
            told = True
        time.sleep(1)


def main(argv):
    if argv[:1] == ["daemon"]:
        daemon()
    elif argv[:1] == ["ai"] and len(argv) == 1:
        hold("manual")
        wait_for_ai()
        print("atlas-mode: ai until `atlas-mode ci`", file=sys.stderr)
    elif argv[:2] == ["ai", "--"] and len(argv) > 2:
        me = str(os.getpid())
        hold(me)
        try:
            wait_for_ai()
            return subprocess.run(argv[2:], check=False).returncode
        except KeyboardInterrupt:
            return 130
        finally:
            release(me)
    elif argv == ["ci"]:
        for name in ai_holders():
            release(name)
    elif argv in ([], ["status"]):
        held = ai_holders()
        print(read_mode() + (f" (ai held by {', '.join(held)})" if held else ""))
    else:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(130)
