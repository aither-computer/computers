# The aither console (the dashboard of a cluster), compiled from the aither
# source with the pinned Bend, as the notebook server.
{
  stdenvNoCC,
  bend2,
  src,
}:
stdenvNoCC.mkDerivation {
  pname = "aither-console";
  version = "0-unstable-${src.shortRev or "dirty"}";
  inherit src;

  nativeBuildInputs = [ bend2 ];
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    bend console/main.bend -o aither-console
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 aither-console $out/bin/aither-console
    runHook postInstall
  '';

  meta = {
    description = "The aither console: the dashboard of a cluster";
    homepage = "https://aither.computer";
    mainProgram = "aither-console";
    inherit (bend2.meta) platforms;
  };
}
