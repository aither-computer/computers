# aither-node: set up an exe.dev VM for its roles in an aither cluster.
#
# The aither image has this script. The computers CLI writes
# /etc/aither/node.json and the secrets, then runs `aither-node apply` as
# root. apply can run again at any time: each step looks first at what is
# there. The units in /etc/systemd/system come with the image, and apply
# enables the ones that the roles need.
#
# node.json:
#   {"cluster": "aither", "name": "main", "vm": "aither-main",
#    "roles": ["main", "worker"],
#    "tailscale": {"enable": true, "tags": ["tag:aither"]},
#    "share": {"host": true, "address": null, "clients": ["100.64.0.2"]}}
#
# share.host: this VM keeps /var/lib/aither/shared and exports it with
# NFS 4 to the tailnet addresses in share.clients. Else share.address is
# the tailnet address of the share host, and this VM mounts it.
#
# writeShellApplication sets errexit, nounset and pipefail. The image sets
# AITHER_VERSION to the version of the installed binary.

NODE=/etc/aither/node.json
STATE=/var/lib/aither
SHARED=$STATE/shared
WORKSPACE=$SHARED/workspace
SECRETS=/var/lib/aither-secrets
SYSTEMCTL=/usr/bin/systemctl
TAILSCALE=/usr/bin/tailscale

say() { printf 'aither-node: %s\n' "$*" >&2; }
die() {
  say "$*"
  exit 1
}

has_role() { jq -e --arg r "$1" '.roles | index($r) != null' "$NODE" >/dev/null; }
get() { jq -r "$1" "$NODE"; }
as_aither() { /usr/sbin/runuser -u aither -- "$@"; }

# The user aither has the same uid on each machine, as on NixOS machines.
# Thus the owner of a file on the shared directory is the same everywhere.
user() {
  getent group aither >/dev/null || /usr/sbin/groupadd --system --gid 900 aither
  getent passwd aither >/dev/null ||
    /usr/sbin/useradd --system --uid 900 --gid 900 --home-dir "$STATE" \
      --shell /usr/sbin/nologin aither
  install -d -o aither -g aither -m 0750 "$STATE"
  install -d -o root -g root -m 0700 "$SECRETS"
  install -d -m 0755 "$SHARED"
}

tailnet() {
  [[ $(get .tailscale.enable) == true ]] || return 0
  local vm tags
  vm=$(get .vm)
  tags=$(get '.tailscale.tags | join(",")')
  "$SYSTEMCTL" enable --now tailscaled.service
  if "$TAILSCALE" status >/dev/null 2>&1; then
    "$TAILSCALE" set --hostname="$vm"
    return 0
  fi
  [[ -s $SECRETS/tailscale.key ]] || die "$SECRETS/tailscale.key is missing, so the VM cannot join the tailnet"
  "$TAILSCALE" up --auth-key="file:$SECRETS/tailscale.key" --hostname="$vm" \
    ${tags:+--advertise-tags="$tags"}
}

# The share host exports the shared directory to the other machines of the
# cluster, and to no other address of the tailnet.
share_host() {
  install -d -o aither -g aither -m 0775 "$SHARED"
  local clients
  clients=$(get '[.share.clients[] | . + "(rw,sync,no_subtree_check,fsid=0)"] | join(" ")')
  "$SYSTEMCTL" disable --now aither-share.service 2>/dev/null || true
  if [[ -z $clients ]]; then
    "$SYSTEMCTL" disable --now aither-nfs.service aither-nfs-mountd.service 2>/dev/null || true
    return 0
  fi
  printf '%s %s\n' "$SHARED" "$clients" >/etc/exports
  "$SYSTEMCTL" enable aither-nfs-mountd.service aither-nfs.service
  "$SYSTEMCTL" restart aither-nfs-mountd.service aither-nfs.service
}

share_client() {
  local address
  address=$(get .share.address)
  [[ $address != null ]] || die "node.json has no share.address"
  "$SYSTEMCTL" disable --now aither-nfs.service aither-nfs-mountd.service 2>/dev/null || true
  printf 'SHARE_ADDRESS=%s\n' "$address" >/etc/aither/share.env
  "$SYSTEMCTL" enable aither-share.service
  "$SYSTEMCTL" restart aither-share.service
}

