# The open NVIDIA kernel module needs a Turing GPU (RTX 20 series) or newer.
{ config, lib, ... }:
lib.mkIf (config.aither.machine.gpu == "nvidia") {
  hardware.graphics.enable = true;
  # This selects the driver. It does not start a graphical desktop.
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    open = true;
    nvidiaSettings = false;
  };

  nixpkgs.config.allowUnfreePredicate = pkg: lib.hasPrefix "nvidia" (lib.getName pkg);
}
