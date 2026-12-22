# claude-code: a newer release than nixpkgs carries

# nixpkgs builds Claude Code from Anthropic's own release manifest: a version
# and, for each platform, the name and SHA-256 of a zstd-compressed binary under
# =downloads.claude.ai/claude-code-releases/<version>/<platform>/=. The package
# takes that manifest as an argument, so a newer release needs nothing but a
# newer manifest; the wrapper, the sandbox tools and the version check stay
# nixpkgs' own.

# The pin below holds the three platforms these hosts run on. Its entries come
# from =https://downloads.claude.ai/claude-code-releases/<version>/manifest.zst.json=,
# and =…/claude-code-releases/latest= names the newest version.

# The pin applies only while nixpkgs' own version is older, so once
# =nixpkgs-unstable= catches up, every host goes back to nixpkgs' package by
# itself, and this overlay can be deleted.

_final: prev:
let
  manifest = {
    version = "2.1.356";
    platforms = {
      darwin-arm64 = {
        binary = "claude.zst";
        checksum = "bdcee01842e850a1acf925be3c528757ff201ee26e5d851c6c7ddaf51f6de6e7";
      };
      linux-arm64 = {
        binary = "claude.zst";
        checksum = "efaaad804861f53dcf649b495eebfd00af446890d84d73c34cd7ef10e415d375";
      };
      linux-x64 = {
        binary = "claude.zst";
        checksum = "5639b2e67d1ff634097a6d600113d422f326afb2ee7d0a0b47f5b565d97aa4dd";
      };
    };
  };
in
{
  claude-code =
    if prev.lib.versionOlder prev.claude-code.version manifest.version then
      prev.claude-code.override { inherit manifest; }
    else
      prev.claude-code;
}
