# The computers CLI. It runs on the computer of the operator (macOS or
# Linux) and reaches the machines with SSH.
{
  writeShellApplication,
  coreutils,
  findutils,
  gawk,
  git,
  gnugrep,
  gnused,
  jq,
  nixos-anywhere,
  nixos-rebuild-ng,
  openssh,
  rsync,
  template,
}:
writeShellApplication {
  name = "computers";
  runtimeInputs = [
    coreutils
    findutils
    gawk
    git
    gnugrep
    gnused
    jq
    nixos-anywhere
    nixos-rebuild-ng
    openssh
    rsync
  ];
  runtimeEnv = {
    COMPUTERS_TEMPLATE = "${template}";
    COMPUTERS_EXE_BUILDER = "${./exe/builder.sh}";
  };
  # The exe.dev backend first: computers.sh ends with the call of main.
  text = builtins.readFile ./exe/exe.sh + builtins.readFile ./computers.sh;
  meta = {
    description = "Install and manage the machines of an aither cluster";
    mainProgram = "computers";
  };
}
