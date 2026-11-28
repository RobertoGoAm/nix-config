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
# The developer edition ships Docker's own docker-ce; it only has to start at boot.
rpm -q docker-ce
systemctl enable docker.service

# NVIDIA's container toolkit, so `docker run --gpus all` reaches an NVIDIA card
# Only on the NVIDIA base. A Radeon needs nothing here: containers reach it through /dev/kfd and
# /dev/dri. The repository is left disabled on the running system, where packages come from the
# image.
if [[ ${BASE_IMAGE:-} == *nvidia* ]]; then
  curl -fsSL https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
    -o /etc/yum.repos.d/nvidia-container-toolkit.repo
  dnf5 install -y nvidia-container-toolkit
  nvidia-ctk runtime configure --runtime=docker
  sed -i 's/^enabled=1/enabled=0/' /etc/yum.repos.d/nvidia-container-toolkit.repo
fi

# keyd, copied in from its own build stage (Containerfile); its config is home-manager's
systemctl enable keyd.service

# System files: atlas-setup, the one-time steps a running system needs, and SSH by key only
cp -a /ctx/system_files/. /
chmod 0755 /usr/bin/atlas-setup
