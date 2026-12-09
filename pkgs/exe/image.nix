# The aither image for exe.dev VMs: exeuntu (the default image of exe.dev:
# Ubuntu with systemd, SSH and Tailscale), plus layers from Nix with the
# pinned Bend, the notebook server, the package folders of aither,
# nfs-utils, the aither-node script and its systemd units.
#
# exe.dev boots a VM from an image with its own kernel, so NixOS cannot run
# there. The services are plain systemd units. aither-node enables the ones
# that the roles of the VM need (aither-node.sh).
#
# The tag is the hash of the image, so a new build has a new tag. The
# result is a script that writes the image to its standard output
# (streamLayeredImage): the store keeps no second copy of exeuntu, and the
# builder needs no time to compress it.
{
  lib,
  dockerTools,
  writeShellApplication,
  writeTextDir,
  symlinkJoin,
  coreutils,
  gawk,
  jq,
  util-linux,
  nfs-utils,
  nginx,
  writeText,
  bend2,
  aither,
  aither-notebook,
  aither-console,
}:
let
  edgeConf = writeText "aither-edge.conf" ''
    daemon off;
    pid /run/aither-edge/nginx.pid;
    error_log stderr;
    events { worker_connections 256; }
    http {
      access_log off;
      client_body_temp_path /run/aither-edge/body;
      proxy_temp_path /run/aither-edge/proxy;
      fastcgi_temp_path /run/aither-edge/fastcgi;
      uwsgi_temp_path /run/aither-edge/uwsgi;
      scgi_temp_path /run/aither-edge/scgi;
      # A notebook file and a run of a cell (up to 120 s).
      client_max_body_size 16m;
      proxy_read_timeout 180s;
      proxy_http_version 1.1;
      server {
        listen 127.0.0.1:8000;
        location = /notebook { return 301 /notebook/$is_args$args; }
        location /notebook/ { proxy_pass http://127.0.0.1:8888/; }
        location / { proxy_pass http://127.0.0.1:8100; }
      }
    }
  '';
  # exeuntu, pinned by its digest. computers update does not change it:
  # change the digest and the hash here (nix-prefetch-docker prints both).
  exeuntu = dockerTools.pullImage {
    imageName = "ghcr.io/boldsoftware/exeuntu";
    imageDigest = "sha256:e4c6bec4194425cf3352c0504197a6c68487369eafe3552d9214f60898d44315";
    hash = "sha256-4Z9+hnVQj8JBqFD+Vkao2svb9WpOsMseTRN0ikINlxg=";
    finalImageName = "ghcr.io/boldsoftware/exeuntu";
    finalImageTag = "24.04";
    os = "linux";
    arch = "amd64";
  };

  nfs = lib.getBin nfs-utils;
  bend = lib.getExe bend2;
  shared = "/var/lib/aither/shared";
  workspace = "${shared}/workspace";

  node = writeShellApplication {
    name = "aither-node";
    runtimeInputs = [
      coreutils
      gawk
      jq
      util-linux
    ];
    runtimeEnv = {
      AITHER = "${aither}";
    };
    text = builtins.readFile ./aither-node.sh;
  };

  unit = name: text: writeTextDir "etc/systemd/system/${name}" text;

  units = symlinkJoin {
    name = "aither-units";
    paths = [
      # All aither services run in this slice. A Bend compile can grow with
      # no limit (aither research B1-L17). The limit keeps SSH alive.
      (unit "aither.slice" ''
        [Unit]
        Description=aither services and jobs

        [Slice]
        MemoryAccounting=yes
        MemoryMax=85%
      '')

      (unit "aither-nfs-mountd.service" ''
        [Unit]
        Description=aither: NFS mount daemon for the shared directory
        After=network-online.target tailscaled.service
        Wants=network-online.target

        [Service]
        ExecStart=${nfs}/bin/rpc.mountd --foreground -N 2 -N 3 --no-udp
        Restart=on-failure

        [Install]
        WantedBy=multi-user.target
      '')

      # NFS 4 only: no rpcbind, one TCP port (2049).
      (unit "aither-nfs.service" ''
        [Unit]
        Description=aither: the shared directory over NFS 4
        Requires=aither-nfs-mountd.service
        After=aither-nfs-mountd.service tailscaled.service

        [Service]
        Type=oneshot
        RemainAfterExit=yes
        ExecStartPre=/bin/sh -c 'mountpoint -q /proc/fs/nfsd || mount -t nfsd nfsd /proc/fs/nfsd'
        ExecStartPre=/usr/bin/mkdir -p /var/lib/nfs/v4recovery
        ExecStartPre=${nfs}/bin/exportfs -ra
        ExecStart=${nfs}/bin/rpc.nfsd -N 3 -V 4 8
        ExecReload=${nfs}/bin/exportfs -ra
        ExecStop=${nfs}/bin/rpc.nfsd 0
        ExecStopPost=${nfs}/bin/exportfs -au

        [Install]
        WantedBy=multi-user.target
      '')

      (unit "aither-share.service" ''
        [Unit]
        Description=aither: mount the shared directory of the share host
        After=network-online.target tailscaled.service
        Wants=network-online.target

        [Service]
        Type=oneshot
        RemainAfterExit=yes
        EnvironmentFile=/etc/aither/share.env
        ExecStart=/bin/sh -c 'mountpoint -q ${shared} || exec ${nfs}/bin/mount.nfs4 "$SHARE_ADDRESS:/" ${shared} -o vers=4.2,hard,timeo=600'
        # Lazy: when the share host is gone, a plain umount would wait.
        ExecStop=/usr/bin/umount -l ${shared}
        Restart=on-failure
        RestartSec=5

        [Install]
        WantedBy=multi-user.target
      '')

      # The notebook and the console take the token of the cluster
      # (secrets/access.token of the cluster directory). systemd gives it to
      # the service as a credential, so the user aither needs no access to
      # /var/lib/aither-secrets.
      (unit "aither-notebook.service" ''
        [Unit]
        Description=aither notebook server
        After=aither-share.service aither-nfs.service

        [Service]
        User=aither
        Group=aither
        Slice=aither.slice
        Environment=HOME=/var/lib/aither
        Environment=PATH=${lib.makeBinPath [ bend2 ]}:/usr/bin:/bin
        WorkingDirectory=${workspace}/notebooks
        LoadCredential=token:/var/lib/aither-secrets/access.token
        ExecStart=/bin/sh -c 'exec ${lib.getExe aither-notebook} ${workspace}/notebooks/demo.bend --port 8888 --bend ${bend} --token "$$(cat "$$CREDENTIALS_DIRECTORY/token")"'
        Restart=on-failure
        RestartSec=2
        NoNewPrivileges=true
        PrivateTmp=true

        [Install]
        WantedBy=multi-user.target
      '')

      (unit "aither-console.service" ''
        [Unit]
        Description=aither console: the dashboard of the cluster

        [Service]
        User=aither
        Group=aither
        Slice=aither.slice
        LoadCredential=token:/var/lib/aither-secrets/access.token
        ExecStart=/bin/sh -c 'exec ${lib.getExe aither-console} --facts /etc/aither/console.csv --port 8100 --token "$$(cat "$$CREDENTIALS_DIRECTORY/token")"'
        Restart=on-failure
        RestartSec=2
        NoNewPrivileges=true
        PrivateTmp=true

        [Install]
        WantedBy=multi-user.target
      '')

      # The front of the main on port 8000, the port of the HTTPS proxy of
      # exe.dev: / is the console, /notebook/ is the notebook.
      (unit "aither-edge.service" ''
        [Unit]
        Description=aither edge: the console and the notebook on port 8000
        After=aither-console.service aither-notebook.service

        [Service]
        DynamicUser=yes
        RuntimeDirectory=aither-edge
        ExecStart=${lib.getExe nginx} -c ${edgeConf} -p /run/aither-edge -e stderr
        ExecReload=/bin/kill -HUP $MAINPID
        Restart=on-failure

        [Install]
        WantedBy=multi-user.target
      '')
    ];
  };
in
dockerTools.streamLayeredImage {
  name = "aither";
  fromImage = exeuntu;
  # exeuntu has 50 layers. The overlay of a VM takes up to 127.
  maxLayers = 70;

  # Plain links into /nix/store. The directories of exeuntu stay as they are.
  extraCommands = ''
    mkdir -p etc/systemd/system usr/local/bin etc/aither
    for f in ${units}/etc/systemd/system/*; do
      ln -s "$(readlink -f "$f")" "etc/systemd/system/$(basename "$f")"
    done
    ln -s ${lib.getExe node} usr/local/bin/aither-node
    ln -s ${bend} usr/local/bin/bend
  '';

  # The configuration of exeuntu. An image built on an other image does not
  # get it by itself.
  config = {
    Cmd = [ "/usr/local/bin/init" ];
    User = "root";
    WorkingDir = "/home/exedev";
    Env = [
      "PATH=/usr/local/bin:/headless-shell:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
      "EXEUNTU=1"
    ];
    ExposedPorts = {
      "8000/tcp" = { };
      "9999/tcp" = { };
    };
    Labels = {
      "exe.dev/install-shelley" = "true";
      "exe.dev/login-user" = "exedev";
      "org.opencontainers.image.source" = "https://github.com/aither-computer/computers";
    };
  };
}
