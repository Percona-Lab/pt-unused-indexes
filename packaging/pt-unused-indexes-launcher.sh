#!/bin/sh
# pt-unused-indexes launcher for the Linux bundle: runs the binary built for this machine's architecture.
# The bundle holds this script (as pt-unused-indexes) next to pt-unused-indexes-linux-amd64 and pt-unused-indexes-linux-arm64.
# It may be called through a symlink (e.g. /usr/local/bin/pt-unused-indexes), so resolve its real location first.
self=$(readlink -f "$0" 2>/dev/null || echo "$0")
dir=$(dirname "$self")
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) echo "pt-unused-indexes: no binary for architecture $(uname -m) (supported: x86_64, aarch64)" >&2; exit 1 ;;
esac
exec "$dir/pt-unused-indexes-linux-$arch" "$@"
