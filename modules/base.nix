# Each machine of the cluster gets this part, for all roles.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  inherit (config.aither) cluster machine;
  isIPv4 = s: builtins.match "[0-9]{1,3}(\\.[0-9]{1,3}){3}" s != null;
  x86 = pkgs.stdenv.hostPlatform.isx86;
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  system.stateVersion = cluster.stateVersion;

  # GRUB boots UEFI machines and, on x86, BIOS machines. The removable EFI
  # path needs no NVRAM entry. On x86, disko adds the system disk to the
  # GRUB devices because of its BIOS boot partition (disks.nix).
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
    devices = lib.mkIf (!x86) [ "nodev" ];
  };

  # There is no hardware scan. The initrd gets the drivers for most disks
  # and network cards, so one configuration boots on most machines.
  hardware.enableAllHardware = true;
  hardware.cpu.intel.updateMicrocode = lib.mkDefault x86;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault x86;

  networking.hostName = config.aither.name;
  networking.useDHCP = lib.mkDefault true;
  # Each machine knows the other machines by name.
  networking.hosts = lib.listToAttrs (
    map (m: lib.nameValuePair m.address [ m.name ]) (
      lib.filter (m: isIPv4 m.address) (lib.attrValues cluster.machines)
    )
  );

  time.timeZone = cluster.timezone;
  # Clocks that agree are necessary for the logs, and later for consensus.
  services.chrony.enable = true;

  services.openssh = {
    enable = true;
    ports = [ machine.sshPort ];
    openFirewall = true;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  users.users.root.openssh.authorizedKeys.keys = cluster.sshKeys;

  # The service user of aither. The uid is the same on each machine, so the
  # owner of a file on the shared directory is the same on each machine.
  users.users.aither = {
    isSystemUser = true;
    uid = 900;
    group = "aither";
    home = "/var/lib/aither";
    description = "aither services";
  };
  users.groups.aither.gid = 900;

  systemd.tmpfiles.settings."10-aither" = {
    "/var/lib/aither".d = {
      user = "aither";
      group = "aither";
      mode = "0755";
    };
  };
  # The secrets are not in /var/lib/aither: the user aither owns that
  # directory, and the owner of a directory can replace its entries.
  systemd.tmpfiles.settings."10-aither-secrets"."/var/lib/aither-secrets".d = {
    user = "root";
    group = "root";
    mode = "0700";
  };

  # All aither services and jobs run in this slice. A Bend compile can grow
  # with no limit (aither research B1-L17). The limit keeps SSH and the
  # system alive.
  systemd.slices.aither = {
    description = "aither services and jobs";
    sliceConfig = {
      MemoryHigh = "80%";
      MemoryMax = "90%";
    };
  };

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "root" ];
    auto-optimise-store = true;
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  environment.systemPackages = [
    config.aither.bend
  ]
  ++ (with pkgs; [
    curl
    git
    htop
    lsof
    pciutils
    rsync
    aither-serve
  ]);

  # The facts of the cluster, for aither programs and for people.
  environment.etc."aither/cluster.json".text = builtins.toJSON cluster;

  # The NixOS manual is large and slow to build. A server does not need it.
  documentation.nixos.enable = false;

  users.motd = "aither cluster ${cluster.name}: ${config.aither.name} (${lib.concatStringsSep ", " machine.roles})\n";
}
