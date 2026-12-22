# Exercise the actual service as the non-root user on a writable workspace.
# No installer, credentials, private inventory or network access required.
{ pkgs, aither }:
(pkgs.extend (_: _: { inherit aither; })).testers.runNixOSTest {
  name = "aither-notebook-upgrade";
  nodes.machine = {
    imports = [ ../modules/notebook.nix ];
    options.aither.machine.roles = pkgs.lib.mkOption {
      type = pkgs.lib.types.listOf pkgs.lib.types.str;
      default = [ "main" ];
    };
    config = {
      users.groups.aither.gid = 900;
      users.users.aither = {
        uid = 900;
        group = "aither";
        isSystemUser = true;
        home = "/var/lib/aither";
      };
      systemd.tmpfiles.rules = [
        "d /var/lib/aither 0755 aither aither -"
        "f /var/lib/aither/workspace/notebooks/saved.bend 0640 aither aither - precious"
      ];
      environment.systemPackages = [ pkgs.curl ];
    };
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("aither-notebook.service")
    machine.wait_for_open_port(8888)
    root = "/var/lib/aither/workspace/notebooks"
    url = machine.succeed("journalctl -u aither-notebook -o cat | grep '^http://' | tail -1").strip()
    assert url.startswith("http://127.0.0.1:8888/?token=")
    machine.fail("curl -fsS http://127.0.0.1:8888/")
    page = machine.succeed(f"curl -fsS '{url}'")
    import re
    match = re.search('data-csrf="([0-9a-f]+)"', page)
    assert match is not None
    csrf = match.group(1)
    run = url.replace('/?', '/run?')
    save = url.replace('/?', '/save?')
    post = f"curl -fsS -H 'Origin: http://127.0.0.1:8888' -H 'X-CSRF-Token: {csrf}'"
    results = machine.succeed(f"{post} --data-binary @{root}/iris.py '{run}'")
    assert '100.0%' in results and 'Iris-virginica' in results, results
    machine.succeed(f"{post} --data-binary 'print(42)' '{save}'")
    machine.succeed("systemctl restart aither-notebook")
    machine.wait_for_open_port(8888)
    machine.succeed(f"cd {root} && grep -Fx 'print(42)' iris.py && grep -Fx precious saved.bend && test -s runs/latest")
  '';
}
