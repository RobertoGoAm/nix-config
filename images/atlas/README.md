# atlas

The CI and gaming desktop: Ryzen 9 9950X3D, 32 GB, and later a graphics card (a Radeon AI PRO
R9700 or an RTX 3090). It runs [Bazzite](https://bazzite.gg)'s developer edition, the KDE desktop
with Docker in, and is a CI host until someone wants to play: an Xbox controller switched on
opens Steam's Big Picture and hands it the machine. Three layers sit on top of Bazzite:

| Layer | Where | What it adds |
|---|---|---|
| Image | this directory | `/nix` mount point, Docker at boot, SSH by key only, `atlas-setup` |
| User | `modules/home-manager/hosts/atlas` | the shell and tools, and `atlas-mode`, through standalone home-manager |
| Runners | singularity's `infra/ci/runners` | singularity's CI runners, its own compose stack (`make runners-up`) |

Steam, the graphics drivers and the desktop stay Bazzite's, and Nix doesn't touch them.

## Install

**At atlas's console**, once:

1. From [bazzite.gg](https://bazzite.gg), install the developer edition (`bazzite-dx`) with KDE
   for AMD graphics. Name the user `robertogoam`; home-manager expects it.
2. Enroll Bazzite's Secure Boot key when asked (password `universalblue`).
3. Turn SSH on: `sudo systemctl enable --now sshd`.

**Then from the Mac**, one command does the rest, and is safe to run again at any time to bring
atlas back in line:

```bash
images/atlas/provision.sh                  # the `atlas` SSH alias; or pass an address
```

It confirms atlas's host key on first contact and restores the saved one, installs the Mac's key
and passwordless sudo, builds and boots the atlas image, logs in to Tailscale with a single-use
`tag:ci` auth key you paste (kept nowhere), runs `atlas-setup`, hands atlas its own secrets,
installs Nix and home-manager, sets up keyd (Colemak and the nav and symbol layers, as Karabiner
does on the Macs), and turns Sunshine on with its saved settings and paired clients.
It asks before every reboot; if the TPM doesn't unlock the disk, type the passphrase at atlas.
It never touches vulcan.

**Secrets stay scoped.** CI jobs on atlas run privileged, so atlas never gets the Macs' age key
or `secrets.yaml`. It has its own key (`~/.config/nix-secrets/atlas/age.txt` on the Macs), which
opens only `atlas-secrets.yaml`: the runners' GitHub App key and the repository's read-only
deploy key, which home-manager writes to `~/.config/singularity/runners` (600). As one of
singularity's agent hosts it also holds a Claude Code login and a GitHub token for the agents'
pushes, both signed in by hand; a token scoped to singularity alone keeps what a CI job could
read down to that one repository.

**Save what can't be rebuilt** after pairing a new Moonlight client, then push nix-secrets to
Bitwarden:

```bash
images/atlas/provision.sh backup           # SSH host keys and Sunshine, encrypted to the Macs' keys
```

**By hand after a reinstall:** log in to Steam, pair the Xbox controller, and let singularity
clone itself to `~/singularity` and start its runners (`make runners-up`).

## Check it works

```bash
nix --version                                 # also after a reboot: the store must persist
docker run --rm hello-world                   # Docker, without sudo
systemctl --user status atlas-mode           # active
```

The runners themselves are set up from singularity (`make runners-up`), with the App key in
`~/.config/singularity/runners`.

## CI, agents, gaming, or AI

atlas runs CI unless something needs it more. `atlas-mode`, a user service from the
home-manager layer, decides, keeps the mode in `$XDG_RUNTIME_DIR/atlas-mode/mode`, and runs
`~/.config/atlas-mode/hook <mode> <reason>` at each switch, which is where singularity's runners
hook in:

- **ci**, the default. AI work usually runs alongside the runners.
- **agents** is asked for, when there is more for the agents to do than for CI: CI pauses (its
  running jobs finish and no new ones start) and the task sessions singularity's planning session
  dispatches here have the machine.
- **gaming** starts when an Xbox controller connects, which also opens Big Picture, or when a
  Steam game starts. It ends when Big Picture closes with no game running, when the game closes
  and no other starts within 90 seconds, or when atlas wakes from sleep. KDE never sleeps on its
  own.
- **ai** is asked for, for work that wants all of atlas: fine-tuning, image or video generation.
  It waits for CI's running jobs to finish (the hook returns once they have), and nothing
  automatic interrupts it, a controller included.

ci and agents are the modes atlas comes back to. Gaming and ai end in whichever of the two was
chosen last, and so does a reboot, as the choice is kept in `~/.local/state/atlas-mode/base`:
CI stays paused until `atlas-mode ci`.

```bash
atlas-mode agents                   # the agents from now on, CI paused, reboots included
atlas-mode ci                       # CI from now on
atlas-mode ai -- python train.py    # wait for CI to drain, run it, then back
atlas-mode ai                       # hold ai until `atlas-mode ci` or `atlas-mode agents`
atlas-mode gaming                   # as if a controller had connected
atlas-mode status                   # the mode, and the one it comes back to
journalctl --user -u atlas-mode -f  # each switch, and why
```

The mode also shows in KDE's panel, a letter on a colour (C blue, A teal for the agents, G
green, A amber while CI drains and purple once AI has atlas), with the reason in its tooltip and a
menu that switches it.

The V-Cache CCD is CPUs 0-7 and 16-23, so whatever keeps running while a game does belongs on
8-15 and 24-31.

## Monitoring

atlas is watched from argos, the observability VPS (nix-config's `modules/nixos/argos`), so its
history and its alerts survive atlas itself. Three services do it, all in the image:

- `otel-agent.service`: the OpenTelemetry Collector (the project's release, pinned in `build.sh`),
  with `/etc/otel-agent/config.yaml`. Every 30 seconds it sends the host's CPU, load, memory,
  paging, processes, disks, `/var`'s fullness (where Docker keeps the runners' caches) and network
  to argos over the tailnet, with the temperatures; and it ships the audit log and osquery's
  results as logs.
- `atlas-temps.service`: node exporter with only its sensor collector, on 127.0.0.1:9101, for the
  temperatures the Collector can't read.
- `osqueryd.service`: osquery (`/etc/osquery`), which logs what changed in logins, listening
  ports, failed units, SSH keys, crontabs, kernel modules, users and setuid programs.

The audit rules for watched files come from the private side of the configuration. argos alerts on
Telegram, through the same bot as before:
- atlas silent for 5 minutes;
- a filesystem above 85%, memory above 95% for 15 minutes, load above 2.5 times the cores for 30;
- the CPU averaging more than 90 °C for 5 minutes (the 9950X3D's limit is 95 °C);
- a systemd unit that failed;
- a watched file read.

The dashboards are on argos's Grafana, `argos: hosts` among them.

## Recovering on its own

A stopgap while the RAM is suspect (btrfs caught bit flips at write time twice, and a hang in
btrfs writeback needed a hard reset): atlas restarts itself rather than limping or freezing.

- **Frozen kernel:** systemd pets the board's watchdog (sp5100_tco, `RuntimeWatchdogSec=60s`,
  `system.conf.d/50-atlas-watchdog.conf`), so the board resets it within about a minute.
- **Panic:** `kernel.panic=10` and `kernel.panic_on_oops=1` (`sysctl.d/60-atlas-panic.conf`);
  a panic reboots after 10 seconds, and its last lines survive in EFI pstore (the boot argument in
  `bootc/kargs.d/50-atlas-pstore.toml`). The kernel is built without the hung-task detector, so
  there is no hung-task panic; a stall shows as I/O pressure, which atlas-guard watches.
- **atlas-guard** (`/usr/bin/atlas-guard`, `atlas-guard.service`, root) follows the kernel's
  messages and reboots on purpose on:
  - btrfs forced read-only or reporting corruption;
  - an Oops, `BUG:`, a general protection fault or a KFENCE report that didn't panic;
  - a hung-task warning;
  - IO pressure (`full` avg60) above 50 for 3 minutes.

  First it sends the Telegram alert, then it saves the last 200 kernel lines to
  `/boot/atlas-guard/`, then it syncs, remounts and reboots through sysrq. It makes no more than 3
  automatic reboots in 6 hours, watchdog and panic reboots included. Past that it alerts and leaves
  atlas as it is, for a person. Back up after any automatic reboot, it says on Telegram what
  caused it.

`atlas-guard status` shows the count. `sudo atlas-guard test <trigger>` is a dry run: the alert
goes out, marked as one, with the reboot count and what atlas-guard would do, and nothing reboots
or is counted.
- `readonly`, `oops`, `gpf`, `kfence` and `hung` inject a kernel line that the running service
  handles.
- `io-pressure` runs the pressure check on three simulated readings above 50.
- `limit` shows the decision with 3 recent reboots on record (it would hold).

To turn a part off:
- the guard: `sudo systemctl disable --now atlas-guard`;
- the watchdog: a drop-in in `/etc/systemd/system.conf.d/` with `RuntimeWatchdogSec=off`, then
  `sudo systemctl daemon-reexec`;
- the panics: an `/etc/sysctl.d/` file setting the keys to 0, then `sudo sysctl --system`.

## Waking it, and power-cycling it

Nothing above helps when the watchdog itself is stuck: on 2026-12-09 atlas froze at 06:06 and
stayed frozen until someone was at it, twelve hours later. A smart plug is the way back from
that, and Wake-on-LAN for when atlas is off.

**A frozen atlas:** cut the plug's power for ten seconds and restore it. The board then starts
atlas by itself, once its firmware is set to (below). btrfs takes a power cut as it takes a
crash; atlas-guard counts the boot as `unclean`.

**An atlas that is off:** a magic packet wakes it. The image sets every wired connection to wake
on one (`/etc/NetworkManager/conf.d/50-atlas-wake-on-lan.conf`). atlas sits on its own VLAN, so
a packet sent from the Macs or vulcan never reaches it; OPNsense sends it, from Services → Wake on
LAN (the `os-wol` plugin), on atlas's VLAN interface, to the MAC address
`cat /sys/class/net/enp5s0/address` prints. From a Mac, `wol atlas` asks OPNsense to send it,
through the plugin's API (see `modules/macos/services/wol`). A frozen atlas ignores a magic packet: that is the
plug's job.

**In the firmware** (ASRock B850M Pro-A, F2 at boot), once:
- Advanced → ACPI Configuration → **PCIE Devices Power On**: Enabled, for Wake-on-LAN;
- Advanced → ACPI Configuration → **Deep Sleep**: Disabled, or the network card has no power
  while atlas is off;
- **Restore On AC/Power Loss**: Power On (under Advanced, in Chipset or Onboard Devices
  Configuration), for the plug.

## When the graphics card arrives

A Radeon (the R9700) needs nothing: the AMD image already drives it, and containers reach it
through `/dev/kfd` and `/dev/dri`. An NVIDIA card needs the NVIDIA image:

```bash
cd ~/nix-config/images/atlas
just switch nvidia
systemctl reboot

nvidia-smi                                       # the driver sees the card
docker run --rm --gpus all ubuntu nvidia-smi     # containers see it too
```

## Updates and rollback

The image is built on this machine, so Bazzite's own updates arrive only when it's rebuilt.

| Command | Does |
|---|---|
| `just update` | rebuild on the newest Bazzite and stage it; reboot to use it |
| `just update nvidia` | the same, on the NVIDIA base |
| `just rollback` | stage the image booted before; reboot to use it |
| `just status` | show the booted and staged images |

## If the Nix install fails

This is the least proven step. Nix on Bazzite isn't supported upstream, and the `/nix` mount
point in the image is the workaround [hotnix](https://github.com/yohe-am/hotnix) uses.

If the installer still fails, use the "transient root" approach from
[this guide](https://dylanmtaylor.pages.dev/posts/2026-04-29-running-nix-package-manager-on-universal-blue-atomic-images):

```bash
sudo rpm-ostree kargs --append='root.transient=true'
sudo mkdir -p /etc/ostree
printf '[composefs]\nenabled = yes\n\n[root]\ntransient = true\n' | sudo tee /etc/ostree/prepare-root.conf
sudo rpm-ostree initramfs --enable --arg=-I --arg=/etc/ostree/prepare-root.conf
systemctl reboot
```

Then run `./bootstrap.sh atlas` again.
