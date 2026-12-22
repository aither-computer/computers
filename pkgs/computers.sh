# computers: install and manage the machines of an aither cluster.
#
# A cluster directory holds cluster.toml and a small flake.nix. Nix reads
# cluster.toml and checks it (lib/cluster.nix). This script only runs the
# tools: nixos-anywhere for an install, nixos-rebuild for a deploy, and ssh.
# writeShellApplication sets errexit, nounset and pipefail.

DRY_RUN=0
YES=0
MODE=switch
LOCAL_PORT=8888
CONNECT_PORT=""
CLUSTER=""
KNOWN_HOSTS=.known_hosts
TMP_EXTRA=""

# The ssh of nixpkgs stops on this macOS option of ~/.ssh/config.
MAC_SSH=(-o IgnoreUnknown=UseKeychain)

# A cluster directory is a git repository that changes all the time.
export NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG
}warn-dirty = false"

cleanup() {
  if [[ -n $TMP_EXTRA ]]; then rm -rf "$TMP_EXTRA"; fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
computers: install and manage the machines of an aither cluster

Usage: computers <command> [options]

Commands:
  init [dir]               Make a new cluster directory (default: aither-cluster).
  check                    Check cluster.toml, the configurations and the SSH access.
  probe [user@]address     Show the disks and the hardware of a machine.
                           Start the machine from a NixOS installer first.
  install <machine>...     Erase the disks of each machine, then install it.
  deploy [machine...]      Apply the configuration (to all machines if none is given).
                           exe.dev: build the image, then replace the VMs.
  builder                  exe.dev: make the builder VM, or bring it up to date.
  status [machine...]      Show the state of each machine.
  ssh <machine> [command]  Open a shell on a machine as root, or run a command.
  notebook                 Connect to the notebook server on the main machine.
                           exe.dev: print the addresses of the console and the notebook.
  share [email|link]       exe.dev: show who can open the main, or give access
                           to an email or to each person with a new link.
                           share remove <email>, share remove-link <token>.
  update                   Get the newest computers, with its versions of NixOS and aither.

Options:
  -y, --yes                install: do not ask before the disks are erased.
  -n, --dry-run            Show the commands, but do not run them.
      --boot               deploy: activate the configuration at the next start.
      --port <n>           notebook: the local port (default: 8888).
      --ssh-port <n>       The SSH port to connect to now. probe and install: the
                           port of the installer (default: 22). Other commands:
                           use it in place of ssh_port, for example to deploy a
                           change of ssh_port.
  -h, --help               Show this help.

Run each command except init and probe in the cluster directory.
EOF
}

say() { printf '%s\n' "$*" >&2; }
die() {
  printf 'computers: %s\n' "$*" >&2
  exit 1
}

# Run a command. With --dry-run, only show it.
run() {
  if [[ $DRY_RUN == 1 ]]; then
    printf '+' >&2
    printf ' %q' "$@" >&2
    printf '\n' >&2
  else
    "$@"
  fi
}

# --- The cluster ------------------------------------------------------------

