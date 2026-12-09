# The shared directory /var/lib/aither/shared. The share host (the storage
# machine, or else the main) keeps it and exports it with NFS 4. The other
# machines mount it when a program uses it. In a cluster of one machine, it
# is a plain directory.
{ config, lib, ... }:
let
  inherit (config.aither) cluster;
  dir = "/var/lib/aither/shared";
  host = cluster.machines.${cluster.shareHost};
  isHost = config.aither.name == cluster.shareHost;
  # On a share host with data disks, the data is on the first data disk.
  source = if host.dataDisks != [ ] then "/var/lib/aither/disk-0/shared" else dir;
  clients = lib.filter (m: m.name != cluster.shareHost) (lib.attrValues cluster.machines);
  owned = {
    user = "aither";
    group = "aither";
    mode = "0775";
  };
in
lib.mkMerge [
  (lib.mkIf isHost {
    systemd.tmpfiles.settings."10-aither-shared" = {
      ${source}.d = owned;
    }
    # A link, not a bind mount: a link needs no order with the mount of the
    # data disk.
    // lib.optionalAttrs (source != dir) { ${dir}.L.argument = source; };
  })

  (lib.mkIf (isHost && clients != [ ]) {
    services.nfs.server = {
      enable = true;
      exports = ''
        ${source} ${lib.concatMapStringsSep " " (m: "${m.address}(rw,sync,no_subtree_check)") clients}
      '';
    };
    # NFS 4 needs this one port.
    networking.firewall.allowedTCPPorts = [ 2049 ];
    # With no mount of the first data disk, the export stops. Else the
    # machines would write the shared data to the system disk.
    systemd.services.nfs-server.unitConfig.RequiresMountsFor = lib.mkIf (source != dir) [
      "/var/lib/aither/disk-0"
    ];
  })

  (lib.mkIf (!isHost) {
    boot.supportedFilesystems = [ "nfs" ];
    fileSystems.${dir} = {
      device = "${host.address}:${source}";
      fsType = "nfs4";
      options = [
        "x-systemd.automount"
        "noauto"
        "x-systemd.idle-timeout=600"
        "nofail"
        "_netdev"
      ];
    };
  })
]
