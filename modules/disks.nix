# The disks of a machine, for disko. The install ERASES each disk here: the
# system disk and the data disks. After the install, the disks mount by
# partition label, so a change of the device names does no harm.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.aither) machine;

  dataDisk =
    i: device:
    lib.nameValuePair "data${toString i}" {
      type = "disk";
      inherit device;
      content = {
        type = "gpt";
        partitions.data = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "xfs";
            mountpoint = "/var/lib/aither/disk-${toString i}";
            # A failed data disk does not stop the boot.
            mountOptions = [
              "noatime"
              "nofail"
            ];
          };
        };
      };
    };
in
{
  disko.devices.disk = {
    system = {
      type = "disk";
      device = machine.disk;
      content = {
        type = "gpt";
        partitions =
          lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86 {
            # GRUB on a BIOS machine needs this small partition.
            bios = {
              size = "1M";
              type = "EF02";
              priority = 1;
            };
          }
          // {
            esp = {
              size = "1G";
              type = "EF00";
              priority = 2;
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "filesystem";
                format = "ext4";
                mountpoint = "/";
              };
            };
          };
      };
    };
  }
  // lib.listToAttrs (lib.imap0 dataDisk machine.dataDisks);
}
