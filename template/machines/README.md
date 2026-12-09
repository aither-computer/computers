# Extra NixOS configuration

Most clusters need only `cluster.toml`. For more, put NixOS modules here:

| File | Applies to |
| --- | --- |
| `all.nix` | Each machine |
| `<name>.nix` | The machine `<name>` of `cluster.toml` |

For example, `beta.nix` gives the machine `beta` a static address:

```nix
{
  networking.useDHCP = false;
  networking.interfaces.enp3s0.ipv4.addresses = [
    { address = "192.168.1.11"; prefixLength = 24; }
  ];
  networking.defaultGateway = "192.168.1.1";
  networking.nameservers = [ "192.168.1.1" ];
}
```

The modules can read the cluster in `config.aither.cluster` and this
machine in `config.aither.machine`. Run `nix run . -- deploy` to apply a
change.
