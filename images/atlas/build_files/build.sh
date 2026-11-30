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

# The OpenTelemetry Collector, atlas's telemetry agent (/etc/otel-agent, otel-agent.service): the
# project's own release, pinned by the checksum its release publishes; nixpkgs' build of this
# version doesn't compile, and argos and the Macs run the same release.
OTELCOL_VERSION=0.155.0
OTELCOL_SHA256=229cfddeb0621d2a011bfd1c8894335479e46349b93a0cfbccbe653443a3ec95
curl -fsSL -o /tmp/otelcol.tar.gz \
  "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTELCOL_VERSION}/otelcol-contrib_${OTELCOL_VERSION}_linux_amd64.tar.gz"
echo "${OTELCOL_SHA256}  /tmp/otelcol.tar.gz" | sha256sum -c -
tar -xzf /tmp/otelcol.tar.gz -C /tmp otelcol-contrib
install -m 0755 /tmp/otelcol-contrib /usr/bin/otelcol-contrib

# osquery, the record of logins, listening ports, failed units, keys and crontabs
# (/etc/osquery), shipped by the agent: the project's RPM, pinned by its release's checksum. It
# installs under /opt, which is a link to /var/opt: the build creates that for the install, and the
# program then moves into /usr, as an update never reaches /var; tmpfiles.d/osquery.conf links it
# back on the running system.
OSQUERY_VERSION=5.24.1
OSQUERY_SHA256=e0ba6a45327a5abdfa42b4ae9f37637af5c4006d588061940668358f80d59244
curl -fsSL -o /tmp/osquery.rpm \
  "https://github.com/osquery/osquery/releases/download/${OSQUERY_VERSION}/osquery-${OSQUERY_VERSION}-1.linux.x86_64.rpm"
echo "${OSQUERY_SHA256}  /tmp/osquery.rpm" | sha256sum -c -
mkdir -p /var/opt
dnf5 install -y /tmp/osquery.rpm
mv /var/opt/osquery /usr/lib/osquery
rmdir /var/opt

# Node exporter, only for the temperatures the agent can't read (atlas-temps.service): the CPU's,
# for argos's 90 °C alert, and the GPU's, the disks' and the memory's beside it. Its own units are
# left off.
dnf5 install -y node-exporter

# System files: atlas-setup, the one-time steps a running system needs, and SSH by key only
cp -a /ctx/system_files/. /
chmod 0755 /usr/bin/atlas-setup /usr/bin/atlas-guard

systemctl enable otel-agent.service osqueryd.service atlas-temps.service atlas-guard.service
