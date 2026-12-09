# The aither model server (predictions from a recorded run), compiled from the aither
# source with the pinned Bend, as the notebook server.
{
  stdenvNoCC,
  bend2,
  src,
}:
stdenvNoCC.mkDerivation {
  pname = "aither-serve";
  version = "0-unstable-${src.shortRev or "dirty"}";
  inherit src;

  nativeBuildInputs = [ bend2 ];
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    bend serve/main.bend -o aither-serve
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 aither-serve $out/bin/aither-serve
    runHook postInstall
  '';

  meta = {
    description = "The aither model server: predictions from the model of a recorded run";
    homepage = "https://aither.computer";
    mainProgram = "aither-serve";
    inherit (bend2.meta) platforms;
  };
}
