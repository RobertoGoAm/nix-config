# cli pi

# pi is a minimal coding-agent harness: a terminal loop with four tools (read,
# bash, edit, write), sessions kept as files, and extensions, skills and prompt
# templates in TypeScript and Markdown. It speaks to many providers and signs in
# with =/login= inside a session, so nothing here holds a credential.

# The package is nixpkgs' =pi-coding-agent=, which installs the =pi= command.

{ pkgs, ... }:
{
  home.packages = [ pkgs.pi-coding-agent ];
}
