# This file defines overlays

{ inputs, ... }:
{

  # pin-prefs: regenerates the macOS defaults modules from live prefs

  pin-prefs = import ./pin-prefs.nix;

  # check-pins: drift report for the hand-maintained version pins

  check-pins = import ./check-pins.nix;

  # warpd: nixpkgs ships it Linux-only; build it from source on darwin

  warpd = import ./warpd.nix;

  # lit-tangle: regenerates this repo's .nix from the literate org...

  # lit-tangle: regenerates this repo's .nix from the literate org sources.

  lit-tangle = import ./lit-tangle.nix;

  # spotify-ctl: Web API now-playing and controls for the menu bar

  spotify-ctl = import ./spotify-ctl.nix;

  # nix-preflight: prices the next nix-update before it is run

  nix-preflight = import ./nix-preflight.nix;

  # tab-suspender: discards tabs by container on a schedule

  tab-suspender = import ./tab-suspender.nix;

  # browser-gt-extension: the browser half of the Emacs bridge

  browser-gt-extension = import ./browser-gt-extension.nix;

  # container-picker: asks which jar an external link opens in

  container-picker = import ./container-picker.nix;

  # tuicr-colemak: tuicr moves on hnei, as nvim does on a Colemak board

  tuicr-colemak = import ./tuicr-colemak.nix;

  # tuicr-chunks: tuicr marks one edit, or one =V= selection, reviewed

  tuicr-chunks = import ./tuicr-chunks.nix;

  # opengrep: semgrep's rules without a Python to run them

  opengrep = import ./opengrep.nix;

  # checkov: skips the one secrets test that times itself

  checkov = import ./checkov.nix;

  # claude-code: a newer release than nixpkgs carries

  claude-code = import ./claude-code.nix;

  # When applied, the unstable nixpkgs set (declared in the flake...

  # When applied, the unstable nixpkgs set (declared in the flake inputs) will
  # be accessible through 'pkgs.unstable'
  # unstable-packages = final: _prev: {
  #   unstable = import inputs.nixpkgs-unstable {
  #     system = final.system;
  #     config.allowUnfree = true;
  #   };
  # };

}
