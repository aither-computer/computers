# The checks of `nix flake check`. They evaluate the example clusters in
# clusters/ (all roles, both systems, a GPU, Tailscale) and the wrong files
# in bad/. They build no Linux system, so they also run on macOS.
{
  self,
  pkgs,
  system,
}:
let
  inherit (pkgs) lib;

  read = file: builtins.fromTOML (builtins.readFile file);
  stem = lib.removeSuffix ".toml";

  examples = lib.mapAttrs' (
    file: _: lib.nameValuePair (stem file) (self.lib.mkClusterWith { toml = read ./clusters/${file}; })
  ) (builtins.readDir ./clusters);

  # The evaluation of the system and of the disk script of each machine.
  # This finds wrong options, wrong types and failed assertions.
  derivations =
    cluster:
    lib.mapAttrs (_: c: {
      system = builtins.unsafeDiscardStringContext c.config.system.build.toplevel.drvPath;
      disko = builtins.unsafeDiscardStringContext c.config.system.build.diskoScript.drvPath;
    }) cluster.nixosConfigurations;

  # Each wrong file must stop the evaluation with the error of
  # lib/cluster.nix. A Nix type error is not caught here, and it fails the
  # check: the message for that file is not clear to a user.
  rejected = lib.mapAttrs' (
    file: _:
    let
      result = builtins.tryEval (builtins.deepSeq (self.lib.readCluster (read ./bad/${file})) true);
    in
    lib.nameValuePair (stem file) (
      if result.success then throw "tests/bad/${file}: the check accepts a wrong file" else "rejected"
    )
  ) (builtins.readDir ./bad);

  # Facts about the wiring of the three-machine cluster.
  three = examples.three.nixosConfigurations;
  facts = {
    "the storage machine keeps the shared directory" = examples.three.cluster.shareHost == "vault";
    "the main keeps it when there is no storage machine" = examples.one.cluster.shareHost == "alpha";
    "the storage machine exports the first data disk to the others" =
      lib.hasInfix "/var/lib/aither/disk-0/shared 192.168.1.10(" three.vault.config.services.nfs.server.exports
      && lib.hasInfix "192.168.1.11(" three.vault.config.services.nfs.server.exports;
    "a worker mounts the shared directory" =
      three.beta.config.fileSystems."/var/lib/aither/shared".device
      == "192.168.1.12:/var/lib/aither/disk-0/shared";
    "only the main runs the notebook server" =
      three.alpha.config.systemd.services ? aither-notebook
      && !(three.beta.config.systemd.services ? aither-notebook);
    "only the GPU machine gets the NVIDIA driver" =
      lib.elem "nvidia" three.beta.config.services.xserver.videoDrivers
      && !(lib.elem "nvidia" three.alpha.config.services.xserver.videoDrivers);
    "SSH listens on the port of cluster.toml" = three.beta.config.services.openssh.ports == [ 2222 ];
    "a data disk mounts at disk-<n>" =
      three.vault.config.fileSystems ? "/var/lib/aither/disk-1"
      && three.vault.config.fileSystems."/var/lib/aither/disk-1".fsType == "xfs";
    "an ARM machine has no BIOS boot partition" =
      !(examples.arm.nixosConfigurations.pi.config.disko.devices.disk.system.content.partitions ? bios);
    "the machines know each other by name" =
      three.beta.config.networking.hosts."192.168.1.12" == [ "vault" ];
    "the NFS export stops when the first data disk is not mounted" =
      three.vault.config.systemd.services.nfs-server.unitConfig.RequiresMountsFor == [
        "/var/lib/aither/disk-0"
      ];
    "the secrets are outside the directory of the user aither" =
      three.alpha.config.services.tailscale.authKeyFile == "/var/lib/aither-secrets/tailscale.key"
      &&
        three.alpha.config.systemd.tmpfiles.settings."10-aither-secrets"."/var/lib/aither-secrets".d.user
        == "root";
    "an exe.dev VM is named after its cluster" =
      examples.exe.cluster.machines.worker.vm == "lab-worker"
      && examples.exe.cluster.machines.worker.address == "lab-worker.exe.xyz";
    "an exe.dev VM gets the default size" =
      examples.exe.cluster.machines.storage.cpus == 1
      && examples.exe.cluster.machines.storage.memory == "2GB"
      && examples.exe.cluster.machines.storage.diskSize == "50GB";
    "an exe.dev cluster has no NixOS configuration" = examples.exe.nixosConfigurations == { };
    "the registry of an exe.dev cluster is on its builder" =
      examples.exe.cluster.exe.registry == "lab-build.exe.xyz";
    "the storage VM keeps the shared directory" = examples.exe.cluster.shareHost == "storage";
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) facts);
in
{
  eval =
    if failed != [ ] then
      throw "computers checks failed:\n${lib.concatMapStrings (f: "  - ${f}\n") failed}"
    else
      pkgs.writeText "computers-eval.json" (
        builtins.toJSON {
          examples = lib.mapAttrs (_: derivations) examples;
          inherit rejected;
          facts = lib.attrNames facts;
          # The image of exe.dev VMs: the evaluation only, on each system.
          image = builtins.unsafeDiscardStringContext self.packages.x86_64-linux.aither-image.drvPath;
        }
      );

  # No file of this repository holds a key, a token or the data of a real
  # cluster (CLAUDE.md, "Never sensitive data"). Each pattern has a bracket
  # expression at the place where this file has a bracket, so this file
  # does not match its own patterns.
  no-secrets = pkgs.runCommand "computers-no-secrets" { src = self; } ''
    cd "$src"
    found=0
    if grep -rInE \
      -e '-----BEGIN [A-Z ]*PRIVATE KEY' \
      -e '(ssh-ed25519|ssh-rsa|ssh-dss|ecdsa-sha2-nistp[0-9]+|sk-ssh-ed25519@openssh[.]com|sk-ecdsa-sha2-nistp256@openssh[.]com) AAAA[A-Za-z0-9+/]{20,}' \
      -e 'tskey-[a-z]+-[A-Za-z0-9]{8,}' \
      -e 'gh[pousr]_[A-Za-z0-9]{30,}' \
      -e 'AKIA[0-9A-Z]{16}' \
      -e 'AGE-SECRET-KEY-1[0-9A-Z]{20,}' \
      .; then
      found=1
    fi
    for f in cluster.toml secrets machines .known_hosts; do
      if [ -e "$f" ]; then
        echo "./$f"
        found=1
      fi
    done
    files=$(find . \( -name '*.key' -o -name '*.pem' -o -name 'id_*' -o -name '*.age' \) -print)
    if [ -n "$files" ]; then
      echo "$files"
      found=1
    fi
    if [ "$found" = 1 ]; then
      echo "computers: the files above hold a key, a token or the data of a real cluster. Remove them. See CLAUDE.md, Never sensitive data." >&2
      exit 1
    fi
    touch "$out"
  '';

  # Exercise a clean start, an upgrade with older notebooks and data, and
  # a restart after a user edits the new example.
  workspace =
    let
      inherit (self.packages.${system}) aither;
      firstStart = pkgs.callPackage ../pkgs/aither-notebook.nix { inherit aither; };
    in
    pkgs.runCommand "computers-notebook-workspace" { } ''
      mkdir clean upgrade
      cd clean
      ${firstStart}
      for f in iris.py iris.csv; do
        cmp "$f" "${aither}/share/aither/examples/$f"
        test -w "$f"
      done
      cd ../upgrade
      echo saved > demo.bend
      echo data > iris.csv
      ${firstStart}
      cmp iris.py ../clean/iris.py
      echo edit > iris.py
      ${firstStart}
      test "$(cat demo.bend)" = saved
      test "$(cat iris.csv)" = data
      test "$(cat iris.py)" = edit
      touch "$out"
    '';

  recovery = pkgs.runCommand "computers-exe-recovery" { nativeBuildInputs = [ pkgs.jq ]; } ''
    source ${../pkgs/exe/exe.sh}
    die() { echo "$*" >&2; exit 1; }
    CLUSTER=${lib.escapeShellArg (builtins.toJSON examples.exe.cluster)}
    exe_check_successors '{"vms":[{"vm_name":"lab-main"},{"vm_name":"other-storage-next"}]}'
    for name in lab-storage-next lab-main-next lab-worker-next; do
      inventory=$(jq -nc --arg n "$name" '{vms:[{vm_name:"lab-main"},{vm_name:$n}]}')
      if (exe_check_successors "$inventory") 2>error; then exit 1; fi
      grep -F "unfinished deploy: $name." error
    done
    touch "$out"
  '';

  inherit (self.packages.${system}) computers aither;
}
