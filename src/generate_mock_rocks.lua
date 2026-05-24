local function mkdir(path)
    os.execute("mkdir -p " .. path)
end

local function write_file(path, content)
    local f = io.open(path, "wb")
    if f then
        f:write(content)
        f:close()
    end
end

local function create_tarball(files, dest)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    mkdir(tmp_dir)
    
    for name, content in pairs(files) do
        local full_name = tmp_dir .. "/" .. name
        -- ensure subdirectories exist
        local dir = full_name:match("(.*)/")
        if dir then mkdir(dir) end
        write_file(full_name, content)
        os.execute("chmod 755 " .. full_name)
    end
    
    os.execute(string.format("tar -czf %s -C %s .", dest, tmp_dir))
    os.execute("rm -rf " .. tmp_dir)
end

local function generate_mock_rocks(base_dir, port)
    mkdir(base_dir)
    
    -- 1. Builtin C Module Rock
    local c_source = [=[#include <lua.h>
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
]=]
    local rockspec_c = string.format([=[
package = "builtin-cmodule"
version = "0.1.0-1"
source = {
   url = "http://localhost:%d/builtin-cmodule-0.1.0.tar.gz"
}
build = {
   type = "builtin",
   modules = {
      ["builtin_cmodule"] = "test_c.c"
   }
}
]=], port)
    
    create_tarball({["test_c.c"] = c_source}, base_dir .. "/builtin-cmodule-0.1.0.tar.gz")
    write_file(base_dir .. "/builtin-cmodule-0.1.0-1.rockspec", rockspec_c)

    -- 2. Fakebin Rock
    local fakebin_lua = [=[#!/usr/bin/env lua
print("lua_args: " .. table.concat(arg, " "))
]=]
    local rockspec_bin = string.format([=[
package = "fakebin"
version = "1.0-1"
source = {
   url = "http://localhost:%d/fakebin-1.0.tar.gz"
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
]=], port)

    create_tarball({["fake.lua"] = fakebin_lua}, base_dir .. "/fakebin-1.0.tar.gz")
    write_file(base_dir .. "/fakebin-1.0-1.rockspec", rockspec_bin)

    -- 3. LuaRocks Manifest (simplified manual JSON)
    local manifest = [=[{
    "repository": {
        "builtin-cmodule": {
            "0.1.0-1": [{"arch": "rockspec"}]
        },
        "fakebin": {
            "1.0-1": [{"arch": "rockspec"}]
        }
    }
}]=]
    write_file(base_dir .. "/manifest-5.4.json", manifest)
end

if #arg < 2 then
    print("Usage: lua src/generate_mock_rocks.lua <dir> <port>")
    os.exit(1)
end

local base_dir = arg[1]
local port = tonumber(arg[2])

generate_mock_rocks(base_dir, port)

print(string.format("Serving mock rocks at port %d", port))
-- Fallback to python for serving since Lua has no built-in HTTP server
os.execute(string.format("cd %s && python3 -m http.server %d", base_dir, port))
