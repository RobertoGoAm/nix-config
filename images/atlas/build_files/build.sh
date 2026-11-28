#!/usr/bin/env bash
# Runs once, inside the image build. What it installs lands in the image's /usr and /etc, so
# every machine that boots the image has it, and an update is a new image.

set -euxo pipefail

# Nix: a mount point at /nix
# Bazzite's root is a read-only composefs image, so nothing on a running system can create /nix,
# and the Nix installer fails there. With the directory in the image, the installer's ostree mode
# only has to bind-mount its persistent store over it.
install -d -m 0755 /nix

# Docker, for the CI runners
# Bazzite ships Podman only. Fedora's own moby-engine follows the base image's Fedora release, so
# a new Fedora never waits on Docker's repository. podman-docker would claim /usr/bin/docker.
if rpm -q podman-docker >/dev/null 2>&1; then
  dnf5 remove -y podman-docker
fi
dnf5 install -y moby-engine docker-compose
systemctl enable docker.service

# NVIDIA's container toolkit, so `docker run --gpus all` reaches the 3090
# Installed on the AMD variant too, where it does nothing until an NVIDIA driver loads, so the
# switch to the NVIDIA base changes only the FROM line. The repository is left disabled on the
# running system, where packages come from the image.
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
  -o /etc/yum.repos.d/nvidia-container-toolkit.repo
dnf5 install -y nvidia-container-toolkit
nvidia-ctk runtime configure --runtime=docker
sed -i 's/^enabled=1/enabled=0/' /etc/yum.repos.d/nvidia-container-toolkit.repo

# System files: atlas-setup, the one-time steps a running system needs
cp -a /ctx/system_files/. /
chmod 0755 /usr/bin/atlas-setup
