# wol: wake a host through OPNsense

# =wol atlas= wakes atlas from a Mac. A magic packet does not cross a VLAN, and
# atlas sits on its own, so the packet has to leave from OPNsense: =wol= asks the
# firewall's Wake on LAN plugin (=os-wol=) to send it, through its API. Any host
# saved in Services → Wake on LAN can be woken this way, by the description it
# was saved under; =wol= alone lists them.

# It runs on the Macs, which reach OPNsense directly or over the tailnet, so a
# phone with a terminal on either Mac can wake atlas from anywhere.

{
  config,
  lib,
  pkgs,
  user,
  ...
}:
let

  # Three secrets, and nothing until all three are stored

  # The address of OPNsense, the pin of its web certificate, and an API key whose
  # user holds one privilege, "Services: Wake on LAN" -- a leaked key can wake
  # machines and nothing else. All three live in the shared secrets.yaml, stored
  # with =set-secret.sh=, so no address or credential is in this repo.

  # sops-nix fails the whole activation over a declared secret that is missing
  # from the file, and secrets.yaml can lag on one Mac behind the other. So the
  # secrets are declared only once secrets.yaml names all three; its key names
  # are plaintext, which is what lets evaluation check without decrypting.

  secretsYaml = "/Users/${user}/.config/nix-secrets/secrets.yaml";
  names = [
    "opnsense_url"
    "opnsense_pin"
    "opnsense_wol_auth"
  ];
  storedKeys =
    if builtins.pathExists secretsYaml then
      map (line: lib.head (lib.splitString ":" line)) (
        lib.splitString "\n" (builtins.readFile secretsYaml)
      )
    else
      [ ];
  stored = lib.all (name: lib.elem name storedKeys) names;

  # The command

  # OPNsense serves its own self-signed certificate, which no Mac trusts, so curl
  # skips the chain and checks the certificate's public key against the stored pin
  # instead: a different key on that address is refused. If OPNsense ever makes a
  # new certificate, the error says so, and the pin is stored again.

  # The key reaches curl through a config on stdin rather than =-u=, which would
  # put it in the process list.

  # OPNsense refuses about one API connection in six outright, a few milliseconds
  # in, while its web pages load every time. A refused connection never sent the
  # request, so curl retries it, a second apart, even for the call that wakes a
  # host: nothing has been asked of OPNsense yet when it is refused.

  wol = pkgs.writeShellApplication {
    name = "wol";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      dir=/var/run/secrets
      for name in ${lib.concatStringsSep " " names}; do
        if [ ! -r "$dir/$name" ]; then
          echo "wol: $dir/$name is missing. Store it with ~/.config/nix-secrets/set-secret.sh $name, then rebuild." >&2
          exit 1
        fi
      done
      url=$(cat "$dir/opnsense_url")
      pin=$(cat "$dir/opnsense_pin")

      api() {
        local out rc=0
        out=$(printf 'user = "%s"\n' "$(cat "$dir/opnsense_wol_auth")" |
          curl --config - --silent --show-error --fail-with-body --max-time 15 \
            --retry 4 --retry-delay 1 --retry-connrefused \
            --insecure --pinnedpubkey "$pin" "$@") || rc=$?
        if [ "$rc" = 90 ]; then
          echo "wol: OPNsense's certificate is not the pinned one. If OPNsense made a new one, store its pin again as opnsense_pin." >&2
        elif [ "$rc" != 0 ]; then
          echo "wol: the OPNsense API failed (curl $rc): $out" >&2
        fi
        printf '%s' "$out"
        return "$rc"
      }

      hosts=$(api "$url/api/wol/wol/searchHost")

      if [ $# -eq 0 ]; then
        echo "usage: wol <host>, one of:"
        jq -r '.rows[] | "  \(.descr)"' <<<"$hosts"
        exit 0
      fi

      want=$1
      uuid=$(jq -r --arg want "$want" \
        '[.rows[] | select((.descr | ascii_downcase) == ($want | ascii_downcase))] | if length == 1 then .[0].uuid else empty end' \
        <<<"$hosts")
      if [ -z "$uuid" ]; then
        echo "wol: no single host saved as \"$want\" in OPNsense. Saved:" >&2
        jq -r '.rows[] | "  \(.descr)"' <<<"$hosts" >&2
        exit 1
      fi

      result=$(api -H 'Content-Type: application/json' -d "{\"uuid\": \"$uuid\"}" "$url/api/wol/wol/set")
      if [ "$(jq -r '.error_msg // empty' <<<"$result")" != "" ]; then
        echo "wol: OPNsense could not send it: $(jq -r .error_msg <<<"$result")" >&2
        exit 1
      fi
      echo "wol: OPNsense sent the magic packet to $want."
    '';
  };
in
{
  environment.systemPackages = [ wol ];

  sops.secrets = lib.mkIf (config.features.security.sops.enable && stored) (
    lib.genAttrs names (_: {
      owner = user;
    })
  );
}
