#!/usr/bin/env bash
set -euo pipefail

# Verify that a Linux Lua runtime exports its C API for dynamically loaded
# Lua modules. The module deliberately leaves lua_pushstring unresolved until
# require() loads it from the interpreter process.

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 <path-to-lua-runtime>" >&2
    exit 2
fi

LUA="$1"
if [[ "$(uname -s)" != "Linux" ]]; then
    echo "Skipping native linkage probe outside Linux."
    exit 0
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

cat > "$WORK_DIR/native_probe.c" <<'EOF'
#include "lua.h"

int luaopen_native_probe(lua_State *state) {
    lua_pushstring(state, "native linkage works");
    return 1;
}
EOF

zig cc -shared -fPIC -I"$(dirname "$LUA")/../include" "$WORK_DIR/native_probe.c" -o "$WORK_DIR/native_probe.so"
LUA_CPATH="$WORK_DIR/?.so;;" "$LUA" -e 'assert(require("native_probe") == "native linkage works")'
echo "PASS: dynamically loaded Lua C module resolves Lua API symbols"
