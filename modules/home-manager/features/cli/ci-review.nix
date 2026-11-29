# The forge side

# =ci-review= (=ci-review.sh=) answers every call with one JSON document, in
# the same shapes for either forge, so the mod holds no forge knowledge and the
# helper can be tried from a terminal: =ci-review list .= in a checkout. It
# reads the forge, the host and the project from the folder's =origin=.

# - GitLab: =list= is one GraphQL query for the forty pipelines with their
#   commit titles, users and requests; =show= reads the pipeline, its commit and
#   all its jobs, retried ones included, keeping each job's latest attempt and
#   counting the others; stages come in the order their first job was made.
# - GitHub: =list= is the repository's workflow runs; =show= the run and its
#   latest jobs, grouped into stages by the workflow name a reusable workflow
#   puts before " / ".
# - Statuses come back as one set of words for both: created, pending,
#   running, success, failed, canceled, skipped, manual or scheduled.

{ pkgs, ... }:
let
  ciReview = pkgs.writeShellApplication {
    name = "ci-review";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gh
      pkgs.git
      pkgs.glab
      pkgs.gnused
      pkgs.jq
    ];
    bashOptions = [
      "nounset"
      "pipefail"
    ];
    text = builtins.readFile ./ci-review.sh;
  };
in
{
  home.packages = [ ciReview ];

  home.file.".config/herdr-app/mods/ci" = {
    source = ./herdr-app/ci;
    recursive = true;
  };
}
