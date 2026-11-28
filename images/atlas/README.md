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

**1. Install stock Bazzite.** From [bazzite.gg](https://bazzite.gg), pick the developer edition
(`bazzite-dx`) with KDE for AMD graphics, flash it to a USB stick, and install it.
- Name the user `robertogoam`. home-manager expects that name and `/home/robertogoam`.
- If Secure Boot is on, enroll Bazzite's key when asked (password `universalblue`).

**2. Switch to the atlas image.** In Konsole, or over SSH once it's on:

```bash
git clone https://github.com/RobertoGoAm/nix-config ~/nix-config
cd ~/nix-config/images/atlas
just switch          # builds on top of the newest Bazzite, about 10 minutes
systemctl reboot
```

**3. Run the one-time setup**, then reboot again:

```bash
atlas-setup          # hostname, docker group, linger, Docker and SSH at boot, full-speed CPU,
                     # Tailscale without its DNS, Sunshine
systemctl reboot
```

**4. Install Nix and home-manager.** First copy the private layer from vulcan, so the first
switch includes the runners:

```bash
# on vulcan
ssh robertogoam@atlas.local mkdir -p .config/nix-secrets
scp -r ~/.config/nix-secrets/atlas-services robertogoam@atlas.local:.config/nix-secrets/
```

Then on atlas:

```bash
cd ~/nix-config && ./bootstrap.sh atlas
```

This logs in to Bitwarden for the age key and `secrets.yaml`, installs Nix in the installer's
ostree mode, and switches home-manager.

## Check it works

```bash
nix --version                                 # also after a reboot: the store must persist
docker run --rm hello-world                   # Docker, without sudo
systemctl --user status atlas-mode           # active
```

The runners themselves are set up from singularity (`make runners-up`), with the App key in
`~/.config/singularity/runners`.

## CI, gaming, or AI

atlas runs CI unless something needs it more. `atlas-mode`, a user service from the
home-manager layer, decides, keeps the mode in `$XDG_RUNTIME_DIR/atlas-mode/mode`, and runs
`~/.config/atlas-mode/hook <mode> <reason>` at each switch, which is where singularity's runners
hook in:

- **ci**, the default. AI work usually runs alongside the runners.
- **gaming** starts when an Xbox controller connects, which also opens Big Picture, or when a
  Steam game starts. CI comes back when Big Picture closes with no game running, when the game
  closes and no other starts within 90 seconds, or when atlas wakes from sleep. KDE never sleeps
  on its own.
- **ai** is asked for, for work that wants all of atlas: fine-tuning, image or video generation.
  It waits for CI's running jobs to finish (the hook returns once they have), and nothing
  automatic interrupts it, a controller included.

```bash
atlas-mode ai -- python train.py    # wait for CI to drain, run it, then back to CI
atlas-mode ai                       # hold ai until...
atlas-mode ci                       # ...this
atlas-mode gaming                   # as if a controller had connected
atlas-mode status
journalctl --user -u atlas-mode -f  # each switch, and why
```

The mode also shows in KDE's panel, a letter on a colour (C blue, G green, A amber while CI
drains and purple once AI has atlas), with the reason in its tooltip and a menu that switches it.

The V-Cache CCD is CPUs 0-7 and 16-23, so whatever keeps running while a game does belongs on
8-15 and 24-31.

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
