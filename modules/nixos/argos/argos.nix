# argos, the observability host

# argos is a small VPS (4 vCPU, 8 GB, 120 GB, KVM, BIOS boot) that receives
# the Singularity suite's telemetry over the tailnet and keeps it: traces,
# metrics and logs, with Grafana in front and Alertmanager behind. It only
# receives: nothing on it reaches out to the other hosts, and once Tailscale is
# up nothing answers on its public address, SSH included.

# It is the one NixOS system in this repository. What may not be public, its
# address, its network and its secrets, lives in =nix-secrets/argos=: a module
# (=default.nix=) and a sops file (=secrets.yaml=) that only argos's own host
# key and the YubiKeys open. The Macs evaluate it from
# =~/.config/nix-secrets/argos=; argos itself, which builds and upgrades
# itself, from =/var/lib/argos/private=, where =argos-deploy= puts a copy.

{
  config,
  lib,
  modulesPath,
  pkgs,
  user,
  ...
}:
let
  private = lib.findFirst builtins.pathExists null [
    "/Users/${user}/.config/nix-secrets/argos"
    "/var/lib/argos/private"
  ];
  secretsFile = /. + "${private}/secrets.yaml";

  # A secret declared but missing from the file stops activation, so the ones
  # that come later (the Tailscale key) are declared once the file has
  # them. A sops file keeps its keys in clear, which is all this reads.

  has =
    name: private != null && builtins.match "(.*\n)?${name}:.*" (builtins.readFile secretsFile) != null;
  cfg = config.argos;
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ./observability.nix
  ]
  ++ lib.optional (private != null) (/. + "${private}/default.nix");

  options.argos.publicSsh = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Whether SSH answers on the public address, for the first install and until the tailnet is up.";
  };

  config = {
    assertions = [
      {
        assertion = private != null;
        message = "argos needs nix-secrets/argos: its network and its secrets live there.";
      }
    ];

    system.stateVersion = "26.11";
    nixpkgs.hostPlatform = "x86_64-linux";
    time.timeZone = "UTC";

    # The disk

    # One virtio disk: a 1 MB BIOS boot partition for GRUB and the rest ext4. disko
    # writes it on the first install and gives GRUB its device; swap is zram, as
    # the disk is better spent on retention.

    disko.devices.disk.main = {
      device = "/dev/vda";
      type = "disk";
      content = {
        type = "gpt";
        partitions = {
          boot = {
            size = "1M";
            type = "EF02";
          };
          root = {
            size = "100%";
            content = {
              type = "filesystem";
              format = "ext4";
              mountpoint = "/";
            };
          };
        };
      };
    };
    boot.loader.grub.enable = true;
    zramSwap.enable = true;

    # Network

    # systemd-networkd, with the static addresses the provider assigns; those are
    # in the private module, matched by the interface's MAC address so the
    # interface's name doesn't matter. Tailscale is the only way in: it joins with
    # a one-off auth key that tags it =tag:telemetry=, and the tailnet's policy
    # says who may reach which port (see =nix-secrets/argos/README.md=).

    # The firewall drops everything on the public interface, pings included, so no
    # port answers there; on the tailnet it lets in SSH, Grafana and OTLP, and the
    # policy narrows each to its senders. =argos.publicSsh= opens SSH publicly as
    # well, for the install and until SSH over the tailnet works. Tailscale's own
    # UDP port stays closed: it reaches the tailnet outwards, through NAT traversal
    # or a relay. It keeps its own resolvers rather than the tailnet's: those are
    # on hosts argos may not reach, so with them it couldn't resolve anything.

    networking = {
      hostName = "argos";
      useNetworkd = true;
      useDHCP = false;
      firewall = {
        enable = true;
        allowPing = false;
        allowedTCPPorts = lib.optional cfg.publicSsh 22;
        interfaces.tailscale0.allowedTCPPorts = [
          22
          3000
          4317
          4318
        ];
      };
    };

    services.tailscale = {
      enable = true;
      openFirewall = false;
      authKeyFile = lib.mkIf (has "tailscale_auth_key") config.sops.secrets.tailscale_auth_key.path;
      extraUpFlags = [
        "--advertise-tags=tag:telemetry"
        "--hostname=argos"
      ];
      extraSetFlags = [ "--accept-dns=false" ];
    };

    # Who logs in

    # One admin, with the key kept for this server alone (=~/.ssh/ergo-telemetry=
    # on the Macs, from sops), and sudo without a password, as there is none: the
    # key is the only way in. Root can't log in over SSH. Root has a password only
    # for the provider's console, the way back in if the network is ever wrong; it
    # is in argos's sops file (=root_console_password=, its hash beside it), and
    # SSH never takes passwords.

    users.mutableUsers = false;
    users.users.root.hashedPasswordFile = config.sops.secrets.root_password_hash.path;
    users.users.${user} = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ2zg0EIIKHbdiwXEa8poZbC6y1V7LvwHK/v+2wdY5u7 agent@ergo-telemetry"
      ];
    };
    security.sudo.wheelNeedsPassword = false;

    services.openssh = {
      enable = true;
      openFirewall = false;
      hostKeys = [
        {
          path = "/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
        AllowUsers = [ user ];
      };
    };

    # Secrets

    # sops-nix decrypts with the SSH host key, which the first install brings
    # along, so its age recipient was known before the host existed and the
    # secrets were in place for the first boot.

    sops = {
      defaultSopsFile = secretsFile;
      age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
      secrets = {
        root_password_hash.neededForUsers = true;
      }
      // lib.optionalAttrs (has "tailscale_auth_key") { tailscale_auth_key = { }; };
    };

    # It keeps itself up to date

    # Every night it rebuilds from the copy of this repository =argos-deploy= left
    # in =/var/lib/argos=, with nixpkgs moved to the newest of its release branch,
    # and reboots between 04:00 and 06:00 UTC when the kernel or systemd changed.
    # Its own lock file is left as it is: what the repository pins is what a deploy
    # brings.

    system.autoUpgrade = {
      enable = true;
      flake = "path:/var/lib/argos/nix-config#argos";
      flags = [
        "--impure"
        "--override-input"
        "nixpkgs-argos"
        "github:nixos/nixpkgs/nixos-26.11"
        "--no-write-lock-file"
        "-L"
      ];
      dates = "03:30";
      randomizedDelaySec = "20min";
      allowReboot = true;
      rebootWindow = {
        lower = "04:00";
        upper = "06:00";
      };
    };

    # Housekeeping

    # Clock from systemd-timesyncd; the journal capped at 1 GB; old generations
    # collected weekly, keeping two weeks to roll back to.

    services.timesyncd.enable = true;
    services.journald.settings.Journal.SystemMaxUse = "1G";
    nix = {
      settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        trusted-users = [ "root" ];
        auto-optimise-store = true;
      };
      gc = {
        automatic = true;
        dates = "weekly";
        options = "--delete-older-than 14d";
      };
    };
    environment.systemPackages = [
      pkgs.git
      pkgs.rsync
    ];
  };
}
