{
  description = "aither computers: install aither on machines that you own, with NixOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Build the pinned source with the same nixpkgs as the machines.
    aither = {
      url = "github:aither-computer/aither";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      disko,
      aither,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f system nixpkgs.legacyPackages.${system});
    in
    {
      # mkCluster turns a cluster directory (cluster.toml) into the outputs
      # of a flake: one nixosConfiguration for each machine, and the CLI.
      lib = import ./lib { inherit self nixpkgs; };

      nixosModules.default = import ./modules { inherit self disko; };

      overlays.default = final: _prev: {
        aither = final.callPackage (aither + "/package.nix") { };
        computers = final.callPackage ./pkgs/computers.nix { template = ./template; };
      };

      packages = forAllSystems (
        system: pkgs:
        let
          ours = self.overlays.default pkgs pkgs;
        in
        {
          inherit (ours) aither computers;
          default = ours.computers;
        }
        # The image of the VMs of an exe.dev cluster. exe.dev runs x86-64.
        // lib.optionalAttrs (system == "x86_64-linux") {
          aither-image = pkgs.callPackage ./pkgs/exe/image.nix {
            inherit (ours) aither;
          };
          notebook-vm = import ./tests/notebook-vm.nix {
            inherit pkgs;
            inherit (ours) aither;
          };
          # The tools of the builder VM: the image registry, and skopeo to
          # push an image to it.
          exe-builder = pkgs.symlinkJoin {
            name = "aither-exe-builder";
            paths = [
              pkgs.distribution
              pkgs.skopeo
            ];
          };
        }
      );

      apps = forAllSystems (
        system: _pkgs: {
          default = {
            type = "app";
            program = lib.getExe self.packages.${system}.computers;
            meta.description = "Install and manage the machines of an aither cluster";
          };
        }
      );

      templates.default = {
        path = ./template;
        description = "An aither cluster: one cluster.toml for all your machines";
      };

      checks = forAllSystems (system: pkgs: import ./tests { inherit self pkgs system; });

      formatter = forAllSystems (_system: pkgs: pkgs.nixfmt-tree);
    };
}
