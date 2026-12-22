# The VM test

On x86-64 Linux with KVM, run `nix build .#notebook-vm -L` to boot the
notebook service, execute Iris over authenticated HTTP, edit it, restart
the service and check that user files and saved runs survive. This test
does not repartition a disk or contact the public cluster.

## Full installer test on macOS

This test installs a cluster of one machine in a QEMU VM on a Mac with
Apple silicon. It uses the real commands: `probe`, `check`, `install`,
`deploy`, `status`, `ssh` and `notebook`. The VM is an `aarch64-linux`
machine, and it builds its own system, so the Mac needs no Linux builder.

Run it after a change to the install or the deploy path.

## Prepare

1. Get QEMU and the NixOS installer of the same nixpkgs:

   ```sh
   nix build --no-link --print-out-paths nixpkgs#qemu
   curl -LO https://channels.nixos.org/nixos-unstable/latest-nixos-minimal-aarch64-linux.iso
   ```

2. Make a disk and a copy of the UEFI variables (`$Q` is the QEMU path):

   ```sh
   $Q/bin/qemu-img create -f qcow2 disk.qcow2 40G
   cp $Q/share/qemu/edk2-arm-vars.fd vars.fd && chmod u+w vars.fd
   ```

3. Start the VM. The serial console goes to `serial.log`, and
   `serial.sock` takes input. The host port 2222 goes to the port 2222 of
   the VM, because the test cluster sets `ssh_port = 2222`.

   ```sh
   $Q/bin/qemu-system-aarch64 \
     -machine virt -accel hvf -cpu host -smp 4 -m 8192 \
     -drive if=pflash,format=raw,readonly=on,file=$Q/share/qemu/edk2-aarch64-code.fd \
     -drive if=pflash,format=raw,file=vars.fd \
     -drive if=none,id=hd0,file=disk.qcow2,format=qcow2 \
     -device virtio-blk-pci,drive=hd0,serial=aither-vm-disk,bootindex=1 \
     -drive if=none,id=cd0,media=cdrom,file=nixos.iso,readonly=on \
     -device virtio-scsi-pci -device scsi-cd,drive=cd0,bootindex=2 \
     -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:2222 \
     -device virtio-net-pci,netdev=n0 \
     -chardev socket,id=ser0,path=serial.sock,server=on,wait=off,logfile=serial.log \
     -serial chardev:ser0 -display none
   ```

4. On the console of the installer (it logs in as `nixos`), set a
   password, start a second SSH server on port 2222, and open that port
   in the firewall of the installer. Use a new password for each test,
   and do not write it in this repository.

   ```sh
   passwd
   sudo $(command -v sshd) -p 2222
   sudo iptables -I INPUT -p tcp --dport 2222 -j ACCEPT
   ```

   To type on the console from a script, connect to `serial.sock` (for
   example with a small Python script) and send each line.

## Run

Make a cluster directory with the local checkout as its input:

```sh
computers init vm-cluster && cd vm-cluster
# flake.nix: inputs.computers.url = "path:/path/to/computers";
```

`cluster.toml`:

```toml
[machines.vm]
address = "127.0.0.1"
ssh_port = 2222
roles = ["main", "worker"]
system = "aarch64-linux"
disk = "/dev/disk/by-id/virtio-aither-vm-disk"
```

Then:

```sh
computers probe nixos@127.0.0.1 --ssh-port 2222   # type the password of step 4
computers check
computers --ssh-port 2222 --yes install vm   # the installer listens on 2222 here
computers status
computers deploy        # after a change, for example of timezone
computers notebook      # then open the address that it prints
```

## Expected

- `probe` copies the key and shows the disk
  `/dev/disk/by-id/virtio-aither-vm-disk`.
- `check` shows `ok` in the SSH column.
- `install` ends with "vm is installed and its configuration is active".
- `status` shows the state `running` and the configuration `current`.
- After a change and `deploy`, `status` shows `current` again.
- A second `deploy` with no change makes no new generation.
- Through the tunnel of `notebook`, `iris.py` loads and its Python cells
  can read `iris.csv` and run `aither`. Edit the notebook, save it and
  deploy again. The edit stays.

## The last run

2026-11-26, nixpkgs 2786a2a7, on an M4 Mac: all the items above passed.
`install` took 1 minute 43 seconds (the VM got most packages from the
NixOS cache). The cell `def main() -> U32: (6 * 7 : U32)` returned 42 in
0.8 seconds through the tunnel.
