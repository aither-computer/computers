# The NixOS module of an aither machine. mkCluster sets aither.cluster and
# aither.name. The roles of the machine in cluster.toml select the parts.
{ self, disko }:
{
  config,
  lib,
  pkgs,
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
    bend = lib.mkOption {
      type = lib.types.package;
      default = pkgs.bend2;
      defaultText = lib.literalExpression "pkgs.bend2";
      description = "The Bend toolchain: the pinned bend with clang (and CUDA on an NVIDIA machine).";
    };
  };

  config.nixpkgs.overlays = [ self.overlays.default ];
}
