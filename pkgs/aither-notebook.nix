# ExecStartPre runs as aither in the user's notebook directory on both
# backends. A notebook and its data are editable and survive every restart.
{
  aither,
  coreutils,
  writeShellScript,
}:
writeShellScript "aither-notebook-first-start" ''
  umask 027
  exec ${coreutils}/bin/cp --update=none --no-preserve=mode \
    ${aither}/share/aither/examples/iris.{py,csv} .
''
