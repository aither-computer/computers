# An aither cluster

This directory is a cluster of machines for
[aither](https://aither.computer). The tool `computers` uses it to install
aither on the machines and to keep them up to date. This README tells what
each file is, how to read `cluster.toml`, and which commands to run.

## The files

```text
.
├── README.md       this file
├── cluster.toml    the machines and their roles (the file that you edit)
├── flake.nix       the link to computers (change it only to move the link)
├── flake.lock      the pinned version of computers
├── machines/       optional: more NixOS configuration (see its README)
├── secrets/        not in git: secret files, for example tailscale.key
└── .known_hosts    not in git: the SSH host keys of the machines
```

Nix reads only the files in git. The commands add new files in
`cluster.toml` and `machines/` to git for you. They never add `secrets/`.

## How the parts connect

```text
cluster.toml ──► Nix checks it ──► one NixOS system for each machine
                 (it lists all            │
                  errors at one time)     ├── install: erase the disks,
                                          │   then install NixOS + aither
                                          └── deploy:  apply a change
```

Each machine builds its own system. Your computer only evaluates the
configuration and sends it with SSH. Thus your computer can be a Mac.

## How to read cluster.toml

The top of the file applies to all the machines:

| Key | Meaning |
| --- | --- |
| `name` | The name of the cluster. |
| `state_version` | The NixOS release of the first install. Do not change it. |
| `timezone` | The time zone of each machine. |
| `ssh_keys` | The SSH public keys that can log in as root on each machine. `computers init` puts the key of your computer here. |

Each `[machines.<name>]` table is one machine. The name becomes its host
name.

| Key | Meaning |
| --- | --- |
| `address` | The IPv4 address or the host name that your computer and the other machines use. It must not change. |
| `ssh_port` | The SSH port of the installed machine (default 22). |
| `roles` | One or more of `main`, `worker` and `storage` (see below). |
| `disk` | The system disk. **The install erases it.** |
| `data_disks` | More disks for data. **The install erases them too.** After the install, do not remove or reorder them. |
| `system` | `x86_64-linux` (default) or `aarch64-linux`. |
| `gpu` | `none` (default) or `nvidia`. |

| Role | How many | What the machine does |
| --- | --- | --- |
| `main` | exactly 1 | Runs the notebook server. Keeps the shared directory if there is no storage machine. |
| `worker` | 1 or more | Runs jobs with `aither run`. The main can also be a worker. |
| `storage` | 0 or 1 | Keeps the data disks and the shared directory `/var/lib/aither/shared`. |

Use the stable disk paths in `/dev/disk/by-id/`. A name such as
`/dev/sda` can change at the next start. An example with three machines:

```toml
[machines.atlas]
address = "192.168.1.20"
roles = ["main", "worker"]
disk = "/dev/disk/by-id/nvme-Samsung_SSD_980_1TB_S64DNX0R123456"

[machines.hermes]
address = "192.168.1.21"
roles = ["worker"]
disk = "/dev/disk/by-id/nvme-WD_BLACK_SN770_1TB_22123A456789"
gpu = "nvidia"

[machines.vault]
address = "192.168.1.22"
roles = ["storage"]
disk = "/dev/disk/by-id/ata-Samsung_SSD_870_EVO_250GB_S6PENL0T123456"
data_disks = ["/dev/disk/by-id/ata-WDC_WD40EFRX-68N32N0_WD-WCC7K1234567"]
```

## Run the commands

Run each command in this directory:

```sh
nix run . -- <command>
```

For a shorter form, open a shell with `computers` on the `PATH`:

```sh
nix develop
computers <command>
```

### Add a machine

1. Start the machine from the NixOS minimal installer on a USB stick.
2. On the machine, set a password and find its address:

   ```sh
   passwd
   ip -brief address
   ```

3. On your computer, show its disks and hardware. Type the password one
   time:

   ```sh
   nix run . -- probe nixos@<address>
   ```

4. Copy the table that `probe` prints into `cluster.toml`. Give the machine
   a name and its roles.
5. Check the file, the configurations and the SSH access:

   ```sh
   nix run . -- check
   ```

6. Install the machine.

   > **WARNING:** The install erases all the data on `disk` and on
   > `data_disks` of the machine. It shows the disks and asks you to type
   > the name of the machine before it starts.

   ```sh
   nix run . -- install <name>
   ```

Add the storage machine before you put data in the shared directory. If
you add it later, first copy the data from the main: after the deploy, the
main mounts the new share over its old directory.

### Every day

| Command | When |
| --- | --- |
| `nix run . -- status` | To see each machine, and if its configuration is current. |
| `nix run . -- deploy` | After a change to `cluster.toml` or `machines/`. |
| `nix run . -- notebook` | To open the notebook of the main. Keep it open while you work. |
| `nix run . -- ssh <name>` | To open a root shell on a machine. |

## Updates

There are two kinds of update. Both end with `deploy`.

| Update | What you do |
| --- | --- |
| A change of the configuration | Edit `cluster.toml` or `machines/`, then run `check` and `deploy`. |
| New versions of NixOS, aither and computers | Run `update`, then `check` and `deploy`. |

`update` moves `flake.lock` to the newest computers. computers pins the
versions of NixOS and aither that its checks passed with, so the versions
come together as one set.

A deploy does these steps on each machine, on all the machines at the same
time:

1. The machine builds the new system. Most packages come from the NixOS
   cache. While it builds, the old system runs with no change.
2. The machine switches to the new system. Only the changed services
   restart. A new notebook server prints a new token: run `notebook` again.
3. The new system becomes a new NixOS generation and the default at the
   next start.

The data in `/var/lib/aither` stays. A deploy never formats a disk. A new
Linux kernel runs only after a restart of the machine:

```sh
nix run . -- ssh <name> reboot
```

To return a machine to its previous generation:

```sh
nix run . -- ssh <name> nixos-rebuild switch --rollback --no-reexec
```

The next `deploy` makes the machine current again.

The machines do not update themselves. Each change comes from a deploy,
so the versions on the machines are always the versions in `flake.lock`.
`status` shows a machine that is not current.

## Keep a history

Commit `cluster.toml`, `machines/` and `flake.lock` after each change that
works. Then the git log is the history of the cluster, and an old commit
plus `deploy` puts the machines back to that state.

## Secrets

Put secret files in `secrets/`, for example the Tailscale auth key in
`secrets/tailscale.key`. git does not see this directory. `install` and
`deploy` copy the files to `/var/lib/aither-secrets/` on each machine
(owner root, mode 0600).
