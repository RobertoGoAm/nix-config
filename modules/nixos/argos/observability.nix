# What argos runs

# The OpenTelemetry Collector takes OTLP from the suite's hosts over the
# tailnet (gRPC 4317, HTTP 4318) and hands each signal to its store on this
# host: traces to Tempo, metrics to Prometheus, logs to Loki. Grafana shows
# the three linked to each other, and Alertmanager sends Prometheus's alerts
# to Telegram. Everything but the Collector's OTLP ports and Grafana listens
# on 127.0.0.1 only.

# | Port  | What                          | Reached from                     |
# |-------+-------------------------------+----------------------------------|
# | 4317  | Collector, OTLP gRPC          | the suite's hosts, over tailnet  |
# | 4318  | Collector, OTLP HTTP          | the suite's hosts, over tailnet  |
# | 3000  | Grafana                       | the owner's devices, over tailnet|
# | 22    | SSH                           | the owner's devices, over tailnet|
# | 4417  | Tempo, OTLP from the Collector| this host                        |
# | 3200  | Tempo                         | this host                        |
# | 3100  | Loki                          | this host                        |
# | 9090  | Prometheus                    | this host                        |
# | 9093  | Alertmanager                  | this host                        |
# | 9100  | node exporter                 | this host                        |
# | 8888  | Collector's own metrics       | this host                        |

# Each service reads a plain config file from =stack/=, not one generated
# from Nix, so the product repository's local compose profile can mount the
# same files; only the addresses (127.0.0.1 here, a service name there)
# differ.

# Retention, sized to the 120 GB disk with room to spare: traces 14 days
# (Tempo), logs 30 days (Loki), metrics 90 days or 30 GB, whichever comes
# first (Prometheus). The journal is capped at 1 GB. With a handful of hosts
# sending, the stores stay far below that; the =DiskSpaceLow= and
# =DiskFillsWithinADay= alerts say when that changes.

{
  config,
  pkgs,
  lib,
  ...
}:
let
  otelcol = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "otelcol-contrib";
    version = "0.155.0";
    src = pkgs.fetchurl {
      url = "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${version}/otelcol-contrib_${version}_linux_amd64.tar.gz";
      hash = "sha256-Ipz93rBiHSoBG/0ciJQzVHnkY0m5Ogz7zL5lNEOj7JU=";
    };
    sourceRoot = ".";
    installPhase = "install -Dm755 otelcol-contrib $out/bin/otelcol-contrib";
    meta.mainProgram = "otelcol-contrib";
  };
