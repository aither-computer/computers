# The exe.dev backend of computers (cluster.toml: backend = "exe").
#
# exe.dev gives VMs with a container image as their system. The API is
# `ssh exe.dev <command> --json`. A cluster on exe.dev has:
#
#   - a builder VM ([exe] builder) with Nix and an image registry. It
#     builds the aither image of the pins of the cluster flake and keeps
#     it. exe.dev boots the VMs from https://<builder>.exe.xyz/aither:<tag>.
#   - one VM for each machine, named <cluster>-<machine>, booted from the
#     image. aither-node (pkgs/exe/aither-node.sh) sets up its roles.
#
# A deploy builds the image, makes a new VM "<vm>-next" for each machine,
# copies the shared directory to the new share host, starts the roles, and
# then replaces the old VMs: rm <vm>, rename <vm>-next <vm>.
#
# This file is put before computers.sh. It uses say, die, run, field,
# CLUSTER and KNOWN_HOSTS from there. COMPUTERS_EXE_BUILDER is the path of
# builder.sh.

EXE_API=exe.dev
# The size of the builder VM. Nix and the image need disk; the build is
# done one step at a time.
BUILDER_CPUS=1
BUILDER_MEMORY=3GB
BUILDER_DISK=40GB

is_exe() { [[ $(jq -r .backend <<<"$CLUSTER") == exe ]]; }

# Run a command of the exe.dev API. The API reads the command with a shell
# lexer, so each word is quoted.
exe_api() {
  local cmd="" w
  for w in "$@"; do cmd+=" $(printf '%q' "$w")"; done
  ssh "${MAC_SSH[@]}" -o BatchMode=yes -o ConnectTimeout=15 "$EXE_API" "${cmd# }"
}

# The same, with JSON output. A failed command answers {"error": "..."}.
exe_json() {
  local out
  out=$(exe_api "$@" --json) || true
  if jq -e 'type == "object" and has("error")' <<<"$out" >/dev/null 2>&1; then
    die "exe.dev: $* failed: $(jq -r .error <<<"$out")"
  fi
  printf '%s\n' "$out"
}

exe_vms() { exe_json ls; }
vm_exists() { jq -e --arg n "$2" '.vms | any(.vm_name == $n)' <<<"$1" >/dev/null; }
vm_of() { field "$1" vm; }
builder_vm() { jq -r .exe.builder <<<"$CLUSTER"; }
registry() { jq -r .exe.registry <<<"$CLUSTER"; }

# ssh to a VM as its login user (exedev, who can use sudo). The form
# vm+<name>@vm.exe.xyz always reaches the VM; <name>.exe.xyz can take some
# minutes after a rename. HostKeyAlias keeps a host key for each VM.
vm_dest() { VM_OPTS=(-o "HostKeyAlias=$1.exe.xyz" "vm+$1@vm.exe.xyz"); }
vm_ssh() {
  vm_dest "$1"
  shift
  ssh "${MAC_SSH[@]}" -o "UserKnownHostsFile=$PWD/$KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new \
    -o BatchMode=yes -o ConnectTimeout=15 "${VM_OPTS[@]}" "$@"
}

# A new or renamed VM has a new host key under its name.
vm_forget() {
  [[ -f $KNOWN_HOSTS ]] || return 0
  ssh-keygen -R "$1.exe.xyz" -f "$KNOWN_HOSTS" >/dev/null 2>&1 || true
  rm -f "$KNOWN_HOSTS.old"
}

vm_wait() {
  local vm=$1 _
  for _ in $(seq 1 60); do
    if vm_ssh "$vm" true 2>/dev/null; then return 0; fi
    sleep 5
  done
  die "$vm does not answer on SSH"
}

# Copy the flake of the cluster directory, with all its inputs, to the
# store of the builder. Prints the store path of the flake.
flake_to_builder() {
  nix flake archive --json \
    --to "ssh-ng://$(builder_vm).exe.xyz?remote-program=/nix/var/nix/profiles/default/bin/nix-daemon" . |
    jq -r .path
}

builder_run() { vm_ssh "$(builder_vm)" bash -s "$@" <"$COMPUTERS_EXE_BUILDER"; }

# --- Commands ---------------------------------------------------------------

