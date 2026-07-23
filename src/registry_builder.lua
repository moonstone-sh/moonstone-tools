package.path = package.path .. ";src/?.lua"
local utils = require("lib.utils")

-- Try to load dkjson; fall back to minimal canonical encoder
local json_ok, json = pcall(require, "dkjson")
if not json_ok then json = nil end

-- ── JSON (Minimal canonical fallback for recipe hashing) ───────────────────
local function to_json_canonical(val)
    if type(val) == "string" then
        return '"' .. val .. '"'
    elseif type(val) == "number" then
        return tostring(val)
    elseif type(val) == "boolean" then
        return tostring(val)
    elseif type(val) == "table" then
        local is_array = #val > 0
        if is_array then
            local out = "["
            for i, v in ipairs(val) do
                out = out .. to_json_canonical(v)
                if i < #val then out = out .. "," end
            end
            return out .. "]"
        else
            local keys = {}
            for k in pairs(val) do table.insert(keys, k) end
            table.sort(keys)
            local out = "{"
            for i, k in ipairs(keys) do
                out = out .. '"' .. k .. '":' .. to_json_canonical(val[k])
                if i < #keys then out = out .. "," end
            end
            return out .. "}"
        end
    end
    return "null"
end

local function encode_json(val)
    if json then
        return json.encode(val)
    end
    return to_json_canonical(val)
end

-- ── Logic ───────────────────────────────────────────────────────────────────

local function compute_recipe_hash(info)
    local recipe = {
        schema = "moonstone.recipe.v0",
        kind = "prebuilt-artifact",
        name = info.name,
        version = info.version,
        source_hash = info.source_hash,
        artifact_hash = info.artifact_hash,
        materializer = "unpack-artifact-v0",
        target = info.target,
        lua_api = info.lua_api or "",
        lua_abi = info.lua_abi,
        runtime = info.runtime or "",
        runtime_artifact_hash = info.runtime_artifact_hash or "",
        layout = { strip_components = info.strip_components },
        provides = info.provides,
    }

    if info.materialize then
        local m = info.materialize
        recipe.materializer = m.kind
        recipe.strategy = m.strategy or "command"
        if m.command then recipe.command = m.command end
        if m.args then recipe.args = m.args end
        if m.steps then recipe.steps = m.steps end
        if m.env then recipe.env = m.env end
        if m.collect then recipe.collect = m.collect end
    end

    local canonical = encode_json(recipe)
    return utils.b3(canonical)
end

local function create_deterministic_tar_gz(files, output_path)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    utils.mkdir(tmp_dir)
    
    for name, content in pairs(files) do
        local full_name = tmp_dir .. "/" .. name
        local dir = full_name:match("(.*)/")
        if dir then utils.mkdir(dir) end
        utils.write_file(full_name, content)
    end
    
    os.execute(string.format("tar -czf %s -C %s .", output_path, tmp_dir))
    utils.rm_rf(tmp_dir)
end

