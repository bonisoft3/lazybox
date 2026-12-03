#!/bin/sh
set -e
DIR="$(dirname "$(readlink -f "$0")")"

bin="yq_$(uname -s | tr A-Z a-z)_$(uname -m | sed -e 's/x86_64/amd64/; s/aarch64/arm64/')"
if ! cmp -s "$DIR/yq.toml" "$DIR/$bin" 2>/dev/null; then
    tmp="$DIR/.$bin.$$"
    cp "$DIR/yq.toml" "$tmp"
    mv -f "$tmp" "$DIR/$bin" || { rm -f "$tmp"; exit 1; }
fi
"$DIR/../libexec/lazy-mise" trust -y -a -q .
exec "$DIR/../libexec/lazy-mise" tool-stub "$DIR/$bin" "$@"