# Make the builder VM, or bring it up to date: Nix, the registry.
exe_builder() {
  local b vms flake
  b=$(builder_vm)
  vms=$(exe_vms)
  if ! vm_exists "$vms" "$b"; then
    say "Make the builder VM $b..."
    vm_forget "$b"
    run exe_json new --name="$b" --cpu="$BUILDER_CPUS" --memory="$BUILDER_MEMORY" \
      --disk="$BUILDER_DISK" --tag=aither --no-email >/dev/null
    [[ $DRY_RUN == 1 ]] && return 0
  fi
  vm_wait "$b"
  run builder_run nix
  say "Copy the flake of the cluster to $b..."
  flake=$(flake_to_builder)
  run builder_run registry "$flake"
  say "The builder $b is ready. Its registry is $(registry)."
}

# Build the image of the cluster flake on the builder and push it to the
# registry. Prints the image reference.
exe_image() {
  local flake tag
  say "Copy the flake of the cluster to $(builder_vm)..."
  flake=$(flake_to_builder)
  say "Build the aither image on $(builder_vm) and push it to its registry..."
  tag=$(builder_run push "$flake" | tail -n 1)
  [[ -n $tag ]] || die "the builder gave no image tag"
  printf '%s/aither:%s\n' "$(registry)" "$tag"
}

# The node.json of a machine. $2: the image; $3: share as JSON; $4: the
# facts of the console as JSON (the main shows them).
node_json() {
  jq -n --argjson c "$CLUSTER" --arg n "$1" --arg image "$2" --argjson share "$3" \
    --argjson console "${4:-null}" \
    '{cluster: $c.name, name: $n, vm: $c.machines[$n].vm, roles: $c.machines[$n].roles,
      timezone: $c.timezone, tailscale: $c.tailscale, image: $image, share: $share,
      console: $console}'
}

