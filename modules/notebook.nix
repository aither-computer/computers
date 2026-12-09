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

  # The first start copies the demo notebook of aither. A save writes the
  # file, so the copy is the user's from then on.
  firstStart = pkgs.writeShellScript "aither-notebook-first-start" ''
    if [ ! -e ${notebook} ]; then
      install -m 0640 ${pkgs.aither}/share/aither/examples/demo.bend ${notebook}
    fi
  '';
in
lib.mkIf isMain {
  # The workspace has the layout of the aither repository. Thus a notebook
  # in notebooks/ imports a package as ../tensor/tensor.bend, as the
  # examples of aither do.
  systemd.tmpfiles.settings."20-aither-workspace" = {
    ${workspace}.d = owned;
    "${workspace}/notebooks".d = owned;
  }
  // lib.listToAttrs (
    map (
      p: lib.nameValuePair "${workspace}/${p}" { "L+".argument = "${pkgs.aither}/share/aither/${p}"; }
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