# The shared workspace survives replacement of the main VM. The notebook
# unit installs missing examples without changing the rest of the workspace.
# NFS maps root to nobody, so the user aither makes the files.
notebook() {
  as_aither mkdir -p "$WORKSPACE/notebooks"
  as_aither chmod 0750 "$WORKSPACE" "$WORKSPACE/notebooks"
}

# The facts of the console: the cluster, its machines and the installed CLI.
console_facts() {
  jq -r --arg version "$AITHER_VERSION" '.console as $c
    | (["cluster", $c.cluster, $c.backend, $c.image, $c.deployed] | @csv),
      ($c.machines[] | ["machine", .name, .vm, .roles, .tailnet] | @csv),
      ($c.links[] | ["link", .title, .path, .note] | @csv),
      (["package", "aither", $version] | @csv)' "$NODE" >/etc/aither/console.csv.new
  mv /etc/aither/console.csv.new /etc/aither/console.csv
}

# The main: the notebook, the console, and the edge on port 8000 in front
# of both.
main_role() {
  notebook
  console_facts
  local u
  for u in aither-notebook aither-console aither-edge; do
    "$SYSTEMCTL" enable "$u.service"
    "$SYSTEMCTL" restart "$u.service"
  done
  # A successful systemd start does not mean either service can open the
  # copied workspace. Fail before the operator replaces the existing VMs.
  local route
  for route in / /notebook/; do
    curl --fail --silent --show-error --retry 4 --retry-connrefused \
      --max-time 5 --retry-max-time 20 --output /dev/null "http://127.0.0.1:8000$route"
  done
}

# The first step on a new VM: the user aither, the time zone and the
# tailnet. Prints the tailnet address. node.json needs no share yet.
cmd_join() {
  [[ -f $NODE ]] || die "$NODE is missing. The computers CLI writes it."
  user
  /usr/bin/timedatectl set-timezone "$(get '.timezone // "UTC"')" || true
  "$SYSTEMCTL" daemon-reload
  tailnet
  if [[ $(get .tailscale.enable) == true ]]; then
    "$TAILSCALE" ip -4 | head -n 1
  fi
}

cmd_apply() {
  cmd_join >/dev/null
  if [[ $(get .share.host) == true ]]; then share_host; else share_client; fi
  if has_role main; then
    main_role
  else
    "$SYSTEMCTL" disable --now aither-edge.service aither-console.service aither-notebook.service 2>/dev/null || true
  fi
  say "$(get .vm): $(get '.roles | join(", ")')"
}

# Stop the services that use the shared directory, before the VM is
# replaced. On the share host, the NFS server stops too: the clients then
# hold no lease on a file, and nothing writes during the copy.
cmd_stop() {
  "$SYSTEMCTL" stop aither-notebook.service 2>/dev/null || true
  "$SYSTEMCTL" stop aither-nfs.service aither-nfs-mountd.service 2>/dev/null || true
}

# The facts that the CLI reads, as one JSON object.
cmd_status() {
  local ip=""
  if [[ -f $NODE && $(get .tailscale.enable) == true ]]; then
    ip=$("$TAILSCALE" ip -4 2>/dev/null | head -n 1 || true)
  fi
  jq -n --arg image "$( [[ -f $NODE ]] && get '.image // ""')" --arg ip "$ip" \
    --arg notebook "$("$SYSTEMCTL" is-active aither-notebook.service 2>/dev/null || true)" \
    --arg share "$(mountpoint -q "$SHARED" && echo mounted || echo local)" \
    --arg system "$("$SYSTEMCTL" is-system-running 2>/dev/null || true)" \
    '{image: $image, tailnet: $ip, notebook: $notebook, share: $share, system: $system}'
}

case ${1:-} in
  join) cmd_join ;;
  apply) cmd_apply ;;
  stop) cmd_stop ;;
  status) cmd_status ;;
  *) die "usage: aither-node join|apply|stop|status" ;;
esac
