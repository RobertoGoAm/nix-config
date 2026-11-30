# The Mac's telemetry agent

# An OpenTelemetry Collector on the Mac, sending its host metrics to argos's
# Collector over the tailnet: CPU, load, memory, paging, disks, filesystems
# and network, every 30 seconds; and osquery's results (=services/osquery=),
# as logs. It replaces netdata's host collection: the
# metrics land in argos's Prometheus, argos's alert rules watch them for every
# host (silent, disk, memory, load), and Alertmanager sends what fires to
# Telegram.

# Each sample says which Mac it is from: =host.name= and
# =service.instance.id= are the machine's name, =service.name= is
# =host-agent=, which argos turns into the =instance= and =job= labels.

# The binary is the project's own darwin_arm64 release, pinned by the hash its
# checksums file publishes, like argos's (nixpkgs' build of this version
# doesn't compile). It runs as a root launchd daemon, so every filesystem and
# interface is visible to it, at background priority, and keeps what it
# couldn't send queued in memory, retried for an hour, while argos is out of
# reach.

{
  config,
  lib,
  pkgs,
  ...
}:
let
  host = config.networking.hostName;

  otelcol = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "otelcol-contrib";
    version = "0.155.0";
    src = pkgs.fetchurl {
      url = "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${version}/otelcol-contrib_${version}_darwin_arm64.tar.gz";
      hash = "sha256-3J7NUkO8YyopAdAov8enBftjF7JpyVFLX4GHuAyvjFY=";
    };
    sourceRoot = ".";
    installPhase = "install -Dm755 otelcol-contrib $out/bin/otelcol-contrib";
    meta.mainProgram = "otelcol-contrib";
  };

  # The filesystems left out: the system's own volumes, the recovery volume and
  # =/nix=, which share the one APFS container with =/= and would report the
  # same fullness once each; sops's secrets and OrbStack's share, which aren't
  # disks; and pseudo filesystems. So a Mac with one disk reports it once, as
  # =/=.

  settings = {
    receivers.host_metrics = {
      collection_interval = "30s";
      scrapers = {
        cpu.metrics."system.cpu.utilization".enabled = true;
        load = { };
        memory.metrics."system.memory.utilization".enabled = true;
        paging = { };
        disk = { };
        network = { };
        filesystem = {
          metrics."system.filesystem.utilization".enabled = true;
          exclude_fs_types = {
            match_type = "strict";
            fs_types = [
              "devfs"
              "autofs"
              "nullfs"
            ];
          };
          exclude_mount_points = {
            match_type = "regexp";
            mount_points = [
              "^/System/Volumes/"
              "^/Volumes/Recovery$"
              "^/nix$"
              "^/private/var/run/secrets\\.d$"
              "/OrbStack$"
            ];
          };
        };
      };
    };

    # osquery's results (services/osquery), one JSON object a line, from where
    # the agent left off, which file_storage keeps across restarts.
    receivers.file_log = {
      include = [ "/var/log/osquery/osqueryd.results.log" ];
      start_at = "end";
      storage = "file_storage";
    };
    extensions.file_storage = {
      directory = "/var/lib/otel-agent";
      create_directory = true;
    };

    processors = {
      memory_limiter = {
        check_interval = "5s";
        limit_mib = 150;
      };
      resource.attributes = [
        {
          key = "host.name";
          value = host;
          action = "upsert";
        }
        {
          key = "service.name";
          value = "host-agent";
          action = "upsert";
        }
        {
          key = "service.instance.id";
          value = host;
          action = "upsert";
        }
        {
          key = "os.type";
          value = "darwin";
          action = "upsert";
        }
      ];
      "resource/osquery".attributes = [
        {
          key = "host.name";
          value = host;
          action = "upsert";
        }
        {
          key = "service.name";
          value = "osquery";
          action = "upsert";
        }
      ];
      batch = { };
    };

    # A laptop changes networks under a live connection; without pings gRPC
    # can keep sending into a dead one and nothing arrives (prometheus went
    # silent that way). Pinged every 30 s, a dead connection is noticed within
    # 40 and replaced.
    exporters."otlp_grpc/argos" = {
      endpoint = "argos:4317";
      tls.insecure = true;
      timeout = "15s";
      keepalive = {
        time = "30s";
        timeout = "10s";
        permit_without_stream = true;
      };
      retry_on_failure = {
        enabled = true;
        max_elapsed_time = "1h";
      };
      sending_queue = {
        enabled = true;
        queue_size = 2000;
      };
    };

    service = {
      extensions = [ "file_storage" ];
      telemetry = {
        logs.level = "warn";
        metrics.level = "none";
      };
      pipelines.metrics = {
        receivers = [ "host_metrics" ];
        processors = [
          "memory_limiter"
          "resource"
          "batch"
        ];
        exporters = [ "otlp_grpc/argos" ];
      };
      pipelines.logs = {
        receivers = [ "file_log" ];
        processors = [
          "memory_limiter"
          "resource/osquery"
          "batch"
        ];
        exporters = [ "otlp_grpc/argos" ];
      };
    };
  };

  configFile = pkgs.writeText "otel-agent.json" (builtins.toJSON settings);
in
{
  system.activationScripts.preActivation.text = lib.mkAfter ''
    mkdir -p /var/lib/otel-agent
  '';

  launchd.daemons.otel-agent.serviceConfig = {
    Label = "org.opentelemetry.agent";
    ProgramArguments = [
      "${otelcol}/bin/otelcol-contrib"
      "--config=file:${configFile}"
    ];
    RunAtLoad = true;
    KeepAlive = true;
    ProcessType = "Background";
    StandardOutPath = "/var/log/otel-agent.log";
    StandardErrorPath = "/var/log/otel-agent.log";
  };
}
