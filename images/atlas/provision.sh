#!/usr/bin/env bash
# provision.sh: from the Mac, turn a fresh Bazzite install into atlas, or bring atlas back in line.
#
#   images/atlas/provision.sh [host]          provision (host defaults to the `atlas` SSH alias)
#   images/atlas/provision.sh backup [host]   save what can't be rebuilt: SSH host keys, Sunshine
#
# Before the first run, at atlas's console: install bazzite-dx (KDE) with the user robertogoam,
# enroll the Secure Boot key when asked, and turn SSH on (sudo systemctl enable --now sshd).
#
# Each step checks before it acts, so it's safe to run again. It asks before every reboot, and
# never touches vulcan. Secrets stay scoped: atlas gets its own age key and atlas-secrets.yaml,
# never the Macs' key or secrets.yaml, as CI jobs there run privileged. Backups are encrypted to
# the Macs' keys only, in ~/.config/nix-secrets/atlas.

set -euo pipefail

if [[ ${1:-} == backup ]]; then
  action=backup
  shift
else
  action=provision
fi
host=${1:-atlas}
# The address behind an SSH alias, for ssh-keyscan, which reads no SSH config
address=$(ssh -G "$host" 2>/dev/null | awk '/^hostname /{print $2}')
address=${address:-$host}
user=robertogoam
secrets=$HOME/.config/nix-secrets
mac_key=$HOME/.config/sops/age/system_keys.txt
atlas_dir=$secrets/atlas
repo_url=https://github.com/RobertoGoAm/nix-config

say() { printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
die() {
  printf 'provision: %s\n' "$*" >&2
  exit 1
}
ask() {
  local reply
  read -r -p "$1 [y/N] " reply </dev/tty
  [[ $reply == [yY]* ]]
}

for tool in age sops jq ssh-keyscan; do
  command -v "$tool" >/dev/null || die "$tool is missing on this Mac"
done
[[ -f $mac_key ]] || die "no $mac_key: run this from a Mac set up with nix-secrets"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export SOPS_AGE_KEY_FILE=$mac_key

# The Macs' keys from nix-secrets' .sops.yaml, for the backups. atlas's own key isn't one of them.
recipients=()
while read -r r; do
  recipients+=(-r "$r")
done < <(grep -oE 'age1[0-9a-z]+' "$secrets/.sops.yaml" | grep -vxF "$(age-keygen -y "$atlas_dir/age.txt" 2>/dev/null || echo none)" | sort -u)

# SSH with the ci-host key and atlas's pinned host key, never the agent's keys
sops -d --extract '["ssh_known_hosts_atlas"]' "$secrets/secrets.yaml" >"$work/known_hosts"
ssh_opts=(-o ConnectTimeout=10 -o ServerAliveInterval=30 -i "$HOME/.ssh/ci-host" -o IdentitiesOnly=yes
  -o IdentityAgent=none -o UserKnownHostsFile="$work/known_hosts" -o StrictHostKeyChecking=yes)
at() { ssh "${ssh_opts[@]}" "$user@$host" "$@"; }

# A long step runs as a transient user unit, so a dropped connection doesn't end it.
at_long() {
  local unit=$1
  shift
  at "systemd-run --user --unit $unit --collect --wait --quiet bash -lc $(printf '%q' "$*" ) >/dev/null 2>&1; journalctl --user -u $unit -o cat --no-pager -n 15"
}

runners_running() {
  at "docker ps --format '{{.Names}}' 2>/dev/null | grep -q runner" 2>/dev/null
}

reboot_atlas() {
  if runners_running; then
    say "CI runners are running on atlas: a reboot ends their jobs"
  fi
  ask "Reboot atlas now ($1)?" || die "stopped before the reboot; run again to carry on"
  at "sudo systemctl reboot" || true
  sleep 20
  say "Waiting for atlas. If it asks for its disk passphrase (the TPM didn't unlock it), type it there."
  for _ in $(seq 90); do
    at true 2>/dev/null && return 0
    sleep 10
  done
  die "atlas didn't come back within 15 minutes"
}

backup() {
  mkdir -p "$atlas_dir"
  say "SSH host keys"
  at "sudo tar -C /etc/ssh -cf - \$(cd /etc/ssh && ls ssh_host_*)" |
    age "${recipients[@]}" -o "$atlas_dir/ssh-host-keys.tar.age"
  say "Sunshine: its settings, login and paired clients"
  at "tar -C ~/.var/app/dev.lizardbyte.app.Sunshine/config -cf - --exclude='*.log*' sunshine" |
    age "${recipients[@]}" -o "$atlas_dir/sunshine.tar.age"
  ls -l "$atlas_dir"
  say "Saved. Push nix-secrets to Bitwarden so a lost Mac doesn't take them along."
}

if [[ $action == backup ]]; then
  backup
  exit 0
fi

# 1. First contact: a fresh install has its own host key and no ci-host key yet.
if ! at true 2>/dev/null; then
  say "First contact with $host"
  ssh-keyscan -t ed25519 "$address" 2>/dev/null >"$work/new_host"
  [[ -s $work/new_host ]] || die "nothing answers SSH at $address: turn SSH on there first"
  ssh-keygen -lf "$work/new_host"
  echo "Compare it with this, run at atlas: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
  ask "Same fingerprint?" || die "fingerprint not confirmed"
  first=(-o UserKnownHostsFile="$work/new_host" -o StrictHostKeyChecking=yes)
  ssh-copy-id "${first[@]}" -i "$HOME/.ssh/ci-host.pub" "$user@$host"
  # Passwordless sudo, so the rest runs unattended. CI jobs there are root-equivalent anyway.
  ssh -t "${first[@]}" -i "$HOME/.ssh/ci-host" -o IdentitiesOnly=yes "$user@$host" \
    "echo '$user ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/90-setup >/dev/null && sudo chmod 440 /etc/sudoers.d/90-setup"
  if [[ -f $atlas_dir/ssh-host-keys.tar.age ]]; then
    say "Restoring atlas's SSH host keys, so the pinned one holds again"
    age -d -i "$mac_key" "$atlas_dir/ssh-host-keys.tar.age" |
      ssh "${first[@]}" -i "$HOME/.ssh/ci-host" -o IdentitiesOnly=yes "$user@$host" \
        "sudo tar -C /etc/ssh -xf - && sudo restorecon -R /etc/ssh; sudo systemctl restart sshd"
    sleep 3
  else
    cp "$work/new_host" "$work/known_hosts"
    say "No host-key backup: update ssh_known_hosts_atlas in secrets.yaml with the key above"
  fi
  at true || die "can't reach $host with the pinned host key"
fi
at "sudo -n true" || die "sudo on atlas still asks for a password"

# 2. The repository
say "nix-config on atlas"
at "test -d ~/nix-config || git clone -q $repo_url ~/nix-config; cd ~/nix-config && git pull -q --ff-only && git log --oneline -1"

# 3. The atlas image
if ! at "rpm-ostree status --booted --json | jq -e '.deployments[0][\"container-image-reference\"] | test(\"localhost/atlas\")'" >/dev/null; then
  say "Building the atlas image (about 10 minutes)"
  at_long atlas-switch 'cd ~/nix-config/images/atlas && just switch'
  reboot_atlas "into the atlas image"
fi

# 4. Tailscale: a single-use auth key, tagged tag:ci, typed here and kept nowhere
at "sudo systemctl enable --now tailscaled >/dev/null 2>&1"
if ! at "sudo tailscale status >/dev/null 2>&1"; then
  say "Tailscale login"
  echo "Make a single-use auth key tagged tag:ci: https://login.tailscale.com/admin/settings/keys"
  read -r -s -p "Auth key: " tskey </dev/tty
  echo
  printf '%s' "$tskey" | at "f=\$(umask 077; mktemp); cat > \$f; sudo tailscale up --auth-key=file:\$f --advertise-tags=tag:ci --accept-dns=false; rm -f \$f"
  unset tskey
fi

# 5. The one-time system steps, from the checkout so the newest apply without an image rebuild
say "atlas-setup"
grouped=$(at "id -nG | grep -qw docker && echo yes || echo no")
at "bash ~/nix-config/images/atlas/system_files/usr/bin/atlas-setup" | tail -5
if [[ $grouped == no ]]; then
  reboot_atlas "so the docker group and linger apply"
fi

# 6. atlas's secrets: its own key and file, and the private layer. Never the Macs' key.
say "atlas's secrets"
[[ -f $atlas_dir/age.txt && -f $secrets/atlas-secrets.yaml ]] || die "no atlas key or atlas-secrets.yaml in nix-secrets"
at "install -d -m 700 ~/.config/sops/age ~/.config/nix-secrets"
at "umask 077; cat > ~/.config/sops/age/atlas.txt" <"$atlas_dir/age.txt"
at "umask 077; cat > ~/.config/nix-secrets/atlas-secrets.yaml" <"$secrets/atlas-secrets.yaml"
COPYFILE_DISABLE=1 tar -C "$secrets" -cf - --no-mac-metadata --no-xattrs --exclude='*.bak*' atlas-services | at "tar -C ~/.config/nix-secrets -xf -"
at "rm -f ~/.config/sops/age/system_keys.txt ~/.config/nix-secrets/secrets.yaml"

# 7. Nix and home-manager
if at "test -e /nix/var/nix/profiles/default/bin/nix"; then
  say "home-manager switch"
  at_long atlas-home '. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; cd ~/nix-config && home-manager switch --flake .#robertogoam@atlas --impure'
else
  say "Nix and home-manager (the long part)"
  at_long atlas-bootstrap 'cd ~/nix-config && ./bootstrap.sh atlas --no-secrets'
fi

# 8. The keyboard: keyd's config from home-manager, once the image has keyd
if at "command -v keyd >/dev/null"; then
  say "keyd: Colemak and the layers"
  at "~/.nix-profile/bin/keyd-setup" | tail -1
fi

# 9. Sunshine: its saved settings before its first start, and never a restart
if ! at "systemctl --user is-enabled app-dev.lizardbyte.app.Sunshine >/dev/null 2>&1"; then
  if [[ -f $atlas_dir/sunshine.tar.age ]] && ! at "test -f ~/.var/app/dev.lizardbyte.app.Sunshine/config/sunshine/sunshine_state.json"; then
    say "Restoring Sunshine's settings and paired clients"
    age -d -i "$mac_key" "$atlas_dir/sunshine.tar.age" |
      at "mkdir -p ~/.var/app/dev.lizardbyte.app.Sunshine/config && tar -C ~/.var/app/dev.lizardbyte.app.Sunshine/config -xf -"
  fi
  say "Turning Sunshine on (its first start)"
  at "yes | ujust setup-sunshine enable-flatpak" | tail -3 || true
fi

say "atlas is provisioned"
cat <<'EOF'
Left to do by hand, once per install:
  - Steam: log in; games download again.
  - Pair the Xbox controller over Bluetooth.
  - singularity: clone it to ~/singularity with the deploy key in ~/.config/singularity/runners,
    then start its runners (make runners-up).
Then save what can't be rebuilt: images/atlas/provision.sh backup
EOF
