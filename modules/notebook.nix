# The main machine runs the aither notebook server. The server listens on
# 127.0.0.1 only. `computers notebook` opens an SSH tunnel to it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  isMain = lib.elem "main" config.aither.machine.roles;
  workspace = "/var/lib/aither/workspace";
  notebook = "${workspace}/notebooks/demo.bend";
  port = 8888;
  owned = {
    user = "aither";
    group = "aither";
    mode = "0750";
  };

  # The first start of each example copies it: the notebooks and data of
  # aither's examples/ (demo.bend, iris.bend, iris.csv, ...). A cell runs in
  # the directory of its notebook, so iris.bend finds iris.csv beside it. A
  # save writes the file, so a copy is the user's from then on.
  firstStart = pkgs.writeShellScript "aither-notebook-first-start" ''
    for p in ${pkgs.aither}/share/aither/examples/*; do
      f=${workspace}/notebooks/$(basename "$p")
      if [ -f "$p" ] && [ ! -e "$f" ]; then
        install -m 0640 "$p" "$f"
      fi
    done
  '';
in
lib.mkIf isMain {
  # The workspace has the layout of the aither repository. Thus a notebook
  # in notebooks/ imports a package as ../tensor/tensor.bend, as the
  # examples of aither do. The packages are copies, made again at each
  # boot and switch (C+): bend 2.0.37 refuses an import ../x/y.bend that
  # resolves into /nix/store ("the hub's files import the hub's").
  systemd.tmpfiles.settings."20-aither-workspace" = {
    ${workspace}.d = owned;
    "${workspace}/notebooks".d = owned;
  }
  // lib.listToAttrs (
    map (
      p: lib.nameValuePair "${workspace}/${p}" { "C+".argument = "${pkgs.aither}/share/aither/${p}"; }
    ) pkgs.aither.packages
  );

  systemd.services.aither-notebook = {
    description = "aither notebook server";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-tmpfiles-setup.service" ];
    path = [ config.aither.bend ];
    environment.HOME = "/var/lib/aither";
    serviceConfig = {
      User = "aither";
      Group = "aither";
      Slice = "aither.slice";
      WorkingDirectory = "${workspace}/notebooks";
      ExecStartPre = firstStart;
      ExecStart = "${lib.getExe pkgs.aither-notebook} ${notebook} --port ${toString port} --bend ${lib.getExe config.aither.bend}";
      Restart = "on-failure";
      RestartSec = 2;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ "/var/lib/aither" ];
    };
  };
}
