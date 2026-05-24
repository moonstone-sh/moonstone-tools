import os
import tarfile
import io
import hashlib
import json
import http.server
import socketserver
import sys

# Simple script to generate a mock LuaRocks-like directory structure
# and serve it over HTTP.

def create_tarball(files, dest):
    with tarfile.open(dest, "w:gz") as tar:
        for name, content in files.items():
            data = content.encode("utf-8")
            info = tarfile.TarInfo(name=name)
            info.size = len(data)
            info.mode = 0o755 # Make everything executable in mock rocks for simplicity
            tar.addfile(info, io.BytesIO(data))

def generate_mock_rocks(base_dir):
    os.makedirs(base_dir, exist_ok=True)
    
    # 1. Builtin C Module Rock
    c_source = """#include <lua.h>
#include <lauxlib.h>

static int l_hello(lua_State *L) {
    lua_pushstring(L, "hello from builtin c module");
    return 1;
}

int luaopen_builtin_cmodule(lua_State *L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_hello);
    lua_setfield(L, -2, "hello");
    return 1;
}
"""
    rockspec_c = """
package = "builtin-cmodule"
version = "0.1.0-1"
source = {
   url = "http://localhost:PORT/builtin-cmodule-0.1.0.tar.gz"
}
build = {
   type = "builtin",
   modules = {
      ["builtin_cmodule"] = "test_c.c"
   }
}
"""
    create_tarball({"test_c.c": c_source}, os.path.join(base_dir, "builtin-cmodule-0.1.0.tar.gz"))
    with open(os.path.join(base_dir, "builtin-cmodule-0.1.0-1.rockspec"), "w") as f:
        f.write(rockspec_c)

    # 2. Fakebin Rock
    fakebin_lua = """#!/usr/bin/env lua
print("lua_args: " .. table.concat(arg, " "))
"""
    rockspec_bin = """
package = "fakebin"
version = "1.0-1"
source = {
   url = "http://localhost:PORT/fakebin-1.0.tar.gz"
}
build = {
   type = "builtin",
   modules = {
      ["fake"] = "fake.lua"
   },
   install = {
      bin = { "fake.lua" }
   }
}
"""
    # Note: the zip layout for rocks is specific. 
    # Usually it's a flat list of files or a subdirectory.
    create_tarball({"fake.lua": fakebin_lua}, os.path.join(base_dir, "fakebin-1.0.tar.gz"))
    with open(os.path.join(base_dir, "fakebin-1.0-1.rockspec"), "w") as f:
        f.write(rockspec_bin)

    # 3. LuaRocks Manifest (simplified)
    manifest = {
        "repository": {
            "builtin-cmodule": {
                "0.1.0-1": [{"arch": "rockspec"}]
            },
            "fakebin": {
                "1.0-1": [{"arch": "rockspec"}]
            }
        }
    }
    with open(os.path.join(base_dir, "manifest-5.4.json"), "w") as f:
        json.dump(manifest, f)

if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: generate-mock-rocks.py <dir> <port>")
        sys.exit(1)
    
    base_dir = sys.argv[1]
    port = int(sys.argv[2])
    
    generate_mock_rocks(base_dir)
    
    # Update URLs in rockspecs
    for f in os.listdir(base_dir):
        if f.endswith(".rockspec"):
            p = os.path.join(base_dir, f)
            with open(p, "r") as rs:
                content = rs.read()
            with open(p, "w") as rs:
                rs.write(content.replace("PORT", str(port)))

    os.chdir(base_dir)
    Handler = http.server.SimpleHTTPRequestHandler
    with socketserver.TCPServer(("", port), Handler) as httpd:
        print(f"Serving mock rocks at port {port}")
        httpd.serve_forever()
