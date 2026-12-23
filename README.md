# computers

[![CodSpeed](https://img.shields.io/endpoint?url=https://codspeed.io/badge.json)](https://app.codspeed.io/aither-computer/computers?utm_source=badge)

Install [aither](https://aither.computer) on machines that you own, or on
VMs of [exe.dev](https://exe.dev). One file, `cluster.toml`, lists the
machines and their roles. On your own machines, each machine runs NixOS,
and one command installs it. On exe.dev, one command builds the aither
image and makes the VMs (see [exe.dev](#exedev)). One command applies a
change to all the machines.

```text
 your computer                      your machines (NixOS)
┌──────────────┐   SSH   ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
│ cluster.toml │ ──────► │ main         │ │ worker       │ │ storage      │
│ computers    │         │ notebook     │ │ aither jobs  │ │ data disks   │
└──────────────┘         │ server       │ │ NVIDIA GPU   │ │              │
                         └──────┬───────┘ └──────┬───────┘ └──────┬───────┘
                                └── /var/lib/aither/shared (NFS 4) ┘
```

A cluster can have one machine or many. Exactly one machine is the main,
and one or more machines are workers. A storage machine is optional. One
machine can have more than one role.

## Roles

| Role | Count | What the machine gets |
| --- | --- | --- |
| `main` | 1 | The aither notebook server. It listens on `127.0.0.1:8888`; `computers notebook` opens an SSH tunnel to it. With no storage machine, the main also keeps the shared directory. |
| `worker` | 1 or more | Runs jobs with `aither run`. With `gpu = "nvidia"` the machine also gets the NVIDIA driver. |
| `storage` | 0 or 1 | The data disks (XFS, at `/var/lib/aither/disk-<n>`) and the shared directory on the first data disk. |

Each machine also gets:

- NixOS, from the `nixos-unstable` pin of this repository.
- SSH on the port of `cluster.toml`, for root, with keys only.
- The user `aither` (uid 900, no login) and `/var/lib/aither`.
- One Rust binary on the `PATH`: `aither run`, `aither serve`,
  `aither console` and `aither notebook`. The package includes Python 3
  for notebook cells.
- The slice `aither.slice`: aither services and jobs can use up to 90 % of
  the memory, leaving room for SSH.
- `/var/lib/aither/shared`: the shared directory. The share host exports it
  with NFS 4, and the other machines mount it when a program uses it.
- `/etc/aither/cluster.json`: the cluster, for aither programs.
- Time sync (chrony). Tailscale if `cluster.toml` asks for it.

## Start

You need Nix with flakes on your computer (macOS or Linux) and an SSH key.

1. Make a cluster directory. `init` puts your SSH public key in
   `cluster.toml`.

   ```sh
   nix run github:aither-computer/computers -- init my-cluster
   cd my-cluster
   ```

2. Start each machine from the
   [NixOS minimal installer](https://nixos.org/download/#nixos-iso) on a
   USB stick. On the machine, set a password and find the address:

   ```sh
   passwd
   ip -brief address
   ```

3. Show the disks and the hardware of each machine. `probe` asks for the
   password one time and copies your SSH key to the installer.

   ```sh
   nix run . -- probe nixos@192.168.1.37
   ```

4. Write each machine in `cluster.toml`. `probe` prints a table to start
   from. Give each machine a fixed address, for example with a DHCP
   reservation in your router.

5. Check the file, the configurations and the SSH access:

   ```sh
   nix run . -- check
   ```

6. Install each machine.

   > **WARNING:** The install erases all the data on the `disk` and the
   > `data_disks` of the machine.

   ```sh
   nix run . -- install alpha
   ```

7. Open the notebook:

   ```sh
   nix run . -- notebook
   ```

After a change to `cluster.toml` or to `machines/*.nix`, apply it:

```sh
nix run . -- deploy
```

A machine that runs an other Linux with SSH as root does not need the USB
stick: `install` starts the NixOS installer on it with kexec. The machine
then needs access to the internet. If its SSH port is not 22, give the port
with `--ssh-port`.

Before the erase, `install` logs in to the machine, shows its host name and
the size and model of each disk, and asks you to type the name of the
machine. It stops if a disk is not there, or if the machine is an aither
machine with an other name (for example, after a change of addresses).

Each cluster directory has a `README.md` (from
[`template/README.md`](template/README.md)) that explains its files, its
commands and the updates.

## cluster.toml

```toml
name = "home"
state_version = "26.11"        # the release of the first install; do not change it
timezone = "Europe/Berlin"
ssh_keys = ["ssh-ed25519 AAAA... you@laptop"]

[machines.alpha]
address = "192.168.1.10"
roles = ["main", "worker"]
disk = "/dev/disk/by-id/nvme-Samsung_SSD_980_1TB_S64DNX0R123456"

[machines.vault]
address = "192.168.1.12"
roles = ["storage"]
disk = "/dev/disk/by-id/ata-Samsung_SSD_870_EVO_250GB_S6PENL0T123456"
data_disks = ["/dev/disk/by-id/ata-WDC_WD40EFRX-68N32N0_WD-WCC7K1234567"]
```

| Key | Default | Meaning |
| --- | --- | --- |
| `name` | `"aither"` | The name of the cluster. |
| `state_version` | (required) | The NixOS release of the first install (`system.stateVersion`). |
| `timezone` | `"UTC"` | The time zone of each machine. |
| `ssh_keys` | (required) | The SSH public keys that can log in as root. |
| `[machines.<name>]` | (one or more) | A machine. The name is its host name: lowercase letters, digits and `-`. |
| `address` | (required) | The host name or the IPv4 address that your computer and the other machines use. |
| `ssh_port` | `22` | The SSH port of the installed machine. To change it later, deploy with `--ssh-port <old port>`. |
| `roles` | (required) | One or more of `main`, `worker` and `storage`. |
| `disk` | (required) | The system disk. The install erases it. Use a path in `/dev/disk/by-id/`. |
| `data_disks` | `[]` | More disks for data. The install erases them. After the install, do not remove or reorder them. |
| `system` | `"x86_64-linux"` | `x86_64-linux` or `aarch64-linux`. |
| `gpu` | `"none"` | `none` or `nvidia` (a Turing GPU or newer). |
| `[tailscale]` `enable` | `false` | Tailscale on each machine. Put an auth key in `secrets/tailscale.key` before the install. |
| `[tailscale]` `tags` | `[]` | The tags that each machine advertises, for example `["tag:aither"]`. |

`check` lists all the errors in the file at one time. For more NixOS
configuration, see [`template/machines/README.md`](template/machines/README.md).

## Commands

| Command | What it does |
| --- | --- |
| `init [dir]` | Makes a new cluster directory with your SSH key in it. |
| `check` | Checks `cluster.toml`, evaluates each configuration, and tests the SSH access. |
| `probe [user@]address` | Shows the CPU, the memory, the disks and the GPU of a machine, and a table for `cluster.toml`. |
| `install <machine>...` | Erases the disks of each machine and installs it (nixos-anywhere and disko). |
| `deploy [machine...]` | Applies the configuration to the machines, all at the same time. `--boot` activates it at the next start. |
| `status [machine...]` | Shows the state of each machine and if its configuration is current. |
| `ssh <machine> [command]` | Opens a shell as root, or runs a command. |
| `notebook` | Opens an SSH tunnel to the notebook server and prints its address. |
| `update` | Gets the newest computers, with its versions of NixOS and aither. Run `deploy` after it. |

`--dry-run` shows the commands of `install` and `deploy` and does not run
them.

## Notebooks and runs

Open `iris.py` with `computers notebook`. The Python cells can run the
same `aither` commands as a shell. For example, in the notebook directory:

```sh
aither run iris.csv --target target --runs runs
aither serve --runs runs --port 8200
```

The server listens on `127.0.0.1:8200` on that machine. The exe.dev
dashboard does not proxy it.

The notebook directory is `/var/lib/aither/workspace/notebooks/` on NixOS
and `/var/lib/aither/shared/workspace/notebooks/` on exe.dev. The server
copies `iris.py` and `iris.csv` only when missing. On an upgrade your
edits, data and older `.bend` files stay in place. The new server runs
Python notebooks, not `.bend` files.

## How it works

- **Install.** [nixos-anywhere](https://github.com/nix-community/nixos-anywhere)
  partitions the disks with [disko](https://github.com/nix-community/disko),
  installs NixOS and starts the new system. GRUB boots UEFI machines and,
  on x86, BIOS machines.
- **Deploy.** `nixos-rebuild` evaluates the configuration on your computer.
  Each machine builds its own system. Thus your computer needs no Linux
  builder, also on macOS.
- **Versions.** The `flake.lock` of the cluster directory pins this
  repository. This repository pins nixpkgs, disko and aither, as one set
  that passed the checks. `update` in a cluster directory moves to the
  newest computers, and `deploy` applies its set. To give the clusters a
  newer aither or NixOS, run `nix flake update aither` (or `nixpkgs`) here,
  run the checks, and merge.
- **Updates.** The machines do not update themselves. A deploy builds the
  new system on each machine, switches to it (only the changed services
  restart), and makes it a new NixOS generation. The data in
  `/var/lib/aither` stays, and no disk is formatted. A new kernel runs
  after a restart. `nixos-rebuild switch --rollback --no-reexec` on a
  machine returns to its previous generation.
- **Secrets.** The files in `secrets/` (not in git) go to
  `/var/lib/aither-secrets/` (owner root, mode 0600) at each install and
  deploy. That directory is not in `/var/lib/aither`, because the user
  `aither` owns `/var/lib/aither` and could replace its entries.
- **SSH.** The CLI and the tools use the `ssh` of nixpkgs. It ignores the
  macOS option `UseKeychain` in `~/.ssh/config`. Before an install or a
  deploy, the CLI stops if `ssh_keys` has no key that your computer offers
  (`ssh -G` and the agent), so a change cannot lock you out.
- **Hardware.** There is no hardware scan. The initrd has the drivers for
  most disks (`hardware.enableAllHardware`). The system loads the network
  drivers after the start.

## exe.dev

[exe.dev](https://exe.dev) gives VMs that boot a container image, with
HTTPS for each VM. A cluster with `backend = "exe"` runs there. NixOS
cannot run on these VMs (exe.dev gives the kernel), so the VMs run the
aither image: [exeuntu](https://github.com/boldsoftware/exeuntu) (Ubuntu,
systemd, SSH, Tailscale) with layers from Nix. The layers hold the same
pinned `aither` package, examples and Python runtime as a NixOS machine.

```text
 your computer          exe.dev
┌──────────────┐  SSH  ┌───────────────────────────┐
│ cluster.toml │ ────► │ aither-build              │  Nix, the registry
│ computers    │       │ builds the aither image   │
└──────────────┘       └─────────────┬─────────────┘
                                     │ new --image=aither-build.exe.xyz/aither:<tag>
        ┌────────────────────────────┼───────────────────────────┐
┌───────┴───────┐            ┌───────┴───────┐           ┌───────┴───────┐
│ aither-main   │            │ aither-worker │           │ aither-storage│
│ notebook      │            │ aither jobs   │           │ shared dir    │
└───────┬───────┘            └───────┬───────┘           └───────┬───────┘
        └──── /var/lib/aither/shared (NFS 4 over Tailscale) ─────┘
```

```toml
name = "aither"            # the VMs are aither-<machine>.exe.xyz
backend = "exe"

[exe]
builder = "aither-build"   # the VM that builds the image and keeps it

[machines.main]
roles = ["main"]

[machines.worker]
roles = ["worker"]
cpus = 2
memory = "4GB"

[machines.storage]
roles = ["storage"]
disk_size = "50GB"

[tailscale]
enable = true
```

| Key | Default | Meaning |
| --- | --- | --- |
| `backend` | `"nixos"` | `"nixos"` (machines that you own) or `"exe"` (exe.dev VMs). |
| `[exe]` `builder` | (required) | The name of the builder VM. Its registry is `https://<builder>.exe.xyz/`. |
| `[machines.<name>]` `cpus` | `1` | The vCPUs of the VM. |
| `[machines.<name>]` `memory` | `"2GB"` | The memory of the VM, 2GB or more. |
| `[machines.<name>]` `disk_size` | `"20GB"` | The disk of the VM. |

An exe cluster has no `state_version`, `ssh_keys`, `address` or disks:
the VMs take the SSH keys of your exe.dev account. The name of the
cluster is a part of each VM name, and VM names are global on exe.dev.
exe.dev VMs have no private network, so a cluster of two or more VMs
needs `[tailscale]` and `secrets/tailscale.key`.

```sh
nix run . -- check      # the file, your exe.dev access, the VMs
nix run . -- builder    # make the builder VM: Nix and the registry
nix run . -- deploy     # build the image, then make or replace each VM
nix run . -- status     # VM state, tailnet address, notebook, image
nix run . -- notebook   # the addresses of the console and the notebook
nix run . -- share someone@example.com   # let a person open them
nix run . -- share link                  # or each person with a new link
```

- **Deploy.** The CLI copies the cluster flake with its inputs to the
  builder (`nix flake archive`). The builder builds the image and pushes
  it to its registry; the tag is the hash of the image. For each machine,
  the CLI makes `<vm>-next` from the image, and the VM joins the tailnet.
  The CLI then stops the old notebook and the old NFS server, copies the
  shared directory to the new share host, starts the roles
  (`aither-node apply`: the share host first), and replaces each old VM
  (`rm <vm>`, `rename <vm>-next <vm>`).
- **Interrupted deploy.** Even a partial deploy stops if a cluster VM
  still has a `-next` replacement. Do not delete it blindly: the main
  may already be saving notebooks and runs there. Stop writers, check
  the active share on the main with `findmnt /var/lib/aither/shared`,
  and back up both copies. Reconcile changes and finish any interrupted
  rename, or move the unused VMs aside, before retrying.
- **Roles.** The image has the units of all roles. `aither-node` (in
  `pkgs/exe/`) reads `/etc/aither/node.json` and enables the units that
  the roles of the VM need. The notebook workspace is on the shared
  directory, so the notebooks stay when the main VM is replaced.
- **Console and notebook.** The main runs `aither console` (the dashboard
  of the cluster) on `127.0.0.1:8100` and `aither notebook` on
  `127.0.0.1:8888`. nginx on `127.0.0.1:8000` sends `/` to the console
  and `/notebook/` to the notebook. The HTTPS proxy of exe.dev gives port
  8000 at `https://<cluster>-<main>.exe.xyz/`. The main is always
  private: each user logs in to exe.dev, and the console and the notebook
  check no token (`--open`). `share` gives a person (by email) or each
  person with a link access; `share remove` takes it back. The deploy
  writes the facts of the console (`/etc/aither/console.csv`): the
  cluster, the image, the machines with their tailnet addresses and the
  installed version of `aither`.
- **Size.** The VMs of an exe.dev team share the CPU and memory of the
  team. The builder has 1 vCPU, 3GB and 40GB; the first image takes some
  minutes, because the builder copies exeuntu.

## Limits

- exe.dev: the shared directory is NFS 4 on the tailnet, with no
  encryption of its own (WireGuard encrypts the tailnet). A deploy has
  some minutes with no notebook while it copies the shared directory.
  `deploy <machine>` of one VM is possible, but it stops the notebook and
  the NFS server of the VMs that it replaces.
- exe.dev: each person who can open the main can run any code on it, on
  a VM of your tailnet. Share it only with people that you trust.

- One main per cluster.
- The shared directory uses NFS 4 with no encryption. Use it on a LAN that
  you trust, or on Tailscale.
- The GPU part evaluates, but no test on NVIDIA hardware has run yet.
- `deploy` does not format a disk. A data disk that you add after the
  install stays empty and unmounted until a new install.
- Add the storage machine before you put data in the shared directory. If
  you add it later, copy the data from the main first: after the deploy,
  the main mounts the new share over its old directory.
- If the first data disk of the storage machine does not mount, the NFS
  export stops (the machines see an error, not an empty share).
- `deploy` updates all the named machines at the same time. There is no
  order of machines, no health check after the switch, and no automatic
  rollback.
- `probe` copies your key with `sudo` with no password, as the NixOS
  installer permits. On an other Linux, put your key in
  `/root/.ssh/authorized_keys` yourself.
- The secrets are plain files on each machine. Root can read them.

## Development

```sh
nix flake check      # clusters, rejected files, CLI, notebook upgrades
nix build .#aither   # the Rust CLI and services
```

`nix flake check` runs on macOS. It evaluates each machine of the clusters
in `tests/clusters/` (all roles, x86 and ARM, a GPU, Tailscale), checks
facts about the wiring, and checks that each file in `tests/bad/` stops
with a clear error. [`tests/vm.md`](tests/vm.md) installs a cluster of one
machine in a QEMU VM on a Mac, with the real commands.

### Benchmarks

[CodSpeed](https://codspeed.io) measures the time of the Nix evaluations
that users wait for: reading `cluster.toml` (each command of the CLI), the
NixOS system and the disk script of a machine (a deploy, an install), and
the exe.dev image. `codspeed.yml` lists them, and `benches/eval.nix` has
the expressions, on the clusters of `tests/clusters/`. The workflow
`.github/workflows/codspeed.yml` runs them on each pull request and on
`main`, and CodSpeed reports a change in time on the pull request. To run
them on Linux, with the [CodSpeed CLI](https://codspeed.io/docs/cli):

```sh
codspeed run -m walltime
```
