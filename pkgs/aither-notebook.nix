# The aither notebook server, compiled from the aither source with the
# pinned Bend (bend2 in nixpkgs, with clang).
{
  stdenvNoCC,
  bend2,
  src,
}:
stdenvNoCC.mkDerivation {
  pname = "aither-notebook";
  version = "0-unstable-${src.shortRev or "dirty"}";
  inherit src;

  nativeBuildInputs = [ bend2 ];
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    bend notebook/main.bend -o aither-notebook
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 aither-notebook $out/bin/aither-notebook
    runHook postInstall
  '';

  meta = {
    description = "The aither notebook server: a notebook for Bend, written in Bend";
    homepage = "https://aither.computer";
    mainProgram = "aither-notebook";
    inherit (bend2.meta) platforms;
  };
}