in
{

  # The Collector

  # The contrib build, for the processors the config uses: memory_limiter,
  # batch, attributes and redaction for personal data, transform to keep
  # identifiers off metric labels. The module validates the file when the
  # system is built.

  # It is the project's own release binary, not nixpkgs' build: nixpkgs' 0.155.0
  # fails to compile with its Go 1.27 (=cockroachdb/swiss=), so the cache has
  # none and building it took more memory than argos has. The tarball is pinned
  # by the hash the release's checksums file gives.

  services.opentelemetry-collector = {
    enable = true;
    package = otelcol;
    configFile = ./stack/otelcol.yaml;
  };

  # Traces, logs, metrics

  services.tempo = {
    enable = true;
    configFile = ./stack/tempo.yaml;
  };

  services.loki = {
    enable = true;
    configFile = ./stack/loki.yaml;
  };

  # Prometheus's rule files are named relative to its config, as compose
  # would mount them; here the =rules/= of the store copy takes their place.
  # The remote-write receiver is what the Collector and Tempo write to, and
  # exemplar storage keeps the trace IDs that come with their samples.

  services.prometheus = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = 9090;
    retentionTime = "90d";
    extraFlags = [
      "--storage.tsdb.retention.size=30GB"
      "--web.enable-remote-write-receiver"
      "--enable-feature=exemplar-storage"
    ];
    configText = builtins.replaceStrings [ "rules/" ] [ "${./stack/prometheus/rules}/" ] (
      builtins.readFile ./stack/prometheus/prometheus.yml
    );

    exporters.node = {
      enable = true;
      listenAddress = "127.0.0.1";
      enabledCollectors = [ "systemd" ];
    };

    # Alertmanager's Telegram token and chat come from argos's sops file through
    # an environment file. Its config only makes sense once they are filled in,
    # so the module's own check is off and the build checks a copy filled with
    # stand-ins instead.

    alertmanager = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = 9093;
      configText = builtins.readFile ./stack/alertmanager.yml;
      checkConfig = false;
      environmentFile = config.sops.templates."alertmanager.env".path;
      extraFlags = [ "--cluster.listen-address=" ];
    };
  };

  system.checks = [
    (pkgs.runCommand "argos-alertmanager-config" { } ''
      TELEGRAM_BOT_TOKEN=123:stand-in TELEGRAM_CHAT_ID=-1 \
        ${lib.getExe pkgs.envsubst} -i ${./stack/alertmanager.yml} -o alertmanager.yml
      ${pkgs.prometheus-alertmanager}/bin/amtool check-config alertmanager.yml
      touch $out
    '')
  ];

  # Grafana

  # Datasources, their links and the stack's dashboard are provisioned from
  # =stack/grafana=; nothing is set up by hand except the agents' service
  # account (below). No sign-up, no anonymous access, nothing sent home.

  # Grafana 13 no longer ships its Prometheus, Loki and Tempo datasources: it
  # downloads them from grafana.com on first start. Here they come from nixpkgs
  # instead, with the Drilldown apps (logs, traces and metrics explored without
  # writing queries), and that download is off, so what runs is what the flake
  # pins.

  services.grafana = {
    enable = true;
    declarativePlugins = with pkgs.grafanaPlugins; [
      prometheus
      loki
      tempo
      grafana-lokiexplore-app
      grafana-exploretraces-app
      grafana-metricsdrilldown-app
    ];
    settings = {
      plugins.preinstall_disabled = true;
      server = {
        http_addr = "0.0.0.0";
        http_port = 3000;
        domain = "argos";
        root_url = "http://argos:3000/";
      };
      security = {
        admin_user = "admin";
        admin_password = "$__file{${config.sops.secrets.grafana_admin_password.path}}";
        secret_key = "$__file{${config.sops.secrets.grafana_secret_key.path}}";
        disable_gravatar = true;
      };
      users.allow_sign_up = false;
      "auth.anonymous".enabled = false;
      analytics = {
        reporting_enabled = false;
        check_for_updates = false;
        check_for_plugin_updates = false;
        feedback_links_enabled = false;
      };
      news.news_feed_enabled = false;
    };
    provision = {
      enable = true;
      datasources.path = ./stack/grafana/datasources.yaml;
      dashboards.settings = {
        apiVersion = 1;
        providers = [
          {
            name = "argos";
            type = "file";
            disableDeletion = true;
            allowUiUpdates = false;
            options.path = ./stack/grafana/dashboards;
          }
        ];
      };
    };
  };

  # argos's own agent: file reads, into Loki

  # The kernel's audit system watches chosen files for reads (the rules, and
  # which files, are in the private module, under the key =fim=); auditd writes
  # what it sees to =/var/log/audit/audit.log=. A second, small Collector, root
  # like the Macs' agents, tails that file and hands each record to the stack's
  # Collector on 127.0.0.1, as =service.name= =audit= from =host.name= =argos=.
  # Loki keeps them, and its ruler (=stack/loki-rules=) alerts through
  # Alertmanager on any read under that key: who, which program, from which
  # login session, is in the record.

  security.audit.enable = true;
  security.auditd.enable = true;

  systemd.services.argos-agent = {
    description = "argos's own telemetry agent (audit log to the stack)";
    wantedBy = [ "multi-user.target" ];
    after = [
      "auditd.service"
      "opentelemetry-collector.service"
    ];
    serviceConfig = {
      ExecStart = "${lib.getExe otelcol} --config=file:${
        pkgs.writeText "argos-agent.json" (
          builtins.toJSON {
            receivers.file_log = {
              include = [ "/var/log/audit/audit.log" ];
              start_at = "end";
              storage = "file_storage";
            };
            extensions.file_storage = {
              directory = "/var/lib/argos-agent";
              create_directory = true;
            };
            processors.resource.attributes = [
              {
                key = "host.name";
                value = "argos";
                action = "upsert";
              }
              {
                key = "service.name";
                value = "audit";
                action = "upsert";
              }
            ];
            exporters."otlp_grpc/stack" = {
              endpoint = "127.0.0.1:4317";
              tls.insecure = true;
            };
            service = {
              extensions = [ "file_storage" ];
              telemetry = {
                logs.level = "warn";
                metrics.level = "none";
              };
              pipelines.logs = {
                receivers = [ "file_log" ];
                processors = [ "resource" ];
                exporters = [ "otlp_grpc/stack" ];
              };
            };
          }
        )
      }";
      StateDirectory = "argos-agent";
      Restart = "always";
      Nice = 10;
    };
  };

  environment.etc."loki/rules/fake/files.yml".source = ./stack/loki-rules/files.yml;

  # Secrets

  sops.secrets = {
    grafana_admin_password.owner = "grafana";
    grafana_secret_key.owner = "grafana";
    telegram_bot_token = { };
    telegram_chat_id = { };
  };
  sops.templates."alertmanager.env".content = ''
    TELEGRAM_BOT_TOKEN=${config.sops.placeholder.telegram_bot_token}
    TELEGRAM_CHAT_ID=${config.sops.placeholder.telegram_chat_id}
  '';
}
