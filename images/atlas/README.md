# atlas

The gaming and CI desktop: Ryzen 9 9950X3D, 32 GB, and later a used RTX 3090. It runs
[Bazzite](https://bazzite.gg), which boots into Steam's Gaming Mode like SteamOS, with three
layers on top:

| Layer | Where | What it adds |
|---|---|---|
| Image | this directory | `/nix` mount point, Docker, NVIDIA container toolkit, `atlas-setup` |
| User | `modules/home-manager/hosts/atlas` | the shell and tools, through standalone home-manager |
| Private | `~/.config/nix-secrets/atlas-services` | singularity's CI runners, as systemd user services |

Steam, the graphics drivers and the desktop stay Bazzite's, and Nix doesn't touch them.

## Install

**1. Install stock Bazzite.** From [bazzite.gg](https://bazzite.gg), pick the Steam Gaming Mode
image for AMD graphics, flash it to a USB stick, and install it.
- Name the user `robertogoam`. home-manager expects that name and `/home/robertogoam`.
- If Secure Boot is on, enroll Bazzite's key when asked (password `universalblue`).

**2. Switch to the atlas image.** In desktop mode (Steam menu → Power → Switch to Desktop), open
Konsole:

```bash
git clone https://github.com/RobertoGoAm/nix-config ~/nix-config
cd ~/nix-config/images/atlas
just switch          # builds on top of the newest Bazzite, about 10 minutes
systemctl reboot
```

**3. Run the one-time setup**, then reboot again:

```bash
atlas-setup          # hostname atlas, docker group, linger, Docker and SSH at boot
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
systemctl --user list-units 'atlas-ci-*'      # 8 slots and atlas-ci.target, active
journalctl --user -u 'atlas-ci-*' -f          # one "registered" line per slot
```

singularity's Settings → Actions → Runners then lists `atlas-ci-1-…` to `atlas-ci-8-…` as
idle.

**Try a real job.** On a singularity branch, set `runner: atlas` and `light_runner: atlas-light`
in `.github/workflows/ci.yml` and push. The pull request's jobs run on atlas, natively on amd64.
Compare their times with vulcan's.

**Try a game.** Go back to Gaming Mode from the desktop shortcut. The runners keep running. To
give a game every core:

```bash
systemctl --user stop atlas-ci.target      # cancels any running job
systemctl --user start atlas-ci.target     # resume
```

## When the 3090 arrives

```bash
cd ~/nix-config/images/atlas
just switch nvidia
systemctl reboot

nvidia-smi                                       # the driver sees the card
docker run --rm --gpus all ubuntu nvidia-smi     # containers see it too
```

If Gaming Mode stutters or misbehaves on NVIDIA, use the KDE desktop with Steam Big Picture
instead: `just switch desktop-nvidia`.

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
