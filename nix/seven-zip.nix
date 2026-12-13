{
  _7zz,
  runCommand,
}:
runCommand "7z-${_7zz.version}" {} ''
  mkdir -p $out/bin
  ln -s ${_7zz}/bin/7zz $out/bin/7z
''