load_cluster() {
  [[ -f cluster.toml ]] ||
    die "there is no cluster.toml here. Run the command in the cluster directory, or make one with: computers init"
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
    die "the cluster directory is not in git. Nix reads only the files in git. Run: git init && git add -A"
  [[ $PWD != *[[:space:]]* ]] ||
    die "the path of the cluster directory has a space, and the SSH options cannot hold it. Move the directory."
  [[ -z $(git ls-files -- secrets) ]] ||
    die "secrets/ is in git. Remove it from git with: git rm -r --cached secrets"
  add_new_files
  CLUSTER=$(nix eval --json .#cluster) || die "Nix cannot read the cluster. The error is above."
  # The first evaluation writes flake.lock. Nix must see it, or the next
  # evaluation locks the inputs again, maybe to newer versions.
  add_new_files
}

# Nix reads only the files that git knows. Add new cluster files to git.
# secrets/ is in .gitignore, so it stays out.
add_new_files() {
  local -a new=()
  mapfile -t new < <(git ls-files --others --exclude-standard -- cluster.toml flake.nix flake.lock machines)
  if ((${#new[@]})); then
    say "computers: Nix reads only the files in git, so these files go into git now:"
    printf '  %s\n' "${new[@]}" >&2
    git add -- "${new[@]}"
  fi
}

machine_names() { jq -r '.machines | keys[]' <<<"$CLUSTER"; }

# The machines of the arguments, or all the machines.
names_or_all() {
  if (($#)); then printf '%s\n' "$@"; else machine_names; fi
}

need_machine() {
  jq -e --arg n "$1" '.machines | has($n)' <<<"$CLUSTER" >/dev/null ||
    die "there is no machine \"$1\" in cluster.toml"
}

field() { jq -r --arg n "$1" --arg k "$2" '.machines[$n][$k]' <<<"$CLUSTER"; }

# Set ADDR, SSH_PORT and SSH_OPTS for an installed machine. A caller puts
# -o ConnectTimeout=<s> before SSH_OPTS: ssh keeps the first value.
target() {
  need_machine "$1"
  ADDR=$(field "$1" address)
  SSH_PORT=$(field "$1" sshPort)
  SSH_OPTS=("${MAC_SSH[@]}" -o "UserKnownHostsFile=$PWD/$KNOWN_HOSTS"
    -o StrictHostKeyChecking=accept-new -o BatchMode=yes -p "${CONNECT_PORT:-$SSH_PORT}")
}

# An install gives the machine a new SSH host key. Forget the old one.
forget_host() {
  local host=$ADDR
  [[ $SSH_PORT == 22 ]] || host="[$ADDR]:$SSH_PORT"
  [[ -f $KNOWN_HOSTS ]] || return 0
  ssh-keygen -R "$host" -f "$KNOWN_HOSTS" >/dev/null 2>&1 || true
  rm -f "$KNOWN_HOSTS.old"
}

# The public keys that ssh offers to a host: the keys of the agent, and the
# identity files of the ssh configuration that have a .pub file.
offered_keys() {
  local host=${1:-localhost} file
  {
    ssh-add -L 2>/dev/null || true
    while IFS= read -r file; do
      file=${file/#\~/$HOME}
      if [[ -f $file.pub ]]; then cat "$file.pub"; fi
    done < <(ssh "${MAC_SSH[@]}" -G "$host" 2>/dev/null | awk '$1 == "identityfile" { print $2 }')
  } | grep -E '^(ssh-|ecdsa-|sk-)' | sed 's/[[:space:]]*$//' | awk '!seen[$2]++' || true
}

# Stop when ssh_keys has no key that this computer offers to the address.
# With no such key, an install or a deploy locks this computer out.
check_own_key() {
  local match
  match=$(comm -12 <(offered_keys "$1" | awk '{ print $2 }' | sort -u) \
    <(jq -r '.sshKeys[]' <<<"$CLUSTER" | awk '{ print $2 }' | sort -u))
  [[ -n $match ]] ||
    die "ssh_keys of cluster.toml has no key that this computer offers to $1. After the change, you could not log in. Add your key: ssh-add -L shows the keys of your agent."
}

secrets_present() { [[ -d secrets ]] && [[ -n $(ls -A secrets) ]]; }

# Copy secrets/ to /var/lib/aither-secrets/ on the machine of target. The
# files get the owner root and the mode 0600.
push_secrets() {
  secrets_present || return 0
  run rsync -rtp --chmod=D700,F600 -e "ssh -o ConnectTimeout=10 ${SSH_OPTS[*]}" \
    secrets/ "root@$ADDR:/var/lib/aither-secrets/"
}

# Show a size in bytes in a short form, for example 1.0 TB.
human() {
  awk -v b="$1" 'BEGIN { split("B KB MB GB TB PB", u, " "); i = 1
    while (b >= 1000 && i < 6) { b /= 1000; i++ }
    printf "%.1f %s", b, u[i] }'
}

# --- Commands ---------------------------------------------------------------

cmd_init() {
  local dir=${1:-aither-cluster}
  [[ ! -e $dir ]] || die "$dir exists already"
  local parent top
  parent=$(dirname "$dir")
  [[ -d $parent ]] || die "the directory $parent does not exist"
  # A cluster directory holds SSH keys and the addresses of the machines.
  # Inside an other repository (for example computers itself), a commit
  # could publish them.
  if top=$(git -C "$parent" rev-parse --show-toplevel 2>/dev/null); then
    die "$parent is in the git repository $top. A cluster directory holds your SSH keys and the addresses of your machines, so it must have its own repository. Make it outside of $top."
  fi
  cp -R "$COMPUTERS_TEMPLATE" "$dir"
  chmod -R u+w "$dir"

  local keys key
  keys=$(offered_keys)
  key=$(grep -m 1 '^ssh-ed25519 ' <<<"$keys" || head -n 1 <<<"$keys")
  if [[ -n $key ]]; then
    key=${key//\\/\\\\}
    key=${key//\"/\\\"}
    local line
    while IFS= read -r line; do
      if [[ $line == 'ssh_keys = []' ]]; then
        printf 'ssh_keys = [\n  "%s",\n]\n' "$key"
      else
        printf '%s\n' "$line"
      fi
    done <"$dir/cluster.toml" >"$dir/cluster.toml.new"
    mv "$dir/cluster.toml.new" "$dir/cluster.toml"
  fi

  git -C "$dir" init -q
  git -C "$dir" add -A

  say "The new cluster directory is $dir."
  if [[ -n $key ]]; then
    say "ssh_keys has this key of your computer: ${key:0:40}..."
  else
    say "ssh offers no key on your computer. Make one with ssh-keygen, then add it to ssh_keys."
  fi
  cat >&2 <<EOF

Next steps:
  1. Start each machine from the NixOS installer (a USB stick).
  2. On the machine, set a password with: passwd
  3. cd $dir
  4. nix run . -- probe nixos@<address>     (shows the disks)
  5. Write the machines in cluster.toml.
  6. nix run . -- check
  7. nix run . -- install <machine>
EOF
}

cmd_check() {
  load_cluster
  if is_exe; then
    exe_check
    return 0
  fi
  say "cluster.toml: no errors."
  say "Evaluate the NixOS configuration of each machine..."
  nix eval --json .#nixosConfigurations \
    --apply 'builtins.mapAttrs (_: c: c.config.system.build.toplevel.drvPath)' >/dev/null ||
    die "a NixOS configuration has an error. The error is above."
  say "The configurations: no errors."

  local -a names
  mapfile -t names < <(machine_names)
  local dir n
  for n in "${names[@]}"; do
    target "$n"
    check_own_key "$ADDR"
  done
  say ""

  dir=$(mktemp -d)
  for n in "${names[@]}"; do
    (
      target "$n"
      if err=$(ssh -o ConnectTimeout=5 "${SSH_OPTS[@]}" "root@$ADDR" true 2>&1 >/dev/null); then
        echo ok
      else
        printf 'no access\t%s\n' "$(tail -n 1 <<<"$err")"
      fi
    ) >"$dir/$n" &
  done
  wait

  local state reason
  local -a reasons=()
  printf '%-14s %-20s %-22s %-10s %s\n' MACHINE ADDRESS ROLES SSH DISKS
  for n in "${names[@]}"; do
    IFS=$'\t' read -r state reason <"$dir/$n" || true
    printf '%-14s %-20s %-22s %-10s %s\n' "$n" "$(field "$n" address)" \
      "$(jq -r --arg n "$n" '.machines[$n].roles | join(",")' <<<"$CLUSTER")" \
      "$state" \
      "$(jq -r --arg n "$n" '.machines[$n] | [.disk] + .dataDisks | join(" ")' <<<"$CLUSTER")"
    if [[ -n ${reason:-} ]]; then reasons+=("$n: $reason"); fi
  done
  if ((${#reasons[@]})); then
    printf '\nSSH errors (before the install of a machine, they are normal):\n'
    printf '  %s\n' "${reasons[@]}"
  fi
  rm -rf "$dir"
}

# The script that probe runs on the machine. It writes one fact on each
# line, with tabs between the fields.
probe_script() {
  cat <<'EOF'
set -u
echo "arch	$(uname -m)"
if [ -d /sys/firmware/efi ]; then echo "boot	UEFI"; else echo "boot	BIOS"; fi
cpu=$(lscpu 2>/dev/null | sed -n 's/^Model name: *//p' | head -n 1)
[ -n "$cpu" ] || cpu=$(grep -m 1 -E '^(model name|Model)' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//')
echo "cpu	${cpu:-unknown}"
echo "cores	$(nproc)"
echo "memory	$(awk '/^MemTotal/ { printf "%.1f GiB", $2 / 1048576 }' /proc/meminfo)"
for d in /sys/block/*; do
  n=${d##*/}
  case $n in loop*|ram*|zram*|sr*|fd*|dm-*|md*|nbd*) continue ;; esac
  size=$(( $(cat "$d/size") * 512 ))
  [ "$size" -gt 0 ] || continue
  rota=$(cat "$d/queue/rotational" 2>/dev/null || echo 0)
  rm=$(cat "$d/removable" 2>/dev/null || echo 0)
  case $(readlink -f "$d") in */usb*) rm=1 ;; esac
  model=$(cat "$d/device/model" 2>/dev/null | sed 's/ *$//')
  id=/dev/$n
  for l in /dev/disk/by-id/*; do
    [ -e "$l" ] || continue
    case ${l##*/} in wwn-*|nvme-eui.*|nvme-nvme.*|*-part[0-9]*) continue ;; esac
    if [ "$(readlink -f "$l")" = "/dev/$n" ]; then id=$l; break; fi
  done
  echo "disk	/dev/$n	$id	$size	$rota	$rm	${model:-}"
done
for d in /sys/bus/pci/devices/*; do
  [ "$(cat "$d/vendor" 2>/dev/null)" = 0x10de ] || continue
  case $(cat "$d/class") in 0x03*) echo "gpu	nvidia	${d##*/}" ;; esac
done
ip -o -4 addr show scope global 2>/dev/null | awk '{ print "net\t" $2 "\t" $4 }'
EOF
}

# SSH options for an installer. The installer makes a new host key at each
# start, so the key is not kept.
installer_opts() {
  INSTALLER_OPTS=("${MAC_SSH[@]}" -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no
    -o LogLevel=ERROR -o ConnectTimeout=10 -p "${CONNECT_PORT:-22}")
}

cmd_probe() {
  local where=${1:-}
  [[ -n $where ]] || die "give the address of the machine, for example: computers probe nixos@192.168.1.37"
  local user=root host=$where
  if [[ $where == *@* ]]; then
    user=${where%%@*}
    host=${where#*@}
  fi
  installer_opts

  if ! ssh "${INSTALLER_OPTS[@]}" -o BatchMode=yes "root@$host" true 2>/dev/null; then
    [[ $user != root ]] || user=nixos
    local keys
    keys=$(offered_keys "$host")
    [[ -n $keys ]] || die "ssh offers no key on your computer. Make one with: ssh-keygen -t ed25519"
    say "Your key cannot log in as root@$host yet."
    say "Log in as $user@$host with its password (on the NixOS installer, set it with: passwd)."
    say "computers then copies the SSH keys of your computer to root@$host."
    ssh "${INSTALLER_OPTS[@]}" "$user@$host" \
      'sudo install -d -m 700 /root/.ssh && sudo tee -a /root/.ssh/authorized_keys >/dev/null' <<<"$keys" ||
      die "cannot copy the keys to $host"
  fi

  local facts
  facts=$(ssh "${INSTALLER_OPTS[@]}" -o BatchMode=yes "root@$host" sh -s < <(probe_script)) ||
    die "cannot read the hardware of $host"

  local arch boot cpu cores memory
  arch=$(awk -F'\t' '$1 == "arch" { print $2 }' <<<"$facts")
  boot=$(awk -F'\t' '$1 == "boot" { print $2 }' <<<"$facts")
  cpu=$(awk -F'\t' '$1 == "cpu" { print $2 }' <<<"$facts")
  cores=$(awk -F'\t' '$1 == "cores" { print $2 }' <<<"$facts")
  memory=$(awk -F'\t' '$1 == "memory" { print $2 }' <<<"$facts")

  printf '\nThe machine at %s\n' "$host"
  printf '  CPU:     %s (%s cores), %s, %s\n' "$cpu" "$cores" "$arch" "$boot"
  printf '  Memory:  %s\n' "$memory"
  awk -F'\t' '$1 == "gpu" { printf "  GPU:     NVIDIA (%s)\n", $3 }' <<<"$facts"
  awk -F'\t' '$1 == "net" { printf "  Network: %s %s\n", $2, $3 }' <<<"$facts"

  printf '\n  %-14s %-10s %-5s %-24s %s\n' DEVICE SIZE KIND MODEL "STABLE PATH (use this one)"
  local kind dev id size rota rm model
  local system_disk="" system_size=0
  local -a data=()
  while IFS=$'\t' read -r _ dev id size rota rm model; do
    kind=ssd
    [[ $rota == 1 ]] && kind=hdd
    [[ $rm == 1 ]] && kind=usb
    printf '  %-14s %-10s %-5s %-24s %s\n' "$dev" "$(human "$size")" "$kind" "${model:0:24}" "$id"
    [[ $kind == usb ]] && continue
    # The smallest SSD of 16 GB or more is the best guess for the system disk.
    if [[ $kind == ssd && $size -ge 16000000000 ]] &&
      { [[ -z $system_disk ]] || ((size < system_size)); }; then
      [[ -n $system_disk ]] && data+=("$system_disk")
      system_disk=$id
      system_size=$size
    else
      data+=("$id")
    fi
  done < <(awk -F'\t' '$1 == "disk"' <<<"$facts")
  if [[ -z $system_disk && ${#data[@]} -gt 0 ]]; then
    system_disk=${data[0]}
    data=("${data[@]:1}")
  fi

  printf '\nA table for cluster.toml. Change the name and the roles. The install\n'
  printf 'ERASES the disk and the data disks.\n\n'
  printf '[machines.NAME]\n'
  printf 'address = "%s"\n' "$host"
  printf 'roles = ["worker"]\n'
  [[ $arch == aarch64 ]] && printf 'system = "aarch64-linux"\n'
  printf 'disk = "%s"\n' "${system_disk:-/dev/sda}"
  if ((${#data[@]})); then
    printf '# data_disks = [%s]\n' "$(printf '"%s", ' "${data[@]}" | sed 's/, $//')"
  fi
  grep -q '^gpu' <<<"$facts" && printf 'gpu = "nvidia"\n'
  printf '\n'
}

# The script that install runs on the machine before the erase. Its
# arguments are the disks of the machine in cluster.toml.
target_script() {
  cat <<'EOF'
echo "host	$(cat /proc/sys/kernel/hostname)"
if [ -e /etc/aither/cluster.json ]; then echo "aither	yes"; else echo "aither	no"; fi
for d in "$@"; do
  if [ -b "$d" ]; then
    echo "disk	$d	$(lsblk -dno SIZE,MODEL "$d" 2>/dev/null | tr -s ' ')"
  else
    echo "disk	$d	MISSING"
  fi
done
EOF
}

cmd_install() {
  load_cluster
  if is_exe; then die "exe.dev VMs have no install. computers deploy makes them."; fi
  (($#)) || die "name the machines to install, for example: computers install alpha"
  if [[ $(jq -r .tailscale.enable <<<"$CLUSTER") == true && ! -s secrets/tailscale.key ]]; then
    die "[tailscale] is on, but secrets/tailscale.key is missing or empty. A new machine joins the tailnet with this key at its first start."
  fi
  local n
  for n in "$@"; do
    target "$n"
    check_own_key "$ADDR"
  done
  for n in "$@"; do install_one "$n"; done
}

install_one() {
  local n=$1
  target "$n"
  installer_opts
  local -a disks
  mapfile -t disks < <(jq -r --arg n "$n" '.machines[$n] | [.disk] + .dataDisks | .[]' <<<"$CLUSTER")

  # Look at the machine before the erase: its host name and its disks.
  local facts="" host="" state=""
  if [[ $DRY_RUN != 1 ]]; then
    facts=$(ssh "${INSTALLER_OPTS[@]}" -o BatchMode=yes "root@$ADDR" sh -s -- "${disks[@]}" < <(target_script)) ||
      die "cannot log in as root@$ADDR on port ${CONNECT_PORT:-22}. Start $n from the NixOS installer, then run: computers probe nixos@$ADDR"
    host=$(awk -F'\t' '$1 == "host" { print $2 }' <<<"$facts")
    state=$(awk -F'\t' '$1 == "aither" { print $2 }' <<<"$facts")
    if [[ $state == yes && $host != "$n" ]]; then
      die "the machine at $ADDR is the aither machine \"$host\", not \"$n\". Check the address of $n in cluster.toml."
    fi
    if grep -q $'\tMISSING$' <<<"$facts"; then
      die "the machine at $ADDR has no disk $(awk -F'\t' '$1 == "disk" && $3 == "MISSING" { printf "%s ", $2 }' <<<"$facts")- run: computers probe $ADDR"
    fi
  fi

  say ""
  say "Install $n at $ADDR. Its host name now is \"${host:-?}\"."
  say "WARNING: the install ERASES all the data on these disks:"
  if [[ -n $facts ]]; then
    awk -F'\t' '$1 == "disk" { printf "  %s  (%s)\n", $2, $3 }' <<<"$facts" >&2
  else
    printf '  %s\n' "${disks[@]}" >&2
  fi
  if [[ $YES != 1 && $DRY_RUN != 1 ]]; then
    local answer
    read -r -p "Type the name of the machine ($n) to continue: " answer
    [[ $answer == "$n" ]] || die "stopped. There is no change to $n."
  fi

  local -a args=(--flake ".#$n" --target-host "root@$ADDR" --ssh-port "${CONNECT_PORT:-22}"
    --ssh-option IgnoreUnknown=UseKeychain
    --ssh-option UserKnownHostsFile=/dev/null --ssh-option StrictHostKeyChecking=no)
  if secrets_present; then
    TMP_EXTRA=$(mktemp -d)
    install -d -m 0700 "$TMP_EXTRA/var/lib/aither-secrets"
    cp -R secrets/. "$TMP_EXTRA/var/lib/aither-secrets/"
    chmod -R go-rwx "$TMP_EXTRA/var/lib/aither-secrets"
    args+=(--extra-files "$TMP_EXTRA")
  fi

  run nixos-anywhere "${args[@]}" || die "the install of $n failed. The error is above."
  cleanup
  TMP_EXTRA=""
  [[ $DRY_RUN == 1 ]] && return 0

  forget_host
  wait_for_start "$n"
  say "$n is installed and its configuration is active."
}

# Wait until the installed system answers on ssh_port. Up to the restart,
# the installer can still answer, so the test is for a file that only the
# new system has.
wait_for_start() {
  local n=$1 start=$SECONDS
  say "Wait for $n to start the new system..."
  while ((SECONDS - start < 300)); do
    if ssh "${MAC_SSH[@]}" -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
      -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5 -p "$SSH_PORT" "root@$ADDR" \
      test -e /etc/aither/cluster.json 2>/dev/null; then
      # Keep the host key of the new system.
      ssh "${MAC_SSH[@]}" -o "UserKnownHostsFile=$PWD/$KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new \
        -o BatchMode=yes -o ConnectTimeout=10 -p "$SSH_PORT" "root@$ADDR" true
      return 0
    fi
    sleep 5
  done
  die "$n did not answer in 5 minutes. Look at the screen of $n."
}

cmd_deploy() {
  load_cluster
  if is_exe; then
    exe_deploy "$@"
    return 0
  fi
  local -a names
  mapfile -t names < <(names_or_all "$@")
  local n
  for n in "${names[@]}"; do
    target "$n"
    check_own_key "$ADDR"
  done

  say "Deploy to ${names[*]} (each machine builds its own system)..."
  local -A pid=()
  for n in "${names[@]}"; do
    (deploy_one "$n" 2>&1 | sed -u "s/^/[$n] /") &
    pid[$n]=$!
  done

  local -a failed=()
  for n in "${names[@]}"; do
    wait "${pid[$n]}" || failed+=("$n")
  done
  if ((${#failed[@]})); then
    die "the deploy failed on: ${failed[*]}. Look at the lines that start with [${failed[0]}]."
  fi
  if [[ $DRY_RUN == 1 ]]; then
    say "Dry run: there is no change to the machines."
  else
    say "The deploy is complete on: ${names[*]}"
  fi
}

deploy_one() {
  target "$1"
  push_secrets
  export NIX_SSHOPTS="-o ConnectTimeout=10 ${SSH_OPTS[*]}"
  run nixos-rebuild "$MODE" --flake ".#$1" --target-host "root@$ADDR" --build-host "root@$ADDR" --no-reexec
}

cmd_status() {
  load_cluster
  if is_exe; then
    exe_status "$@"
    return 0
  fi
  local -a names
  mapfile -t names < <(names_or_all "$@")
  local n
  for n in "${names[@]}"; do need_machine "$n"; done

  say "Evaluate the configurations..."
  local want
  want=$(nix eval --json .#nixosConfigurations \
    --apply 'builtins.mapAttrs (_: c: c.config.system.build.toplevel.outPath)') ||
    die "a NixOS configuration has an error. The error is above."

  local dir
  dir=$(mktemp -d)
  for n in "${names[@]}"; do
    (
      target "$n"
      ssh -o ConnectTimeout=5 "${SSH_OPTS[@]}" "root@$ADDR" \
        'printf "%s|%s|%s\n" "$(systemctl is-system-running 2>/dev/null)" "$(readlink -f /run/current-system)" "$(uptime | sed -E "s/.* up +([^,]*),.*/\1/")"' \
        2>/dev/null || echo "no answer||"
    ) >"$dir/$n" &
  done
  wait

  printf '%-14s %-20s %-22s %-12s %-14s %s\n' MACHINE ADDRESS ROLES STATE CONFIGURATION UP
  local state current up config
  for n in "${names[@]}"; do
    IFS='|' read -r state current up <"$dir/$n"
    if [[ $state == "no answer" ]]; then
      config=-
    elif [[ $current == "$(jq -r --arg n "$n" '.[$n]' <<<"$want")" ]]; then
      config=current
    else
      config="not current"
    fi
    printf '%-14s %-20s %-22s %-12s %-14s %s\n' "$n" "$(field "$n" address)" \
      "$(jq -r --arg n "$n" '.machines[$n].roles | join(",")' <<<"$CLUSTER")" \
      "$state" "$config" "${up:--}"
  done
  rm -rf "$dir"
}

cmd_ssh() {
  load_cluster
  (($#)) || die "name the machine, for example: computers ssh alpha"
  if is_exe; then exe_ssh "$@"; fi
  target "$1"
  shift
  exec ssh "${MAC_SSH[@]}" -o "UserKnownHostsFile=$PWD/$KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new \
    -p "${CONNECT_PORT:-$SSH_PORT}" "root@$ADDR" "$@"
}

cmd_notebook() {
  load_cluster
  if is_exe; then
    exe_notebook
    return 0
  fi
  local main url
  main=$(jq -r .main <<<"$CLUSTER")
  target "$main"
  url=$(ssh -o ConnectTimeout=10 "${SSH_OPTS[@]}" "root@$ADDR" \
    "journalctl -b -u aither-notebook -o cat --no-pager | grep -Eo 'http://127[.]0[.]0[.]1:[0-9]+/[?]token=[[:alnum:]_-]+' | tail -n 1") || true
  [[ -n $url ]] ||
    die "the notebook server on $main has no address in its log. Look at the log: computers ssh $main journalctl -u aither-notebook"
  local remote=${url#http://127.0.0.1:}
  remote=${remote%%/*}
  say "The notebook of $main is at:"
  say ""
  say "  http://127.0.0.1:$LOCAL_PORT/?token=${url##*token=}"
  say ""
  say "Keep this command open while you work. Push Ctrl+C to stop the connection."
  [[ $DRY_RUN == 1 ]] && return 0
  exec ssh "${SSH_OPTS[@]}" -N -L "$LOCAL_PORT:127.0.0.1:$remote" "root@$ADDR"
}

cmd_update() {
  [[ -f cluster.toml ]] || die "there is no cluster.toml here. Run the command in the cluster directory."
  run nix flake update
  say "The cluster now uses the newest computers, with its versions of NixOS and aither."
  say "Run 'computers deploy' to apply them."
}

main() {
  local -a args=()
  while (($#)); do
    # After "ssh <machine>", the words are the command for the machine.
    if [[ ${args[0]:-} == ssh && ${#args[@]} -ge 2 ]]; then
      args+=("$@")
      break
    fi
    case $1 in
      -h | --help)
        usage
        return 0
        ;;
      -y | --yes) YES=1 ;;
      -n | --dry-run) DRY_RUN=1 ;;
      --boot) MODE=boot ;;
      --port)
        [[ $# -ge 2 ]] || die "--port needs a number"
        LOCAL_PORT=$2
        shift
        ;;
      --ssh-port)
        [[ $# -ge 2 ]] || die "--ssh-port needs a number"
        CONNECT_PORT=$2
        shift
        ;;
      --)
        shift
        args+=("$@")
        break
        ;;
      -*) die "unknown option $1. See: computers --help" ;;
      *) args+=("$1") ;;
    esac
    shift
  done

  if ((${#args[@]} == 0)); then
    usage
    return 1
  fi
  local cmd=${args[0]}
  local -a rest=("${args[@]:1}")
  case $cmd in
    init) cmd_init "${rest[@]}" ;;
    check) cmd_check ;;
    probe) cmd_probe "${rest[@]}" ;;
    install) cmd_install "${rest[@]}" ;;
    deploy) cmd_deploy "${rest[@]}" ;;
    status) cmd_status "${rest[@]}" ;;
    ssh) cmd_ssh "${rest[@]}" ;;
    notebook) cmd_notebook ;;
    builder)
      load_cluster
      is_exe || die "builder is for backend = \"exe\""
      exe_builder
      ;;
    share)
      load_cluster
      is_exe || die "share is for backend = \"exe\""
      exe_share "${rest[@]}"
      ;;
    update) cmd_update ;;
    help) usage ;;
    *) die "unknown command \"$cmd\". See: computers --help" ;;
  esac
}

main "$@"
