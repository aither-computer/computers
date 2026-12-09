{
  description = "An aither cluster";

  # Change cluster.toml, not this file.
  inputs.computers.url = "git+ssh://git@github.com/aither-computer/computers.git";

  outputs = { computers, ... }: computers.lib.mkCluster ./.;
}
