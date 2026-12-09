"""atlas-mode: atlas runs CI or the agents, unless someone plays a game or needs it for AI.

Four modes:
  ci      the default: the runners have the machine, and AI work runs beside them.
  agents  the agents' task sessions have the machine, and CI is paused: its running
          jobs finish and no new ones start.
  gaming  an Xbox controller connected or a Steam game started.
  ai      asked for, for work that wants every core and all the memory: fine-tuning,
          image or video generation. CI's running jobs finish first.

  atlas-mode ai -- CMD...  wait for CI to make room, run CMD, then hand back
  atlas-mode ai            hold ai mode until `atlas-mode ci` or `atlas-mode agents`
  atlas-mode gaming        open Big Picture and game, as a controller would
  atlas-mode ci            CI from now on: drop every hold and stop gaming
  atlas-mode agents        the agents from now on, with CI paused: the same, for them
  atlas-mode status        the mode, who holds ai, and the mode atlas comes back to
  atlas-mode daemon        the user service
  atlas-mode tray          the icon in KDE's panel, which shows the mode and switches it

ci and agents are the modes atlas comes back to: gaming, ai, a restart of the
daemon and a reboot all end in whichever of the two was chosen last, kept in
$XDG_STATE_HOME/atlas-mode/base.

The daemon is the only one that decides. It keeps the mode in
$XDG_RUNTIME_DIR/atlas-mode/mode and the reason beside it in why, takes
`gaming`, `ci` and `agents` from the request file there, and at each switch runs
~/.config/atlas-mode/hook with the new mode and the reason; home-manager's hook
runs each CI project's own, from hooks.d beside it. It waits for the hook only on
the way into ai: the mode reads draining until the hook exits, so the hook should
return once CI's jobs have finished. One that exits non-zero there couldn't pause CI, so
the mode stays draining and the hook runs again a minute later. Other hooks run
without being waited for, and a switch stops a hook still running from the one
before.

Gaming starts when an Xbox controller connects, which also opens Big Picture,
or when a Steam game starts. It ends, in CI or the agents, when atlas wakes from
sleep, when Big Picture closes with no game running, when the last game closes
and none starts within GRACE seconds, or when a controller opened gaming and Big
Picture never showed up. A controller that stays connected doesn't start gaming again;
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
RETRY = 60  # seconds between tries of a hook that couldn't pause CI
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
why_file = os.path.join(state, "why")
request_file = os.path.join(state, "request")
holds = os.path.join(state, "ai")
config = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
hook = os.path.join(config, "atlas-mode", "hook")
# The mode atlas comes back to outlives a reboot: atlas-guard reboots on its
# own, and CI coming back behind a pause would be a surprise.
base_file = os.path.join(
    os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state")), "atlas-mode", "base"
)
BASES = ("ci", "agents")
NOTICE = {"ci": "Back to CI", "agents": "The agents, with CI paused", "gaming": "Gaming"}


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
    """Whether a real Xbox controller is connected, by USB, adapter or Bluetooth.

    Emulated pads (Steam Input's, made through uinput) live under
    /sys/devices/virtual/input and are skipped. A Bluetooth pad lives under
    /sys/devices/virtual/misc/uhid, as the kernel reaches it through uhid, and counts.
    """
    base = "/sys/class/input"
    for name in os.listdir(base):
        if not name.startswith("js"):
            continue
        if "/devices/virtual/input/" in os.path.realpath(os.path.join(base, name)):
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
    """Whether Big Picture's window is open. Steam draws it through XWayland.

    It's looked for in xwininfo's list of every window: xdotool's name search
    misses this one window although X reports its name.
    """
    try:
        tree = subprocess.run(
            ["xwininfo", "-root", "-tree"],
            capture_output=True, text=True, check=False, timeout=10, env=session_env(),
        ).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    return f'"{BIG_PICTURE}": (' in tree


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


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(text + "\n")
    os.replace(tmp, path)


def write_mode(mode):
    write(mode_file, mode)


def read_base():
    """ci or agents: the mode gaming, ai and a reboot come back to."""
    try:
        with open(base_file) as f:
            return "agents" if f.read().strip() == "agents" else "ci"
    except FileNotFoundError:
        return "ci"


def read_why():
    try:
        with open(why_file) as f:
            return f.read().strip()
    except FileNotFoundError:
        return ""


def take_request():
    try:
        with open(request_file) as f:
            wanted = f.read().strip()
        os.remove(request_file)
        return wanted
    except FileNotFoundError:
        return None


class Hook:
    """At most one hook running at a time; a new switch stops the old one."""

    def __init__(self):
        self.proc = None
        self.reported = False

    def run(self, mode, why):
        self.stop()
        if os.access(hook, os.X_OK):
            self.proc = subprocess.Popen([hook, mode, why], start_new_session=True)
            self.reported = False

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
        if code is not None and code != 0 and not self.reported:
            self.reported = True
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
        write(why_file, why)
        if mode == "ai":
            write_mode("draining")
            notify(f"AI: {why}. Waiting for CI's running jobs to finish.")
        else:
            write_mode(mode)
            notify(NOTICE[mode] + f": {why}.")
        hooks.run(mode, why)

    def stop(*_):
        hooks.stop()
        try:
            os.remove(mode_file)
        except FileNotFoundError:
            pass
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)

    # A restart starts over in the mode atlas comes back to, or in ai if it's
    # still held, so a crash never leaves the runners paused for a game that
    # ended.
    slept.last = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
    mode = "ai" if ai_holders() else read_base()
    switch(mode, "atlas-mode started")
    had_pad, had_game = controller(), game()
    since = seen_picture = played = ended = retry = None

    while True:
        time.sleep(POLL)
        asleep = slept() > 5
        held = ai_holders()
        wanted = take_request()
        base = read_base()
        pad, playing = controller(), game()
        looking = mode == "gaming" or (pad and not had_pad) or wanted == "gaming"
        picture = big_picture() if looking else False
        now = time.monotonic()
        if mode != "ai":
            retry = None

        if mode == "ai":
            if wanted == "gaming":
                notify("AI holds atlas: `atlas-mode ci` or `atlas-mode agents` first.")
            if not held:
                mode = base
                switch(mode, "AI work finished")
            elif read_mode() == "draining":
                code = hooks.finished()
                if code == 0:
                    write_mode("ai")
                    log("ai: CI has made room")
                    notify("AI: CI's jobs are done; atlas is yours.")
                elif code is not None and retry is None:
                    # The hook couldn't pause CI, so jobs may still be running
                    # or arriving: keep waiting, and try again in a minute.
                    retry = now + RETRY
                    why = "CI can't be paused yet (no hook in hooks.d pauses its runners)"
                    if read_why() != why:
                        write(why_file, why)
                        notify(f"AI, still waiting: {why}.")
                elif retry is not None and now >= retry:
                    retry = None
                    hooks.run("ai", read_why())
        elif held:
            mode = "ai"
            switch(mode, "asked for")
        elif mode == "gaming" and wanted in BASES:
            mode = wanted
            switch(mode, "asked for")
        elif mode == "gaming":
            if picture:
                seen_picture = True
            if playing:
                played, ended = True, None
            elif played and ended is None:
                ended = now

            if asleep:
                mode = base
                switch(mode, "woke from sleep")
            elif played and ended is not None and now - ended >= GRACE:
                mode = base
                switch(mode, "the game closed")
            elif seen_picture and not picture and not playing:
                mode = base
                switch(mode, "Big Picture closed")
            elif not seen_picture and not played and now - since >= BIG_PICTURE_TIMEOUT:
                mode = base
                switch(mode, "Big Picture didn't open")
        elif wanted in BASES and wanted != mode:
            mode = wanted
            switch(mode, "asked for")
        elif (pad and not had_pad) or wanted == "gaming":
            mode = "gaming"
            since, seen_picture, played, ended = now, picture, False, None
            switch(mode, "asked for" if wanted == "gaming" else "controller connected")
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


LOOK = {
    "ci": ("C", "#3b82f6", "CI", "the runners have atlas"),
    "agents": ("A", "#14b8a6", "Agents", "the agents have atlas; CI is paused"),
    "gaming": ("G", "#22c55e", "Gaming", "the game has atlas"),
    "draining": ("A", "#f59e0b", "AI, waiting", "CI's running jobs are finishing"),
    "ai": ("A", "#a855f7", "AI", "AI work has atlas"),
    "off": ("?", "#6b7280", "atlas-mode is off", "systemctl --user start atlas-mode"),
}


def tray():
    """A panel icon that shows the mode, a letter on its colour, and switches it from its menu."""
    from PyQt6.QtCore import QRectF, Qt, QTimer
    from PyQt6.QtGui import QAction, QActionGroup, QColor, QFont, QIcon, QPainter, QPixmap
    from PyQt6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

    app = QApplication(sys.argv[:1])
    app.setQuitOnLastWindowClosed(False)

    def icon(letter, colour):
        pixmap = QPixmap(64, 64)
        pixmap.fill(Qt.GlobalColor.transparent)
        p = QPainter(pixmap)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setBrush(QColor(colour))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawEllipse(2, 2, 60, 60)
        p.setPen(QColor("white"))
        p.setFont(QFont("sans-serif", 30, QFont.Weight.Bold))
        p.drawText(QRectF(0, 0, 64, 64), Qt.AlignmentFlag.AlignCenter, letter)
        p.end()
        return QIcon(pixmap)

    icons = {mode: icon(letter, colour) for mode, (letter, colour, _, _) in LOOK.items()}
    tray_icon = QSystemTrayIcon(icons["ci"])
    menu = QMenu()
    status = menu.addAction("")
    status.setEnabled(False)
    menu.addSeparator()
    group = QActionGroup(menu)
    choices = {}
    for mode, label in (
        ("ci", "CI"),
        ("agents", "Agents: CI paused"),
        ("gaming", "Gaming: open Big Picture"),
        ("ai", "AI: all of atlas"),
    ):
        action = QAction(label, menu, checkable=True)
        group.addAction(action)
        menu.addAction(action)
        choices[mode] = action

    def choose(mode):
        if mode == "ai":
            hold("manual")
        else:
            main([mode])
        refresh()

    for mode, action in choices.items():
        action.triggered.connect(lambda _=False, mode=mode: choose(mode))
    tray_icon.setContextMenu(menu)
    tray_icon.activated.connect(
        lambda reason: menu.popup(tray_icon.geometry().center())
        if reason == QSystemTrayIcon.ActivationReason.Trigger else None
    )

    def refresh():
        mode = read_mode() if os.path.exists(mode_file) else "off"
        _, _, title, detail = LOOK[mode]
        why = read_why()
        held = ai_holders()
        text = title + (f": {why}" if why and mode != "off" else "")
        if mode in ("ai", "draining") and held:
            text += f" (held by {', '.join('you' if h == 'manual' else 'pid ' + h for h in held)})"
        tray_icon.setIcon(icons[mode])
        tray_icon.setToolTip(f"atlas: {text}\n{detail}")
        status.setText(text)
        if mode != "off":
            choices["ai" if mode == "draining" else mode].setChecked(True)

    timer = QTimer()
    timer.timeout.connect(refresh)
    timer.start(1000)
    refresh()
    tray_icon.show()
    signal.signal(signal.SIGTERM, lambda *_: app.quit())
    signal.signal(signal.SIGINT, lambda *_: app.quit())
    sys.exit(app.exec())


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
    elif argv == ["gaming"]:
        write(request_file, "gaming")
    elif len(argv) == 1 and argv[0] in BASES:
        for name in ai_holders():
            release(name)
        write(base_file, argv[0])
        write(request_file, argv[0])
    elif argv == ["tray"]:
        tray()
    elif argv in ([], ["status"]):
        mode, held, base = read_mode(), ai_holders(), read_base()
        print(
            mode
            + (f" (ai held by {', '.join(held)})" if held else "")
            + (f", then {base}" if mode not in BASES else "")
        )
    else:
        print(__doc__.split("\n\n")[2], file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(130)