# Write node.json and the files of secrets/ on a VM.
vm_setup() {
  local vm=$1 json=$2
  vm_ssh "$vm" 'sudo install -d -m 0755 /etc/aither && sudo tee /etc/aither/node.json >/dev/null' <<<"$json"
  if secrets_present; then
    COPYFILE_DISABLE=1 tar --no-xattrs -C secrets -cf - . | vm_ssh "$vm" 'sudo install -d -m 0700 /var/lib/aither-secrets &&
      sudo tar -C /var/lib/aither-secrets --no-same-owner -xf - &&
      sudo sh -c "chown -R root:root /var/lib/aither-secrets &&
        chmod 0700 /var/lib/aither-secrets && chmod 0600 /var/lib/aither-secrets/*"'
  fi
}

# A failed promotion can leave a retained main writing to storage-next.
# Even a partial deploy must not overwrite or switch away from those writes.
exe_check_successors() {
  local pending
  pending=$(jq -er --argjson c "$CLUSTER" '
    [.vms[].vm_name] as $live |
    [$c.machines[].vm + "-next" | select(. as $vm | $live | index($vm))] | join(", ")
  ' <<<"$1") || die "cannot read the exe.dev VM inventory"
  [[ -z $pending ]] || die "unfinished deploy: $pending. Check the active share and recover any writes before renaming or removing these VMs."
}

exe_deploy() {
  local -a names
  mapfile -t names < <(names_or_all "$@")
  local n
  for n in "${names[@]}"; do need_machine "$n"; done
  if [[ $(jq -r .tailscale.enable <<<"$CLUSTER") == true && ! -s secrets/tailscale.key ]]; then
    die "[tailscale] is on, but secrets/tailscale.key is missing or empty. A new VM joins the tailnet with this key."
  fi
  local vms host main mainvm
  vms=$(exe_vms)
  exe_check_successors "$vms"
  vm_exists "$vms" "$(builder_vm)" ||
    die "there is no builder VM $(builder_vm). Make it with: computers builder"
  if [[ $DRY_RUN == 1 ]]; then
    say "Dry run: deploy would build the image and replace the VMs of: ${names[*]}"
    return 0
  fi
  local image
  image=$(exe_image)
  say "The image is $image"

  vms=$(exe_vms)
  exe_check_successors "$vms"
  host=$(jq -r .shareHost <<<"$CLUSTER")
  main=$(jq -r .main <<<"$CLUSTER")
  mainvm=$(vm_of "$main")

  # 1. A new VM for each machine, from the new image.
  local vm next
  for n in "${names[@]}"; do
    vm=$(vm_of "$n")
    next="$vm-next"
    say "Make $next from the image..."
    vm_forget "$next"
    exe_json new --name="$next" --image="$image" --cpu="$(field "$n" cpus)" \
      --memory="$(field "$n" memory)" --disk="$(field "$n" diskSize)" \
      --tag=aither --tag="cluster-$(jq -r .name <<<"$CLUSTER")" --no-email >/dev/null
  done

  # 2. Each new VM joins the tailnet. The address of each machine: the
  # new VM, or the VM that stays.
  local -A addr=()
  for n in "${names[@]}"; do
    next="$(vm_of "$n")-next"
    vm_wait "$next"
    vm_setup "$next" "$(node_json "$n" "$image" '{"host": false, "address": null, "clients": []}')"
    addr[$n]=$(vm_ssh "$next" sudo aither-node join | tail -n 1)
    say "$next joined the tailnet: ${addr[$n]:-no address}"
  done
  local -a all
  mapfile -t all < <(machine_names)
  for n in "${all[@]}"; do
    [[ -n ${addr[$n]:-} ]] && continue
    vm=$(vm_of "$n")
    vm_exists "$vms" "$vm" || die "$vm is not there. Deploy all the machines: computers deploy"
    addr[$n]=$(vm_ssh "$vm" sudo aither-node status | jq -r .tailnet)
  done

  # 3. Quiesce the notebook even on a retained main before stopping NFS.
  if [[ " ${names[*]} " == *" $main "* || " ${names[*]} " == *" $host "* ]] && vm_exists "$vms" "$mainvm"; then
    vm_ssh "$mainvm" sudo systemctl stop aither-notebook.service
  fi
  local hostvm
  hostvm=$(vm_of "$host")
  if [[ " ${names[*]} " == *" $host "* ]] && vm_exists "$vms" "$hostvm"; then
    vm_ssh "$hostvm" sudo aither-node stop
    say "Copy the shared directory from $hostvm to $hostvm-next..."
    vm_ssh "$hostvm" 'sudo tar -C /var/lib/aither/shared -cf - .' |
      vm_ssh "$hostvm-next" 'sudo install -d -m 0775 /var/lib/aither/shared && sudo tar -C /var/lib/aither/shared -xpf -'
  fi

  # 4. Start the roles: the share host first, then the others.
  local clients target console
  clients=$(for n in "${all[@]}"; do [[ $n == "$host" ]] || printf '%s\n' "${addr[$n]}"; done | jq -R . | jq -sc .)
  console=$(for n in "${all[@]}"; do printf '%s\t%s\n' "$n" "${addr[$n]}"; done |
    jq -Rsc --argjson c "$CLUSTER" --arg image "${image##*:}" --arg deployed "$(date -u '+%Y-%m-%d %H:%M UTC')" '
      {cluster: $c.name, backend: "exe.dev", image: $image, deployed: $deployed,
       machines: [split("\n")[] | select(. != "") | split("\t") as [$n, $a]
         | {name: $n, vm: $c.machines[$n].vm, roles: ($c.machines[$n].roles | join(" ")), tailnet: $a}],
       links: [{title: "Notebook", path: "/notebook/", note: "Python notebooks on the shared directory."}]}')
  local -a order=("$host")
  for n in "${all[@]}"; do [[ $n == "$host" ]] || order+=("$n"); done
  for n in "${order[@]}"; do
    target=$(vm_of "$n")
    [[ " ${names[*]} " == *" $n "* ]] && target="$target-next"
    if [[ $n == "$host" ]]; then
      vm_setup "$target" "$(node_json "$n" "$image" "$(jq -nc --argjson c "$clients" '{host: true, address: null, clients: $c}')" "$console")"
    else
      vm_setup "$target" "$(node_json "$n" "$image" "$(jq -nc --arg a "${addr[$host]}" '{host: false, address: $a, clients: []}')" "$console")"
    fi
    vm_ssh "$target" sudo aither-node apply
  done

  # 5. Replace the old VMs.
  for n in "${names[@]}"; do
    vm=$(vm_of "$n")
    if vm_exists "$vms" "$vm"; then
      say "Remove the old $vm..."
      vm_ssh "$vm" 'sudo tailscale logout' >/dev/null 2>&1 || true
      exe_api rm "$vm" >/dev/null
    fi
    exe_json rename "$vm-next" "$vm" >/dev/null
    vm_forget "$vm"
    vm_forget "$vm-next"
    vm_wait "$vm"
    vm_ssh "$vm" "sudo tailscale set --hostname=$vm" >/dev/null 2>&1 || true
  done

  # The HTTPS proxy of exe.dev sends https://<main>.exe.xyz/ to port 8000.
  exe_json share port "$mainvm" 8000 >/dev/null
  # The notebook checks no token: the login of exe.dev is the only lock, so
  # the main stays private. computers share gives others access.
  exe_json share set-private "$mainvm" >/dev/null
  say "The deploy is complete on: ${names[*]}"
}

exe_status() {
  local -a names
  mapfile -t names < <(names_or_all "$@")
  local vms n vm state facts
  vms=$(exe_vms)
  printf '%-12s %-24s %-14s %-10s %-16s %-10s %-8s %s\n' MACHINE VM ROLES VM-STATE TAILNET NOTEBOOK SHARE IMAGE
  for n in "${names[@]}"; do
    need_machine "$n"
    vm=$(vm_of "$n")
    state=$(jq -r --arg v "$vm" '.vms[] | select(.vm_name == $v) | .status' <<<"$vms")
    facts='{}'
    if [[ $state == running ]]; then
      facts=$(vm_ssh "$vm" sudo aither-node status 2>/dev/null) || facts='{}'
    fi
    printf '%-12s %-24s %-14s %-10s %-16s %-10s %-8s %s\n' "$n" "$vm" \
      "$(jq -r --arg n "$n" '.machines[$n].roles | join(",")' <<<"$CLUSTER")" "${state:-absent}" \
      "$(jq -r '.tailnet // "-"' <<<"$facts")" "$(jq -r '.notebook // "-"' <<<"$facts")" \
      "$(jq -r '.share // "-"' <<<"$facts")" "$(jq -r '.image // "-" | split(":") | last' <<<"$facts")"
  done
}

exe_notebook() {
  local vm
  vm=$(vm_of "$(jq -r .main <<<"$CLUSTER")")
  say "The main is private: log in with your exe.dev account, or with an"
  say "account that you share it with (computers share <email>)."
  say ""
  say "  console:   https://$vm.exe.xyz/"
  say "  notebook:  https://$vm.exe.xyz/notebook/"
}

# Who can open the console and the notebook of the main. Each user logs in
# to exe.dev; a link lets each person with the link log in.
exe_share() {
  local vm
  vm=$(vm_of "$(jq -r .main <<<"$CLUSTER")")
  case ${1:-} in
    "") exe_api share show "$vm" ;;
    link) exe_api share add-link "$vm" ;;
    remove)
      [[ -n ${2:-} ]] || die "usage: computers share remove <email>"
      exe_api share remove "$vm" "$2"
      ;;
    remove-link)
      [[ -n ${2:-} ]] || die "usage: computers share remove-link <token of the link>"
      exe_api share remove-link "$vm" "$2"
      ;;
    *@*) exe_api share add "$vm" "$1" ;;
    *) die "usage: computers share [<email> | link | remove <email> | remove-link <token>]" ;;
  esac
}

exe_ssh() {
  local vm
  need_machine "$1"
  vm=$(vm_of "$1")
  shift
  vm_dest "$vm"
  exec ssh "${MAC_SSH[@]}" -o "UserKnownHostsFile=$PWD/$KNOWN_HOSTS" -o StrictHostKeyChecking=accept-new \
    "${VM_OPTS[@]}" "$@"
}

exe_check() {
  say "cluster.toml: no errors. The backend is exe.dev."
  exe_json whoami >/dev/null
  say "exe.dev: your SSH key has access."
  local vms n vm
  vms=$(exe_vms)
  if vm_exists "$vms" "$(builder_vm)"; then
    say "The builder VM $(builder_vm) is there."
  else
    say "There is no builder VM $(builder_vm). Make it with: computers builder"
  fi
  if [[ $(jq -r .tailscale.enable <<<"$CLUSTER") == true && ! -s secrets/tailscale.key ]]; then
    say "[tailscale] is on, but secrets/tailscale.key is missing or empty."
  fi
  printf '%-12s %-24s %-14s %-5s %-7s %-6s %s\n' MACHINE VM ROLES CPUS MEMORY DISK STATE
  for n in $(machine_names); do
    vm=$(vm_of "$n")
    printf '%-12s %-24s %-14s %-5s %-7s %-6s %s\n' "$n" "$vm" \
      "$(jq -r --arg n "$n" '.machines[$n].roles | join(",")' <<<"$CLUSTER")" \
      "$(field "$n" cpus)" "$(field "$n" memory)" "$(field "$n" diskSize)" \
      "$(jq -r --arg v "$vm" '[.vms[] | select(.vm_name == $v) | .status] | first // "absent"' <<<"$vms")"
  done
}
