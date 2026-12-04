# desktop swiftbar

{
  config,
  lib,
  pkgs,
  ...
}:
let
  pluginDir = "${config.home.homeDirectory}/.config/swiftbar/plugins";

  # One item, not seven. SwiftBar gives each plugin its own menu bar...

  # One item, not seven. SwiftBar gives each plugin its own menu bar slot, and
  # most of them read green almost always — width spent to say nothing. The
  # single item rotates vitals, health and the current track through one slot,
  # and the renderer puts the detail in submenus. The 30s in the filename is
  # SwiftBar's refresh interval; the rotation speed itself is fixed and not
  # configurable.

in
lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

  # macmon reads Apple Silicon's counters through IOReport, so the...

  # macmon reads Apple Silicon's counters through IOReport, so the system plugin
  # gets CPU/GPU temperature and power without sudo — powermetrics would have
  # needed root, which a menu bar plugin must never have.

  # spotify-ctl is on PATH for the plugin, which shells out to it for
  # now-playing and for the transport buttons.
  home.packages = [
    pkgs.macmon
    pkgs.spotify-ctl
  ];

  # Plugins run detached from a login shell, so each one sets its own...

  # Plugins run detached from a login shell, so each one sets its own PATH.
  # Two traps worth knowing if you write more: this profile's `date` is GNU
  # coreutils and has no BSD `-j`, and `route` lives in /sbin, which is not on
  # a default PATH.
  # The renderer lives outside the plugin directory on purpose. SwiftBar
  # executes everything it finds in there, and a .py file with no shebang gets
  # handed to the shell — which then tries to run the docstring as a command
  # and litters the bar with a broken item.

  home.file = {
    ".config/swiftbar/lib/status-render.py".source = ./plugins/status-render.py;
    ".config/swiftbar/lib/wallapop.py".source = ./plugins/wallapop.py;
    ".config/swiftbar/lib/status.sh" = {
      source = ./plugins/status.30s.sh;
      executable = true;
    };
  };

  # The Wallapop searches are seeded, not declared

  # Everything else here is a store path, but this one file is edited by hand --
  # a price ceiling gets raised, a lens is added when it becomes the next thing
  # worth watching. Declaring it with ~home.file~ would put it in the store
  # read-only and lose those edits on the next rebuild, so it is written once if
  # absent and never touched again.

  # ~max_age_hours~ replaces the old ~time_filter: "today"~. The API still accepts
  # that parameter but no longer honours it as a cutoff -- searching with it
  # returned *more* results than searching without -- so the age filter moved into
  # the probe, where ~created_at~ makes it unambiguous.

  # Listings not worth seeing are dropped two ways. ~exclude~, at the top level
  # for every search or on a product for its own, lists words and phrases that
  # drop a listing when its title holds one, ignoring case and accents: a graphics
  # card search loses the whole computers and laptops sold with the card, and
  # every search loses the "busco", "compro" and "cambio" posts of people buying
  # or swapping. One listing at a time, each one's submenu has "Hide this
  # listing", which keeps its id in =wallapop-hidden.json= beside the searches for
  # sixty days. The menu drops a hidden listing at once, as the search results it
  # was drawn from are kept for a quarter of an hour.

  # A listing is kept only when it can reach me. Wallapop returns sellers from the
  # whole country, so one that ships is fine and one that doesn't is a day's drive
  # away -- unless it is near. An item can be marked shippable while its seller has
  # turned shipping off, so both flags have to be set for it to count as shipped.
  # ~pickup~, a ~latitude~, ~longitude~ and ~km~, is how near is near enough to
  # collect by hand; the menu marks those listings "a recoger", and the searches are
  # centred on it. The seed leaves it out, as it says where I live, and without it
  # nothing pickup-only is shown.

  # ~countries~, at the top level or on a product, says which Wallapops a search
  # runs on; without it, Spain alone. A Spanish search already returns Portuguese
  # sellers, but an Italian one has to be asked for, and Wallapop ships between
  # Spain and Italy under the same buyer protection, at a flat 50 EUR on anything
  # over about 650. The menu tags a seller outside Spain with its country, and the
  # "Buscar" rows open each country's own site.

  home.activation.wallapopSearches = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    _wl="${config.home.homeDirectory}/.config/swiftbar/wallapop-searches.json"
    if [ ! -e "$_wl" ]; then
      run mkdir -p "$(dirname "$_wl")"
      run cp ${./plugins/wallapop-searches.json} "$_wl"
      run chmod 644 "$_wl"
    fi
  '';

  # The plugin itself is a real file, copied rather than symlinked,...

  # The plugin itself is a real file, copied rather than symlinked, because
  # SwiftBar identifies a menu bar item by its *resolved* path. A store symlink
  # changes hash whenever the script does, so every rebuild would look like a
  # brand-new item: it loses its position in the bar, gets re-hidden by a menu
  # bar manager, and leaves a stale NSStatusItem preference behind each time.
  # A two-line shim at a fixed path never changes, so the identity is stable and
  # the logic still lives in the store.

  home.activation.swiftbarPlugin = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p "${pluginDir}"
        # Written with cat, not `install /dev/stdin`: this profile's install is GNU
        # coreutils, which refuses that with "replaced while being copied". It failed
        # silently and left no plugin at all, so SwiftBar showed its own icon.
        cat > "${pluginDir}/status.30s.sh" <<'SHIM'
    #!/bin/sh
    exec "$HOME/.config/swiftbar/lib/status.sh"
    SHIM
        run chmod 755 "${pluginDir}/status.30s.sh"
  '';

  # Point SwiftBar at the managed directory so the plugins are whatever...

  # Point SwiftBar at the managed directory so the plugins are whatever this
  # module says they are, not whatever got dragged in.

  targets.darwin.defaults."com.ameba.SwiftBar" = {
    PluginDirectory = pluginDir;
    SwiftBarLaunchAtLogin = true;
    MakePluginExecutable = true;
  };
}
