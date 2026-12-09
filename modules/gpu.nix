# A machine with gpu = "nvidia" gets the NVIDIA driver and a Bend toolchain
# with CUDA. The open kernel module needs a Turing GPU (RTX 20 series) or a
# newer one.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  nvidia = config.aither.machine.gpu == "nvidia";
  # The driver and the CUDA libraries are not free software. Permit only
  # them: the driver by name, the CUDA libraries by their license.
  permitted =
    pkg:
    let
      licenses = lib.toList (pkg.meta.license or [ ]);
    in
    lib.hasPrefix "nvidia" (lib.getName pkg)
    || (licenses != [ ] && lib.all (l: (l.shortName or "") == "CUDA EULA") licenses);
in
lib.mkIf nvidia {
  aither.bend = pkgs.bend2.override { cudaSupport = true; };

  hardware.graphics.enable = true;
  # This selects the driver. It does not start a graphical desktop.
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    open = true;
    nvidiaSettings = false;
  };

  nixpkgs.config.allowUnfreePredicate = permitted;
}
