{
  description = "An aither cluster";

  # Change cluster.toml, not this file.
  inputs.computers.url = "github:aither-computer/computers";

  outputs = { computers, ... }: computers.lib.mkCluster ./.;
}
