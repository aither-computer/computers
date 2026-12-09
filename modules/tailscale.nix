# Tailscale, when cluster.toml has [tailscale] enable = true. At the first
# start, the machine logs in with the key in
# /var/lib/aither-secrets/tailscale.key. The CLI copies that file from
# secrets/tailscale.key in the cluster directory.
{ config, lib, ... }:
let
  inherit (config.aither.cluster) tailscale;
in
lib.mkIf tailscale.enable {
  services.tailscale = {
    enable = true;
    openFirewall = true;
    authKeyFile = "/var/lib/aither-secrets/tailscale.key";
    extraUpFlags = [
      "--hostname=${config.aither.name}"
    ]
    ++ lib.optional (
      tailscale.tags != [ ]
    ) "--advertise-tags=${lib.concatStringsSep "," tailscale.tags}";
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];
}
