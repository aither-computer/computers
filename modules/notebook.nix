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
  owned = {
    user = "aither";
    group = "aither";
    mode = "0750";
  };

  firstStart = pkgs.callPackage ../pkgs/aither-notebook.nix { };
in
lib.mkIf isMain {
  systemd.tmpfiles.settings."20-aither-workspace" = {
    ${workspace}.d = owned;
    "${workspace}/notebooks".d = owned;
  };

  systemd.services.aither-notebook = {
    description = "aither notebook server";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-tmpfiles-setup.service" ];
    environment.HOME = "/var/lib/aither";
    serviceConfig = {
      User = "aither";
      Group = "aither";
      Slice = "aither.slice";
      WorkingDirectory = "${workspace}/notebooks";
      ExecStartPre = firstStart;
      # Only the private exe.dev proxy can use --open. SSH uses the token.
      ExecStart = "${lib.getExe pkgs.aither} notebook iris.py --port 8888";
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
