# computers: install aither on machines with NixOS

A flake that turns one `cluster.toml` (machines and roles: main, worker,
storage) into one NixOS configuration for each machine, and a CLI
(`computers`) that installs (nixos-anywhere, disko) and deploys
(nixos-rebuild, build on each machine). `README.md` has the user view.

Keep this file up-to-date and tight. Add a fact only if it will save time
in a later session.

## Layout

- `lib/cluster.nix` reads and checks `cluster.toml`. All rules about the
  inventory live here, not in the CLI. `lib/default.nix` has `mkCluster`.
- `modules/` has one file for each part: `base`, `disks`, `gpu`,
  `notebook` (main), `share` (NFS), `tailscale`. A role selects a part with
  `lib.mkIf` on `config.aither.machine.roles`.
- `pkgs/computers.sh` is the CLI. It is thin: it reads the cluster with
  `nix eval --json .#cluster` and runs the tools. `pkgs/exe/exe.sh` (put
  before it) is the exe.dev backend (`backend = "exe"`).
- `pkgs/exe/`: `image.nix` (exeuntu plus Nix layers and the systemd units
  of all roles), `aither-node.sh` (in the image: enables the units of the
  roles of a VM from `/etc/aither/node.json`), `builder.sh` (the builder
  VM: Nix, the registry, the push).
- `template/` is the cluster directory of `computers init`. Its
  `README.md` tells a user how to read the directory and how updates work:
  keep it true to the CLI. `~/projects/aither/aither-internal/README.md`
  is the same text plus a section about its local link.
- `tests/clusters/*.toml` must evaluate; `tests/bad/*.toml` must stop with
  the error of `lib/cluster.nix` (a Nix type error fails the check).

## Never sensitive data

This repository is for all users, and it will be public. It must never
hold:

- a private key, a Tailscale auth key, a token or a password (also not for
  a test);
- a real SSH public key. The tests use `ssh-ed25519 NOT-A-REAL-KEY
  test@example`;
- the data of a real cluster: a real `cluster.toml`, `secrets/`,
  `.known_hosts`, real addresses, host names, disk serial numbers or user
  names. The examples use made-up values;
- the path of a home directory.

A real cluster lives in its own repository (the owner's cluster is
`~/projects/aither/aither-internal`). `computers init` refuses to make a
cluster directory in a git repository. `.gitignore` and the check
`no-secrets` of `nix flake check` enforce the rule. If a secret gets into a
commit, a new commit that removes it is not sufficient: remove it from the
history and change (rotate) the secret.

## Rules

- A new key in `cluster.toml` needs: the key list and a check in
  `lib/cluster.nix`, the normal form, the README table, a comment in
  `template/cluster.toml`, and a file in `tests/bad/`.
- Nix reads only the files in git. Run `git add` before an evaluation of a
  new file. The CLI adds new cluster files itself.
- The `aither` input follows aither `main`. A change in an aither pull
  request reaches the machines after it merges: `nix flake update aither`,
  then a deploy. Do not pin a branch: merged branches are deleted.
- The aither input's `package.nix` provides one CLI for every role, with
  Python on its path. `pkgs/aither-notebook.nix` seeds the two Iris files
  on both backends. Never replace a file in the user's workspace.

## Gates

- `nix flake check` (runs on macOS: evaluation only, no Linux build).
- CodSpeed (`codspeed.yml`, `benches/eval.nix`) times the evaluations of
  a cluster, a machine and the image in CI, on each pull request. Keep
  the attribute names of `benches/eval.nix`: they are the benchmarks.
- `nix build .#aither` builds the CLI. To evaluate a local source before a
  pin update, add `--override-input aither path:../aither`.
- For a change to the install or deploy path, run the VM test of
  `tests/vm.md`. This Mac has no Linux builder; the VM builds its own system.
- `~/projects/aither/aither-internal` is the cluster of the owner's own
  machines. Its input is this checkout (`path:`): run
  `nix flake update computers` there before a deploy of new work.
- `~/projects/aither/aither-exe` is the exe.dev cluster (team oscm, VMs
  `aither-*`, builder `aither-build`). Its input is this checkout too. A
  `deploy` there is the end-to-end test of `pkgs/exe/` (about 5 minutes).

## exe.dev facts

- VMs boot a container image with the kernel of exe.dev: no NixOS, no
  kexec, no nested VMs. The kernel has nfsd built in.
- VM names are global. A deleted or renamed name is held for the owner for
  24 hours. After `rename`, `<name>.exe.xyz` can take more than 5 minutes
  to route SSH; `vm+<name>@vm.exe.xyz` works at once (the CLI uses it).
- The HTTPS proxy reaches a server on `127.0.0.1` of the VM. Only one port
  can be public (`share port`, `share set-public`); a new VM is private.
  The main of a cluster stays private: the notebook checks no token, so
  the login of exe.dev is its lock (`share add`, `share add-link`).
- The smallest VM has 2GB of memory. The team oscm shares 2 vCPU and 8 GB
  with production VMs (`oscm-fund*`): keep aither VMs small.
- GNU tar opens files with O_NONBLOCK: on an NFS server, a file with a
  client lease gives EAGAIN. Stop the NFS server before a copy.
- An auth key that cannot own `tag:aither` refuses `--advertise-tags`.

## Tracking

The GitHub issues of `aither-computer/aither` (see the aither
`CLAUDE.md`). The issues of this work: `lab-02` (aither#83, base setup of a
node), `ops-01` (aither#210, install with one command), `ops-03`
(aither#268, cluster changes), `lab-06` (aither#269, three-node cluster).
