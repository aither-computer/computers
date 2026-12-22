# The NixOS module of an aither machine. mkCluster sets aither.cluster and
# aither.name. The roles of the machine in cluster.toml select the parts.
{ self, disko }:
{
  config,
  lib,
  ...
}:
{
  imports = [
    disko.nixosModules.disko
    ./base.nix
    ./disks.nix
    ./gpu.nix
    ./notebook.nix
    ./share.nix
    ./tailscale.nix
  ];

  options.aither = {
    cluster = lib.mkOption {
      type = lib.types.raw;
      description = "The cluster, as lib.readCluster returns it from cluster.toml.";
    };
    name = lib.mkOption {
      type = lib.types.str;
      description = "The name of this machine in the cluster.";
    };
    machine = lib.mkOption {
      type = lib.types.raw;
      readOnly = true;
      default = config.aither.cluster.machines.${config.aither.name};
      defaultText = lib.literalExpression "config.aither.cluster.machines.\${config.aither.name}";
      description = "This machine in the cluster: its address, roles and disks.";
    };
  };

  config.nixpkgs.overlays = [ self.overlays.default ];
}
