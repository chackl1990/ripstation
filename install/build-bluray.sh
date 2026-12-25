#!/usr/bin/env bash
# Maintainer build on Linux x86_64 with the llvm_mingw from packages.json
# on PATH, Meson 1.13.1 and Ninja. No compiler is needed on the station.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
vendor=$root/app/vendor/libbluray
archive=$vendor/libbluray-1.5.0.tar.xz
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
echo "f676408e91a5d321abf8b8d4dfdae36205c297dab5c54c3ec519639025f474a2  $archive" | sha256sum --check
tar -xf "$archive"
cmp libbluray-1.5.0/COPYING "$vendor/COPYING"
cat >cross.ini <<'CROSS'
[binaries]
c = 'x86_64-w64-mingw32-clang'
ar = 'llvm-ar'
strip = 'llvm-strip'
[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
[built-in options]
c_link_args = ['-Wl,--no-insert-timestamp', '-static']
CROSS
options=(--default-library static --buildtype release --wrap-mode=nodownload -Dauto_features=disabled)
meson setup win libbluray-1.5.0 --cross-file cross.ini "${options[@]}"
ninja -C win src/tools/bd_list_titles.exe
llvm-strip win/src/tools/bd_list_titles.exe
if [[ ${1:-} == --write ]]; then
  cp win/src/tools/bd_list_titles.exe "$vendor/"
fi
cmp win/src/tools/bd_list_titles.exe "$vendor/bd_list_titles.exe"
sha256sum "$vendor/bd_list_titles.exe"

if [[ ${1:-} == --ci ]]; then
  meson setup linux libbluray-1.5.0 "${options[@]}"
  ninja -C linux src/tools/bd_list_titles
  mkdir -p "$RUNNER_TEMP/bluray"
  cp linux/src/tools/bd_list_titles "$RUNNER_TEMP/bluray/"
  echo "$RUNNER_TEMP/bluray" >> "$GITHUB_PATH"
fi
