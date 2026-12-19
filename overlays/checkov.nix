# checkov: skips the one secrets test that times itself

# checkov is never in the binary cache. It pulls in python-ecdsa, which nixpkgs
# marks insecure, and Hydra does not build what depends on an insecure package,
# so every host compiles checkov and runs its test suite itself.

# One of those tests, ~test_long_strings_without_azure_hostname_are_evaluated_quickly~
# in =tests/unit/test_secrets.py=, fails the build when scanning a long string
# takes over two seconds. On an idle Mac the whole suite runs in about twenty
# seconds. During =nix-build-all= the host builds hundreds of derivations at once,
# and the same scan took almost five, which failed vulcan's system 46 minutes in.
# nixpkgs already skips a sibling test of the same kind for the same reason
# ("Timing sensitive"), and this one joins it.

_final: prev: {
  checkov = prev.checkov.overridePythonAttrs (old: {
    disabledTests = (old.disabledTests or [ ]) ++ [
      "test_long_strings_without_azure_hostname_are_evaluated_quickly"
    ];
  });
}
