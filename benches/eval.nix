# The evaluations that users wait for, for the benchmarks of codspeed.yml.
# `nix eval --file benches/eval.nix <attr>` evaluates one of them:
#
# - cluster.<example>: read and check a cluster.toml of tests/clusters. The
#   CLI does this on each command (`nix eval --json .#cluster`).
# - nixos.<example>.<machine>: the system of one machine, as a deploy
#   evaluates it (`nixos-rebuild`). The derivation path forces the whole
#   NixOS configuration; nothing is built.
# - disko.<example>.<machine>: the disk script of an install.
# - image: the image of the VMs of an exe.dev cluster.
let
  flake = builtins.getFlake (toString ./..);
  inherit (flake.inputs.nixpkgs) lib;

  examples = lib.mapAttrs' (
    file: _:
    lib.nameValuePair (lib.removeSuffix ".toml" file) (
      flake.lib.mkClusterWith {
        toml = builtins.fromTOML (builtins.readFile ../tests/clusters/${file});
      }
    )
  ) (builtins.readDir ../tests/clusters);

  drvPath = drv: builtins.unsafeDiscardStringContext drv.drvPath;
in
{
  cluster = lib.mapAttrs (_: example: builtins.toJSON example.cluster) examples;
  nixos = lib.mapAttrs (
    _: example: lib.mapAttrs (_: c: drvPath c.config.system.build.toplevel) example.nixosConfigurations
  ) examples;
  disko = lib.mapAttrs (
    _: example:
    lib.mapAttrs (_: c: drvPath c.config.system.build.diskoScript) example.nixosConfigurations
  ) examples;
  image = drvPath flake.packages.x86_64-linux.aither-image;
}
