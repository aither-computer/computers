# The package folders and the examples of aither, from the aither source.
# No compile step: a machine gets the source, and Bend compiles a notebook
# cell or a job when it runs. A package folder has a VERSION file (see the
# README of aither).
{
  lib,
  runCommand,
  src,
}:
let
  packages = lib.attrNames (
    lib.filterAttrs (name: type: type == "directory" && builtins.pathExists "${src}/${name}/VERSION") (
      builtins.readDir "${src}"
    )
  );
in
runCommand "aither-${src.shortRev or "dirty"}"
  {
    # The names of the package folders, for the workspace of the notebook.
    passthru = { inherit packages; };
    meta = {
      description = "The package folders and the examples of aither";
      homepage = "https://aither.computer";
    };
  }
  ''
    mkdir -p $out/share/aither
    ${lib.concatMapStringsSep "\n" (p: "cp -r ${src}/${p} $out/share/aither/${p}") (
      packages ++ [ "examples" ]
    )}
  ''
