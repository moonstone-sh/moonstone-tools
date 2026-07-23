package.path = package.path .. ";src/?.lua"
local utils = require("lib.utils")

-- Try to load rocks; fall back to shell for missing ones
local json_ok, json = pcall(require, "dkjson")
if not json_ok then json = nil end

local socket_ok, socket = pcall(require, "socket")
if not socket_ok then socket = nil end
local http_ok, http = pcall(require, "socket.http")
if not http_ok then http = nil end

local function create_tarball(files, dest)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    utils.mkdir(tmp_dir)
    
    for name, content in pairs(files) do
        local full_name = tmp_dir .. "/" .. name
        local dir = full_name:match("(.*)/")
        if dir then utils.mkdir(dir) end
        utils.write_file(full_name, content)
        os.execute("chmod 755 " .. full_name)
    end
    
    os.execute(string.format("tar -czf %s -C %s .", dest, tmp_dir))
    utils.rm_rf(tmp_dir)
end

local function generate_mock_rocks(base_dir, port)
    utils.mkdir(base_dir)
    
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
    utils.write_file(base_dir .. "/builtin-cmodule-0.1.0-1.rockspec", rockspec_c)

    -- 2. Make build rock
    local make_files = {
        ["Makefile"] = [=[
all:
	@echo "OPENSSL_DIR=$$OPENSSL_DIR" > env.out
	@echo "CFLAGS=$$CFLAGS" >> env.out
	@echo "CPPFLAGS=$$CPPFLAGS" >> env.out
	@echo "LDFLAGS=$$LDFLAGS" >> env.out
	@mkdir -p "$(PREFIX)/lib/lua/$(LUA_ABI)"
	@cp env.out "$(PREFIX)/lib/lua/$(LUA_ABI)/env.out"
]=]
    }
    local rockspec_make = string.format([=[
package = "make-env-test"
version = "1.0-1"
source = {
   url = "http://localhost:%d/make-env-test-1.0.tar.gz"
}
build = {
   type = "make",
   build_pass = true,
   install_pass = false,
   variables = {
       PREFIX = "$(PREFIX)",
       LUA_ABI = "$(LUA_ABI)"
   }
}
]=], port)

    create_tarball(make_files, base_dir .. "/make-env-test-1.0.tar.gz")
    utils.write_file(base_dir .. "/make-env-test-1.0-1.rockspec", rockspec_make)

    -- 3. Fakebin Rock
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
    utils.write_file(base_dir .. "/fakebin-1.0-1.rockspec", rockspec_bin)

    -- 3. LuaRocks Manifest
    local manifest
    if json then
        manifest = json.encode({
            repository = {
                ["builtin-cmodule"] = {
                    ["0.1.0-1"] = {{ arch = "rockspec" }}
                },
                ["make-env-test"] = {
                    ["1.0-1"] = {{ arch = "rockspec" }}
                },
                ["fakebin"] = {
                    ["1.0-1"] = {{ arch = "rockspec" }}
                }
            }
        })
    else
        manifest = [=[{
    "repository": {
        "builtin-cmodule": {
            "0.1.0-1": [{"arch": "rockspec"}]
        },
        "make-env-test": {
            "1.0-1": [{"arch": "rockspec"}]
        },
        "fakebin": {
            "1.0-1": [{"arch": "rockspec"}]
        }
    }
}]=]
    end
    utils.write_file(base_dir .. "/manifest-5.4.json", manifest)
end

local function serve_mock_rocks(base_dir, port)
    if not socket then
        print("ERROR: luasocket not available; falling back to python3 http.server")
        os.execute(string.format("cd %s && python3 -m http.server %d", base_dir, port))
        return
    end

    local server = assert(socket.bind("127.0.0.1", port))
    server:settimeout(0.5)
    print(string.format("Serving mock rocks at http://127.0.0.1:%d", port))

    while true do
        local client = server:accept()
        if client then
            client:settimeout(2)
            local request = client:receive("*l")
            if request then
                local method, path = request:match("^(%S+)%s+(%S+)")
                -- drain headers
                while true do
                    local line = client:receive("*l")
                    if not line or line == "" then break end
                end

                if method == "GET" and path then
                    local file_path = base_dir .. path
                    local data = utils.read_file(file_path)
                    if data then
                        local ext = path:match("%.([^%.]+)$") or ""
                        local content_type = "application/octet-stream"
                        if ext == "json" then content_type = "application/json"
                        elseif ext == "rockspec" then content_type = "text/plain"
                        end
                        client:send("HTTP/1.1 200 OK\r\n")
                        client:send("Content-Type: " .. content_type .. "\r\n")
                        client:send("Content-Length: " .. #data .. "\r\n")
                        client:send("Connection: close\r\n\r\n")
                        client:send(data)
                    else
                        client:send("HTTP/1.1 404 Not Found\r\n")
                        client:send("Content-Length: 0\r\n")
                        client:send("Connection: close\r\n\r\n")
                    end
                else
                    client:send("HTTP/1.1 405 Method Not Allowed\r\n")
                    client:send("Content-Length: 0\r\n")
                    client:send("Connection: close\r\n\r\n")
                end
            end
            client:close()
        end
        socket.sleep(0.01)
    end
end

if #arg < 2 then
    print("Usage: lua src/generate_mock_rocks.lua <dir> <port>")
    os.exit(1)
end

local base_dir = arg[1]
local port = tonumber(arg[2])

generate_mock_rocks(base_dir, port)
serve_mock_rocks(base_dir, port)
