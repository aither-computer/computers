{ self, nixpkgs }:
let
  inherit (nixpkgs) lib;

  readCluster = import ./cluster.nix { inherit lib; };

  # The outputs of a cluster flake, from the parsed cluster.toml and the
  # extra NixOS modules of the cluster directory.
  mkClusterWith =
    {
      toml,
      # A function from the name of a machine to its extra modules.
      extraModules ? _name: [ ],
    }:
    let
      cluster = readCluster toml;
      nixos =
        name: machine:
        lib.nixosSystem {
          modules = [
            self.nixosModules.default
            {
              aither.cluster = cluster;
              aither.name = name;
              nixpkgs.hostPlatform = machine.system;
            }
          ]
          ++ extraModules name;
        };
    in
    {
      # The CLI reads this with `nix eval --json .#cluster`.
      inherit cluster;
      # exe.dev VMs run the aither image, not NixOS.
      nixosConfigurations = lib.optionalAttrs (cluster.backend == "nixos") (
        lib.mapAttrs nixos cluster.machines
      );
      # The builder VM of an exe.dev cluster builds the image of this pin.
      packages.x86_64-linux = lib.optionalAttrs (cluster.backend == "exe") {
        inherit (self.packages.x86_64-linux) aither-image exe-builder;
      };
      inherit (self) apps;
      devShells = lib.mapAttrs (system: packages: {
        default = nixpkgs.legacyPackages.${system}.mkShellNoCC { packages = [ packages.computers ]; };
      }) self.packages;
    };
in
{
  inherit readCluster mkClusterWith;

  # The outputs of a cluster flake. In the flake.nix of a cluster directory:
  #
  #   outputs = { computers, ... }: computers.lib.mkCluster ./.;
  #
  # The directory has cluster.toml, and it can have machines/all.nix (extra
  # NixOS configuration for each machine) and machines/<name>.nix (for one
  # machine).
  mkCluster =
    root:
    let
      extra =
        file: lib.optional (builtins.pathExists (root + "/machines/${file}")) (root + "/machines/${file}");
    in
    mkClusterWith {
      toml = builtins.fromTOML (builtins.readFile (root + "/cluster.toml"));
      extraModules = name: extra "all.nix" ++ extra "${name}.nix";
    };
}
