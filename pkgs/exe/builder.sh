# The setup of the builder VM of an exe.dev cluster. computers runs it on
# the VM as the user exedev, who can use sudo with no password:
#
#   bash -s nix                Install Nix (multi-user) and configure it.
#   bash -s registry <flake>   Install the registry and skopeo from the
#                              flake, and start the registry.
#   bash -s push <flake>       Build the aither image of the flake, push it
#                              to the registry, and print its tag.
#
# Each step looks first at what is there, so it can run again.
set -euo pipefail

TOOLS=/var/lib/aither-builder/tools
NIX=/nix/var/nix/profiles/default/bin/nix

say() { printf 'builder: %s\n' "$*" >&2; }

step_nix() {
  if [[ ! -x $NIX ]]; then
    say "install Nix"
    curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install
    sh /tmp/nix-install --daemon --yes >/tmp/nix-install.log 2>&1 ||
      { tail -n 20 /tmp/nix-install.log >&2; exit 1; }
  fi
  if ! grep -q '^# aither builder' /etc/nix/nix.conf; then
    # The image is a large file. Nix collects garbage when the disk has
    # less than 5 GB free, up to 15 GB free.
    sudo tee -a /etc/nix/nix.conf >/dev/null <<'EOF'
# aither builder
experimental-features = nix-command flakes
trusted-users = root exedev
min-free = 5368709120
max-free = 16106127360
EOF
    sudo systemctl restart nix-daemon.service
  fi
  "$NIX" --version
}

step_registry() {
  local flake=$1
  sudo mkdir -p "$(dirname "$TOOLS")" /etc/aither /var/lib/aither-registry
  sudo "$NIX" build --out-link "$TOOLS" "$flake#packages.x86_64-linux.exe-builder"
  # The registry listens on 127.0.0.1:8000. The HTTPS proxy of exe.dev
  # gives it to the owner of the VM as https://<builder>.exe.xyz/.
  sudo tee /etc/aither/registry.yml >/dev/null <<'EOF'
version: 0.1
storage:
  filesystem:
    rootdirectory: /var/lib/aither-registry
  delete:
    enabled: true
http:
  addr: 127.0.0.1:8000
EOF
  sudo tee /etc/systemd/system/aither-registry.service >/dev/null <<EOF
[Unit]
Description=aither: the image registry of the cluster
After=network-online.target

[Service]
ExecStart=$TOOLS/bin/registry serve /etc/aither/registry.yml
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable aither-registry.service
  sudo systemctl restart aither-registry.service
  local _
  for _ in $(seq 1 20); do
    curl -fsS http://127.0.0.1:8000/v2/ >/dev/null 2>&1 && { say "the registry answers"; return 0; }
    sleep 1
  done
  say "the registry does not answer. Look at: journalctl -u aither-registry"
  exit 1
}

step_push() {
  local flake=$1 image tag
  image=$("$NIX" build --no-link --print-out-paths "$flake#packages.x86_64-linux.aither-image")
  # skopeo needs a file it can read more than one time. /tmp can be in
  # memory, so the file is in /var/tmp.
  trap 'rm -f /var/tmp/aither-image.tar' EXIT
  "$image" >/var/tmp/aither-image.tar
  tag=$("$NIX" eval --raw "$flake#packages.x86_64-linux.aither-image.imageTag")
  "$TOOLS/bin/skopeo" --insecure-policy copy --quiet --dest-tls-verify=false \
    "docker-archive:/var/tmp/aither-image.tar" "docker://127.0.0.1:8000/aither:$tag" >&2
  printf '%s\n' "$tag"
}

case ${1:-} in
  nix) step_nix ;;
  registry) step_registry "$2" ;;
  push) step_push "$2" ;;
  *)
    say "usage: builder.sh nix | registry <flake> | push <flake>"
    exit 1
    ;;
esac
