# Read the parsed cluster.toml and check it. The result is the cluster in a
# normal form (camelCase names, all defaults filled in). A wrong file stops
# the evaluation with one message that lists all the errors.
{ lib }:
toml:
let
  roles = [
    "main"
    "worker"
    "storage"
  ];
  systems = [
    "x86_64-linux"
    "aarch64-linux"
  ];
  gpus = [
    "none"
    "nvidia"
  ];
  backends = [
    "nixos"
    "exe"
  ];

  topKeys = [
    "name"
    "backend"
    "state_version"
    "timezone"
    "ssh_keys"
    "machines"
    "tailscale"
    "exe"
  ];
  machineKeys = [
    "address"
    "ssh_port"
    "roles"
    "disk"
    "data_disks"
    "system"
    "gpu"
  ];
  # An exe.dev VM: the CLI creates it, so it has a size, not an address or
  # disks.
  exeMachineKeys = [
    "roles"
    "cpus"
    "memory"
    "disk_size"
  ];
  tailscaleKeys = [
    "enable"
    "tags"
  ];
  exeKeys = [
    "builder"
    "public"
  ];

  quote = s: "\"${s}\"";
  list = xs: lib.concatMapStringsSep ", " quote xs;

  isText = v: builtins.isString v && v != "";
  isTextList = v: builtins.isList v && lib.all isText v;
  isName = s: builtins.match "[a-z][a-z0-9-]{0,62}" s != null;
  isDevice = s: isText s && lib.hasPrefix "/dev/" s;
  # A host name or an IPv4 address. The CLI always logs in as root, so the
  # address has no "user@". rsync and NFS need brackets for IPv6, so IPv6
  # does not work yet.
  isAddress = s: isText s && builtins.match "[^@:[:space:]]+" s != null;
  isKey = s: isText s && builtins.match "(ssh-|ecdsa-|sk-).+" s != null;

  unknownKeys =
    where: known: attrs:
    map (k: "${where}: unknown key ${quote k}. The known keys are ${list known}") (
      lib.subtractLists known (lib.attrNames attrs)
    );

  machinesIn = toml.machines or { };
  # The same, but safe to use when the file is wrong.
  machinesAttrs = if builtins.isAttrs machinesIn then machinesIn else { };
  tailscale = toml.tailscale or { };
  exe = toml.exe or { };
  backend = toml.backend or "nixos";
  isExe = backend == "exe";
  clusterName = toml.name or "aither";
  # A size for exe.dev: a number and an optional unit, for example "4GB".
  isSize = s: isText s && builtins.match "[0-9]+(G|GB|M|MB)?" s != null;
  # A size in MB. A number with no unit is in GB, as exe.dev reads it.
  megabytes =
    s:
    let
      m = builtins.match "([0-9]+)(G|GB|M|MB)?" s;
      n = lib.toInt (lib.head m);
      unit = lib.elemAt m 1;
    in
    if unit == "M" || unit == "MB" then n else n * 1024;

  machineErrors =
    name: m:
    let
      at = "[machines.${name}]";
      need =
        key: example: lib.optional (!(m ? ${key})) "${at}: add ${key}, for example ${key} = ${example}";
    in
    if !builtins.isAttrs m then
      [ "${at} must be a table" ]
    else
      lib.optional (
        !isName name
      ) "${at}: a name has 1 to 63 lowercase letters, digits and \"-\", and starts with a letter"
      ++ lib.optional (name == "all") "${at}: the name \"all\" is for machines/all.nix. Use an other name"
      ++ need "roles" "[\"worker\"]"
      ++ lib.optional (
        m ? roles && !(isTextList m.roles && m.roles != [ ])
      ) "${at}: roles must be a list with one or more of ${list roles}"
      ++ lib.optionals (m ? roles && isTextList m.roles) (
        map (r: "${at}: unknown role ${quote r}. The roles are ${list roles}") (
          lib.subtractLists roles m.roles
        )
      )
      ++ (if isExe then exeMachineErrors at m else nixosMachineErrors at need m);

  nixosMachineErrors =
    at: need: m:
    unknownKeys at machineKeys m
    ++ need "address" "\"192.168.1.10\""
    ++
      lib.optional (m ? address && !isAddress m.address)
        "${at}: address must be a host name or an IPv4 address, with no \"user@\" (IPv6 does not work yet)"
    ++ need "disk" "\"/dev/nvme0n1\""
    ++ lib.optional (
      m ? disk && !isDevice m.disk
    ) "${at}: disk must be a device path that starts with /dev/"
    ++ lib.optional (
      m ? data_disks && !(builtins.isList m.data_disks && lib.all isDevice m.data_disks)
    ) "${at}: data_disks must be a list of device paths that start with /dev/"
    ++ lib.optional (
      m ? data_disks && builtins.isList m.data_disks && m ? disk && lib.elem m.disk m.data_disks
    ) "${at}: the system disk ${m.disk} is also in data_disks"
    ++ lib.optional (
      m ? data_disks
      && builtins.isList m.data_disks
      && lib.length (lib.unique m.data_disks) != lib.length m.data_disks
    ) "${at}: data_disks has the same disk two times"
    ++ lib.optional (
      m ? ssh_port && !(builtins.isInt m.ssh_port && m.ssh_port > 0 && m.ssh_port < 65536)
    ) "${at}: ssh_port must be a number from 1 to 65535"
    ++ lib.optional (
      m ? system && !(lib.elem m.system systems)
    ) "${at}: system must be one of ${list systems}"
    ++ lib.optional (m ? gpu && !(lib.elem m.gpu gpus)) "${at}: gpu must be one of ${list gpus}";

  exeMachineErrors =
    at: m:
    map (
      k:
      if lib.elem k machineKeys then
        "${at}: ${k} is for a machine of your own. With backend = \"exe\", the CLI creates the VM. The known keys are ${list exeMachineKeys}"
      else
        "${at}: unknown key ${quote k}. The known keys are ${list exeMachineKeys}"
    ) (lib.subtractLists exeMachineKeys (lib.attrNames m))
    ++ lib.optional (
      m ? cpus && !(builtins.isInt m.cpus && m.cpus >= 1 && m.cpus <= 32)
    ) "${at}: cpus must be a number from 1 to 32"
    ++ lib.optional (m ? memory && !isSize m.memory) "${at}: memory must be a size, for example \"2GB\""
    ++ lib.optional (
      m ? memory && isSize m.memory && megabytes m.memory < 2048
    ) "${at}: memory must be 2GB or more (the smallest VM of exe.dev)"
    ++ lib.optional (
      m ? disk_size && !isSize m.disk_size
    ) "${at}: disk_size must be a size, for example \"20GB\"";

  withRole =
    role:
    lib.attrNames (
      lib.filterAttrs (
        _: m: builtins.isAttrs m && isTextList (m.roles or null) && lib.elem role m.roles
      ) machinesAttrs
    );
  mains = withRole "main";
  workers = withRole "worker";
  storages = withRole "storage";

  addresses = lib.filter isText (
    lib.mapAttrsToList (_: m: if builtins.isAttrs m then m.address or "" else "") machinesAttrs
  );
  sameAddress = lib.unique (lib.filter (a: lib.count (b: b == a) addresses > 1) addresses);

  # A Tailscale address (100.64.0.0/10 or a name in .ts.net) works only when
  # the installed machine joins the tailnet.
  isTailnet =
    a:
    let
      m = builtins.match "100\\.([0-9]+)\\.[0-9]+\\.[0-9]+" a;
      second = lib.toInt (lib.head m);
    in
    lib.hasSuffix ".ts.net" a || (m != null && second >= 64 && second <= 127);
  tailscaleOn = builtins.isAttrs tailscale && (tailscale.enable or false) == true;

  # The name of the VM of a machine on exe.dev. VM names are global on
  # exe.dev, so the name of the cluster is a part of it. A deploy makes a
  # new VM with "-next" at the end first.
  vmName = name: "${clusterName}-${name}";

  backendErrors =
    if !(lib.elem backend backends) then
      [ "backend must be one of ${list backends}" ]
    else if isExe then
      lib.optional (toml ? state_version)
        "state_version is for NixOS machines. Remove it: with backend = \"exe\", the VMs run the aither image"
      ++ lib.optional (
        toml ? ssh_keys
      ) "ssh_keys is for NixOS machines. Remove it: exe.dev VMs take the SSH keys of your exe.dev account"
      ++
        lib.optional (!(isText clusterName && isName clusterName))
          "name must have lowercase letters, digits and \"-\", and start with a letter: it is a part of the names of the VMs"
      ++ lib.optional (!builtins.isAttrs exe) "exe must be a table: [exe]"
      ++ lib.optionals (builtins.isAttrs exe) (
        unknownKeys "[exe]" exeKeys exe
        ++
          lib.optional (!(exe ? builder))
            "[exe]: add builder, the name of the VM that builds the image, for example builder = \"aither-build\""
        ++ lib.optional (
          exe ? builder && !(isText exe.builder && isName exe.builder)
        ) "[exe]: builder must be the name of a VM"
        ++ lib.optional (exe ? public && !builtins.isBool exe.public) "[exe]: public must be true or false"
      )
      ++ map (
        n: "[machines.${n}]: the VM name ${vmName n}-next is longer than 63 characters. Use a shorter name"
      ) (lib.filter (n: lib.stringLength "${vmName n}-next" > 63) (lib.attrNames machinesAttrs))
      ++
        lib.optional (lib.length (lib.attrNames machinesAttrs) > 1 && !tailscaleOn)
          "exe.dev VMs have no private network. A cluster of more than one VM needs [tailscale] enable = true, and an auth key in secrets/tailscale.key"
    else
      lib.optional (toml ? exe) "[exe] is for backend = \"exe\""
      ++
        lib.optional (!(toml ? state_version))
          "add state_version, for example state_version = \"26.11\". Do not change it after the first install"
      ++ lib.optional (
        toml ? state_version && !isText toml.state_version
      ) "state_version must be a string, for example \"26.11\""
      ++
        lib.optional (!(toml ? ssh_keys && isTextList toml.ssh_keys && toml.ssh_keys != [ ]))
          "add one or more SSH public keys to ssh_keys. Without a key, you cannot log in to the machines after the install"
      ++ lib.optionals (toml ? ssh_keys && isTextList toml.ssh_keys) (
        map (k: "ssh_keys: ${quote k} is not an SSH public key") (lib.filter (k: !isKey k) toml.ssh_keys)
      );

  errors =
    unknownKeys "cluster.toml" topKeys toml
    ++ lib.optional (toml ? name && !isText toml.name) "name must be a string"
    ++ lib.optional (
      toml ? timezone && !isText toml.timezone
    ) "timezone must be a string, for example \"UTC\""
    ++ backendErrors
    ++ lib.optional (!builtins.isAttrs machinesIn) "machines must be tables: [machines.<name>]"
    ++ lib.optional (machinesIn == { }) "add a [machines.<name>] table for each machine"
    ++ lib.concatLists (lib.mapAttrsToList machineErrors machinesAttrs)
    ++ lib.optional (machinesAttrs != { } && mains == [ ]) "give the role \"main\" to one machine"
    ++ lib.optional (
      lib.length mains > 1
    ) "only one machine can have the role \"main\" (now: ${list mains})"
    ++ lib.optional (
      machinesAttrs != { } && workers == [ ]
    ) "give the role \"worker\" to one or more machines. The main can also be a worker"
    ++ lib.optional (
      lib.length storages > 1
    ) "only one machine can have the role \"storage\" (now: ${list storages})"
    ++ map (a: "two or more machines have the address ${quote a}") sameAddress
    ++ lib.optionals (!tailscaleOn) (
      map (
        a:
        "the address ${quote a} is on a tailnet, but [tailscale] has no enable = true. After the install, the machine would not join the tailnet, and the address would not work. Use the LAN address, or enable [tailscale] and put an auth key in secrets/tailscale.key"
      ) (lib.filter isTailnet addresses)
    )
    ++ lib.optional (!builtins.isAttrs tailscale) "tailscale must be a table: [tailscale]"
    ++ lib.optionals (builtins.isAttrs tailscale) (
      unknownKeys "[tailscale]" tailscaleKeys tailscale
      ++ lib.optional (
        tailscale ? enable && !builtins.isBool tailscale.enable
      ) "[tailscale]: enable must be true or false"
      ++ lib.optional (
        tailscale ? tags && !(isTextList tailscale.tags && lib.all (lib.hasPrefix "tag:") tailscale.tags)
      ) "[tailscale]: tags must be a list of strings that start with \"tag:\""
    );

  machine =
    name: m:
    if isExe then
      rec {
        inherit name;
        inherit (m) roles;
        vm = vmName name;
        address = "${vm}.exe.xyz";
        cpus = m.cpus or 1;
        memory = m.memory or "2GB";
        diskSize = m.disk_size or "20GB";
        sshPort = 22;
        disk = null;
        dataDisks = [ ];
        system = "x86_64-linux";
        gpu = "none";
      }
    else
      {
        inherit name;
        inherit (m) address roles disk;
        sshPort = m.ssh_port or 22;
        dataDisks = m.data_disks or [ ];
        system = m.system or "x86_64-linux";
        gpu = m.gpu or "none";
      };

  main = lib.head mains;
  storage = if storages == [ ] then null else lib.head storages;
in
if errors != [ ] then
  throw (
    "cluster.toml has ${toString (lib.length errors)} error(s):\n"
    + lib.concatMapStrings (e: "  - ${e}\n") errors
  )
else
  {
    name = clusterName;
    inherit backend;
    stateVersion = toml.state_version or null;
    timezone = toml.timezone or "UTC";
    sshKeys = toml.ssh_keys or [ ];
    machines = lib.mapAttrs machine machinesIn;
    inherit main storage workers;
    # The machine that keeps /var/lib/aither/shared: the storage machine,
    # or else the main.
    shareHost = if storage != null then storage else main;
    tailscale = {
      enable = tailscale.enable or false;
      tags = tailscale.tags or [ ];
    };
    # exe.dev: the builder VM builds the image and keeps it in its registry.
    # public: the notebook of the main is open to the internet; anyone can
    # load the page, and the token of the notebook is the only lock.
    exe =
      if isExe then
        {
          inherit (exe) builder;
          registry = "${exe.builder}.exe.xyz";
          public = exe.public or false;
        }
      else
        null;
  }
