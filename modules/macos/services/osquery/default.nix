# osquery: what happened on the Mac, kept off it

# osquery records what forensics asks after an incident: who logged in, what
# listens on the network, what was added to launchd, the startup items and the
# system extensions, the SSH keys allowed in, the crontabs. Each scheduled
# query logs only what changed since its last run, so the history is a list
# of changes. And through Endpoint Security, the macOS kernel's event feed, it
# records each open, write, rename, create and truncate of the files it is
# told to watch, with the process that did it.

# Its results go to =/var/log/osquery/osqueryd.results.log=, which the
# telemetry agent (=services/otel-agent=) ships to argos's Loki, so an intruder
# who cleans up the Mac doesn't clean up the record. argos alerts on any open
# of a watched file.

# Which files are watched is not public: the private module sets
# =services.osquery-agent.watchedFiles=; this one only knows how to watch.
# macOS hands Endpoint Security's events only to a process with Full Disk
# Access, granted once by hand to =/opt/osquery/lib/osquery.app= (System
# Settings, Privacy & Security, Full Disk Access).

# The program is the osquery project's own package, from Homebrew's =osquery=
# cask (it installs under =/opt/osquery=); the daemon, its flags and its
# configuration are this module's, so nothing of the package's example setup
# is used.

{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.osquery-agent;
  osqueryd = "/opt/osquery/lib/osquery.app/Contents/MacOS/osqueryd";

  # The schedule. =watched_files= reads Endpoint Security's file events every 30
  # seconds; the rest look at the Mac's state now and then, and log what was
  # added or removed since the last look.

  conf = pkgs.writeText "osquery.conf" (
    builtins.toJSON {
      schedule = {
        watched_files = {
          query = "SELECT time, event_type, filename, dest_filename, path, pid, parent FROM es_process_file_events;";
          interval = 30;
        };
        logged_in_users = {
          query = "SELECT type, user, tty, host, time, pid FROM logged_in_users;";
          interval = 300;
        };
        listening_ports = {
          query = "SELECT lp.port, lp.protocol, lp.address, p.name, p.path FROM listening_ports lp LEFT JOIN processes p USING (pid) WHERE lp.address NOT IN ('127.0.0.1', '::1');";
          interval = 600;
        };
        launchd = {
          query = "SELECT path, label, program, program_arguments, run_at_load, keep_alive, username FROM launchd;";
          interval = 3600;
        };
        startup_items = {
          query = "SELECT name, path, type, source, status, username FROM startup_items;";
          interval = 3600;
        };
        system_extensions = {
          query = "SELECT identifier, version, state, team, category FROM system_extensions;";
          interval = 3600;
        };
        authorized_keys = {
          query = "SELECT u.username, k.algorithm, k.key_file, k.comment FROM users u JOIN authorized_keys k USING (uid);";
          interval = 3600;
        };
        crontab = {
          query = "SELECT * FROM crontab;";
          interval = 3600;
        };
      };
      file_paths.watched = cfg.watchedFiles;
    }
  );

  # The flags: the configuration above, the database and the results under
  # =/var=, results rotated at 25 MB with four kept (the agent has shipped them
  # long before), Endpoint Security and its file monitoring on, opens included
  # (osquery leaves them out unless asked: without them it sees writes, not
  # reads), events kept an hour for the next query to pick up, times in UTC.

  # The daemon reads both files from the Nix store, so a change to either
  # changes the launchd job and nix-darwin restarts osquery with it; the copies
  # in =/etc/osquery= are for =osqueryi= and for reading.

  flags = pkgs.writeText "osquery.flags" ''
    --config_path=${conf}
    --database_path=/var/osquery/osquery.db
    --pidfile=/var/osquery/osqueryd.pidfile
    --logger_plugin=filesystem
    --logger_path=/var/log/osquery
    --logger_rotate=true
    --logger_rotate_size=26214400
    --logger_rotate_max_files=4
    --disable_events=false
    --disable_endpointsecurity=false
    --disable_endpointsecurity_fim=false
    --es_fim_enable_open_events=true
    --events_expiry=3600
    --host_identifier=hostname
    --utc
  '';
in
{
  options.services.osquery-agent.watchedFiles = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Files whose every open, write, rename and removal osquery records, with the process.";
  };

  config = {
    environment.etc."osquery/osquery.flags".source = flags;
    environment.etc."osquery/osquery.conf".source = conf;

    system.activationScripts.preActivation.text = lib.mkAfter ''
      mkdir -p /var/osquery /var/log/osquery
    '';

    launchd.daemons.osqueryd.serviceConfig = {
      Label = "io.osquery.agent";
      ProgramArguments = [
        osqueryd
        "--flagfile=${flags}"
      ];
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 60;
      ProcessType = "Background";
    };
  };
}