local function build_lua_artifact(raw_tarball, version, output_dir)
    local artifact_name = string.format("lua-%s-source-lua-5.4.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    
    os.execute(string.format("cp %s %s", raw_tarball, artifact_path))
    
    local f = io.open(raw_tarball, "rb")
    local raw_data = f:read("*a")
    f:close()
    local source_hash = utils.b3(raw_data)
    
    local artifact_info = {
        name = "lua",
        version = version,
        kind = "runtime",
        description = "Lua " .. version .. " source runtime",
        source_hash = source_hash,
        artifact_hash = source_hash,
        artifact_path = artifact_path,
        artifact_bytes = #raw_data,
        artifact_name = artifact_name,
        runtimes = {"lua@" .. version},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@" .. version,
        runtime_artifact_hash = source_hash,
        target = "source",
        strip_components = 1,
        materialize = {
            kind = "command",
            steps = {
                { command = "make", args = {"generic", "CC=zig cc", "MYCFLAGS=-fPIC -DLUA_USE_POSIX -DLUA_USE_DLOPEN", "MYLDFLAGS=-Wl,-E", "MYLIBS=-lm -ldl"} },
            },
            collect = {
                bin = { { name = "lua", path = "bin/lua" } },
            },
        },
        provides = {
            runtime = { { name = "lua", version = version, abi = "lua-5.4" } },
            bin = { { name = "lua", path = "bin/lua" } },
        },
    }
    return artifact_info
end

local function build_inspect_artifact(raw_tarball, version, output_dir)
    local artifact_name = string.format("inspect-%s.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    
    os.execute(string.format("cp %s %s", raw_tarball, artifact_path))
    
    local f = io.open(raw_tarball, "rb")
    local raw_data = f:read("*a")
    f:close()
    local source_hash = utils.b3(raw_data)
    
    return {
        name = "inspect",
        version = version,
        kind = "lib",
        description = "Human-readable representation of Lua tables",
        source_hash = source_hash,
        artifact_hash = source_hash,
        artifact_path = artifact_path,
        artifact_bytes = #raw_data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = source_hash,
        target = "source",
        strip_components = 1,
        provides = {
            lib = { { name = "inspect", path = "inspect.lua" } },
        },
    }
end

local function build_luassert_artifact(raw_tarball, version, output_dir)
    local artifact_name = string.format("luassert-%s.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    
    os.execute(string.format("cp %s %s", raw_tarball, artifact_path))
    
    local f = io.open(raw_tarball, "rb")
    local raw_data = f:read("*a")
    f:close()
    local source_hash = utils.b3(raw_data)
    
    return {
        name = "luassert",
        version = version,
        kind = "lib",
        description = "Assertion library for Lua",
        source_hash = source_hash,
        artifact_hash = source_hash,
        artifact_path = artifact_path,
        artifact_bytes = #raw_data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = source_hash,
        target = "source",
        strip_components = 1,
        provides = {
            lib = { { name = "luassert", path = "luassert.lua" } },
        },
    }
end

local function build_synthetic_cmodule_artifact(output_dir)
    local c_source = [=[#include <lua.h>
#include <lauxlib.h>

static int l_hello(lua_State *L) {
    lua_pushstring(L, "hello from synthetic cmodule");
    return 1;
}

int luaopen_synthetic_cmodule(lua_State *L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_hello);
    lua_setfield(L, -2, "hello");
    return 1;
}
]=]
    local files = { ["src/synthetic_cmodule.c"] = c_source }
    local artifact_name = "synthetic-cmodule-1.0.0.tar.gz"
    local artifact_path = output_dir .. "/" .. artifact_name
    create_deterministic_tar_gz(files, artifact_path)
    
    local f = io.open(artifact_path, "rb")
    local raw_data = f:read("*a")
    f:close()
    local artifact_hash = utils.b3(raw_data)
    
    return {
        name = "synthetic-cmodule",
        version = "1.0.0",
        kind = "lib",
        description = "Synthetic C module for testing",
        source_hash = artifact_hash,
        artifact_hash = artifact_hash,
        artifact_path = artifact_path,
        artifact_bytes = #raw_data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = artifact_hash,
        target = "native",
        strip_components = 0,
        provides = {
            lib = { { name = "synthetic_cmodule", path = "synthetic_cmodule.so" } },
        },
    }
end

local function blob_registry_path(hash)
    local h = hash:sub(4)
    return string.format("blobs/b3/%s/%s/%s.tar.gz", h:sub(1,2), h:sub(3,4), h)
end

local function write_descriptor(path, info)
    utils.mkdir(path:match("(.*)/"))
    
    local provides = ""
    if info.provides then
        for kind, items in pairs(info.provides) do
            provides = provides .. string.format("\n[artifact.provides.%s]\n", kind)
            for _, item in ipairs(items) do
                local line = ""
                for k, v in pairs(item) do
                    if type(v) == "string" then
                        line = line .. string.format('%s = "%s" ', k, v)
                    elseif type(v) == "number" then
                        line = line .. string.format('%s = %d ', k, v)
                    elseif type(v) == "boolean" then
                        line = line .. string.format('%s = %s ', k, tostring(v))
                    end
                end
                provides = provides .. "{ " .. line .. "}\n"
            end
        end
    end
    
    local content = string.format([=[
[package]
name = "%s"
version = "%s"
kind = "%s"
description = "%s"
readme = """
# %s

This is a synthetic package for Moonstone testing.
"""

[origin]
kind = "git"
url = "https://github.com/moonstone-lua/%s"

[recipe]
hash = "b3:%s"

[[artifact]]
target = "%s"
lua_abi = "%s"
runtime = "%s"
runtime_artifact_hash = "%s"
url = "%s"
hash = "b3:%s"
format = "tar.gz"
bytes = %d
%s
]=], info.name, info.version, info.kind, info.description, info.name, info.name,
        info.recipe_hash,
        info.target, info.lua_abi, info.runtime, info.runtime_artifact_hash,
        blob_registry_path(info.artifact_hash), info.artifact_hash,
        info.artifact_bytes, provides)
    
    utils.write_file(path, content)
end

local function write_index(registry_dir, artifact_infos)
    local index_path = registry_dir .. "/index.toml"
    
    local lines = {}
    for _, info in ipairs(artifact_infos) do
        table.insert(lines, string.format([=[
[[package]]
name = "%s"
version = "%s"
kind = "%s"
descriptor = "packages/%s/%s/package.toml"
descriptor_hash = "%s"
targets = ["%s"]
runtimes = ["%s"]
]=], info.name, info.version, info.kind, info.name, info.version,
            info.recipe_hash, info.target, info.runtime))
    end
    
    local index_content = table.concat(lines, "\n")
    utils.write_file(index_path, index_content)
    local index_hash = utils.b3(index_content)
    
    return index_hash, #index_content, "b3:0000", 0, "b3:0000", 0
end

local function write_registry_toml(registry_dir, index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes)
    local registry_toml = string.format([=[
[registry]
id = "moonstone-synthetic"
name = "Synthetic Test Registry"
protocol = "moonstone.registry.v0"
revision = 1
generated_at = "2026-05-17T00:00:00Z"
min_client = "0.1.0"

[index]
format = "toml"
url = "index.toml"
hash = "%s"
bytes = %d
revision = 1

[blobs]
algorithm = "blake3"
layout = "shard"

[capabilities]
runtimes = true
artifacts = true
source_packages = true
rocks_bridge = false
private = false
]=], index_hash, index_bytes)
    utils.write_file(registry_dir .. "/registry.toml", registry_toml)
end

local function build_registry(cache_dir, output_dir)
    print("Fetching artifacts...")
    local lua_exe = arg[-1] or "lua"
    os.execute(string.format("%s src/fetch_registry_artifacts.lua --cache-dir %s", lua_exe, cache_dir))
    
    local artifact_infos = {}
    local catalog = {
        { name = "lua", version = "5.4.7", builder = build_lua_artifact },
        { name = "lua", version = "5.4.6", builder = build_lua_artifact },
        { name = "inspect", version = "3.1.3", builder = build_inspect_artifact },
        { name = "inspect", version = "3.1.2", builder = build_inspect_artifact },
        { name = "luassert", version = "1.9.0", builder = build_luassert_artifact },
        { name = "luassert", version = "1.8.0", builder = build_luassert_artifact },
    }
    
    for _, item in ipairs(catalog) do
        local raw_tarball = string.format("%s/%s-%s.tar.gz", cache_dir, item.name, item.version)
        local info = item.builder(raw_tarball, item.version, output_dir)
        info.recipe_hash = compute_recipe_hash(info)
        table.insert(artifact_infos, info)
    end
    
    local c_info = build_synthetic_cmodule_artifact(output_dir)
    c_info.recipe_hash = compute_recipe_hash(c_info)
    table.insert(artifact_infos, c_info)
    
    local registry_dir = output_dir .. "/registry"
    utils.mkdir(registry_dir .. "/blobs/b3")
    
    for _, info in ipairs(artifact_infos) do
        local h = info.artifact_hash:sub(4)
        local shard_dir = string.format("%s/registry/blobs/b3/%s/%s", output_dir, h:sub(1,2), h:sub(3,4))
        utils.mkdir(shard_dir)
        local dest_path = registry_dir .. "/" .. blob_registry_path(info.artifact_hash)
        os.execute(string.format("mv %s %s", info.artifact_path, dest_path))
        info.artifact_path = dest_path
        print("[registry] blob: " .. dest_path)
    end
    
    for _, info in ipairs(artifact_infos) do
        local desc_path = string.format("%s/packages/%s/%s/package.toml", registry_dir, info.name, info.version)
        write_descriptor(desc_path, info)
        print("[registry] descriptor: " .. desc_path)
    end
    
    local index_hash, index_bytes, c_hash, c_bytes, cont_hash, cont_bytes = write_index(registry_dir, artifact_infos)
    write_registry_toml(registry_dir, index_hash, index_bytes, c_hash, c_bytes, cont_hash, cont_bytes)
    
    print("\nRegistry built at: " .. registry_dir)
end

-- ── Main ─────────────────────────────────────────────────────────────────────

local cache_dir = "fixtures/sandbox/.cache"
local output_dir = "sandbox"

for i = 1, #arg do
    if arg[i] == "--cache-dir" then cache_dir = arg[i+1]
    elseif arg[i] == "--output-dir" then output_dir = arg[i+1]
    end
end

utils.mkdir(output_dir)
build_registry(cache_dir, output_dir)
