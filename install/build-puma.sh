#!/usr/bin/env bash
# Linux x86_64 maintainer build. The station consumes the checked-in files,
# including on the first app-only update from an older Windows installation.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
manifest=$root/install/packages.json
target=$root/app/vendor/windows
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"

fetch() {
  local url hash
  url=$(jq -er ".$1.url" "$manifest")
  hash=$(jq -er ".$1.sha256" "$manifest")
  curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$2"
  echo "$hash  $2" | sha256sum --check
}

fetch ruby ruby.7z
fetch llvm_mingw llvm.tar.xz
fetch puma puma.gem
fetch nio4r nio4r.gem
7z x -bd -y ruby.7z '*/include/*' '*/lib/libx64-ucrt-ruby400.dll.a' > /dev/null
tar -xf llvm.tar.xz
for gem in puma nio4r; do
  mkdir "$gem"
  tar -xOf "$gem.gem" data.tar.gz | tar -xz -C "$gem"
done

# Embedded HTTP server only. TLS terminates at the reverse proxy. On Windows
# nio4r uses its Ruby selector. Puma's HTTP parser is the only native extension.
mkdir -p out/puma
cp -r nio4r/lib/nio{,.rb} out/
cp nio4r/license.md out/nio4r-LICENSE.md
cp puma/LICENSE out/puma-LICENSE
cp puma/lib/puma.rb out/
cp puma/lib/puma/{binder,client,client_env,cluster_accept_loop_delay,configuration,const,detect,dsl,error_logger,events,http_parser_error,io_buffer,json_serialization,log_writer,null_io,plugin,reactor,response,server,server_plugin_control,thread_pool,util}.rb out/puma/
ruby=( "$work"/rubyinstaller-*-x64 )
headers=$ruby/include/ruby-4.0.0
(
  cd puma/ext/puma_http11
  "$work"/llvm-mingw-*/bin/x86_64-w64-mingw32-clang -shared -O2 -Wno-dll-attribute-on-redeclaration \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -DNDEBUG -s -Wl,--no-insert-timestamp \
    -I"$headers" -I"$headers/x64-mingw-ucrt" http11_parser.c puma_http11.c \
    "$ruby/lib/libx64-ucrt-ruby400.dll.a" -o "$work/out/puma/puma_http11.so"
)
if [[ ${1:-} == --write ]]; then
  mkdir -p "$target"
  cp -R out/. "$target/"
fi
diff -qr out "$target"
sha256sum out/puma/puma_http11.so
if [[ ${1:-} == --verify-bluray ]]; then
  compiler=( "$work"/llvm-mingw-*/bin )
  PATH="$compiler:$PATH" bash "$root/install/build-bluray.sh" --ci
fi
