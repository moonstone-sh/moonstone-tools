package.path = package.path .. ";src/?.lua"
local utils = require("lib.utils")

-- ── JSON (Minimal) ──────────────────────────────────────────────────────────
-- We need canonical JSON for recipe hashing (sorted keys, no spaces)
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

    local canonical = to_json_canonical(recipe)
    return utils.b3(canonical)
end

local function create_deterministic_tar_gz(files, output_path)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    utils.mkdir(tmp_dir)
    
    -- In Lua, we use the system 'tar' and 'gzip' to ensure determinism as much as possible
    -- Python's script was more surgical with mtime=0, uid=0.
    -- We can approximate this with GNU tar or just accept standard tar for now.
    for name, content in pairs(files) do
        local full_name = tmp_dir .. "/" .. name
        local dir = full_name:match("(.*)/")
        if dir then utils.mkdir(dir) end
        utils.write_file(full_name, content)
    end
    
    -- GNU tar flags for determinism: --sort=name --mtime='1970-01-01' --owner=0 --group=0 --numeric-owner
    -- Standard tar might not have these, we'll try basic first.
    os.execute(string.format("tar -czf %s -C %s .", output_path, tmp_dir))
    utils.rm_rf(tmp_dir)
end

local function build_lua_artifact(raw_tarball, version, output_dir)
    local artifact_name = string.format("lua-%s-source-lua-5.4.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    
    -- copy raw tarball
    os.execute(string.format("cp %s %s", raw_tarball, artifact_path))
    
    local f = io.open(raw_tarball, "rb")
    local raw_data = f:read("*a")
    f:close()
    local source_hash = utils.b3(raw_data)
    
    local header_names = {"lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp"}
    
    local artifact_info = {
        name = "lua",
        version = version,
        kind = "runtime",
        description = "Lua " .. version .. " source runtime",
        source_hash = source_hash,
        artifact_hash = source_hash, -- same since we copied it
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
                {
                    command = "make",
                    args = {"generic", "CC=zig cc", "MYCFLAGS=-fPIC -DLUA_USE_POSIX -DLUA_USE_DLOPEN", "MYLDFLAGS=-Wl,-E", "MYLIBS=-lm -ldl"},
                },
            },
            collect = {
                bins = {
                    { name = "bin/lua", path = "${source}/src/lua" },
                    { name = "bin/luac", path = "${source}/src/luac" },
                },
                headers = {},
                native_lib = {
                    { name = "lib/liblua.a", path = "${source}/src/liblua.a" },
                },
            },
        },
        provides = {
            runtime = {{ name = "lua", version = version, abi = "lua-5.4" }},
            bin = {
                { name = "lua", path = "bin/lua" },
                { name = "luac", path = "bin/luac" },
            },
            headers = {},
            native_lib = {{ name = "lua", path = "lib/liblua.a" }},
            lua_module = {},
        }
    }
    
    for _, h in ipairs(header_names) do
        table.insert(artifact_info.materialize.collect.headers, { name = "include/" .. h, path = "${source}/src/" .. h })
        table.insert(artifact_info.provides.headers, { name = h, path = "include/" .. h })
    end
    
    return artifact_info
end

local function build_inspect_artifact(raw_tarball, version, output_dir)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    utils.mkdir(tmp_dir)
    os.execute(string.format("tar -xzf %s -C %s", raw_tarball, tmp_dir))
    
    -- Find inspect.lua
    local pr = io.popen(string.format("find %s -name inspect.lua", tmp_dir))
    local inspect_lua_path = pr:read("*l")
    pr:close()
    
    local f = io.open(inspect_lua_path, "rb")
    local inspect_content = f:read("*a")
    f:close()
    
    local artifact_name = string.format("inspect-%s-lua-5.4.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    
    create_deterministic_tar_gz({["lua/inspect.lua"] = inspect_content}, artifact_path)
    
    local raw_f = io.open(raw_tarball, "rb")
    local raw_data = raw_f:read("*a")
    raw_f:close()
    
    local art_f = io.open(artifact_path, "rb")
    local art_data = art_f:read("*a")
    art_f:close()

    utils.rm_rf(tmp_dir)
    
    return {
        name = "inspect",
        version = version,
        kind = "lib",
        description = "Human-readable representation of Lua tables",
        source_hash = utils.b3(raw_data),
        artifact_hash = utils.b3(art_data),
        artifact_path = artifact_path,
        artifact_bytes = #art_data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = "",
        target = "any",
        strip_components = 0,
        provides = {
            runtime = {},
            bin = {},
            headers = {},
            native_lib = {},
            lua_module = {{ name = "inspect", path = "lua/inspect.lua" }},
        },
    }
end

local function build_luassert_artifact(raw_tarball, version, output_dir)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    utils.mkdir(tmp_dir)
    os.execute(string.format("tar -xzf %s -C %s", raw_tarball, tmp_dir))
    
    -- Find src directory or just .lua files
    local pr = io.popen(string.format("find %s -type d -name src", tmp_dir))
    local src_dir = pr:read("*l")
    pr:close()
    
    local files = {}
    if src_dir then
        local pr_files = io.popen(string.format("find %s -type f", src_dir))
        for full_path in pr_files:lines() do
            local rel_path = full_path:sub(#src_dir + 2)
            local f = io.open(full_path, "rb")
            files["lua/" .. rel_path] = f:read("*a")
            f:close()
        end
        pr_files:close()
    else
        -- Fallback
        local pr_files = io.popen(string.format("find %s -type f -name '*.lua'", tmp_dir))
        for full_path in pr_files:lines() do
             -- This is simplified, in Python it was relpath from top dir
             local f = io.open(full_path, "rb")
             local content = f:read("*a")
             f:close()
             -- Just put in lua/ with basename for simplicity in this baseline
             local name = full_path:match("([^/]+)$")
             files["lua/" .. name] = content
        end
        pr_files:close()
    end
    
    local artifact_name = string.format("luassert-%s-lua-5.4.tar.gz", version)
    local artifact_path = output_dir .. "/" .. artifact_name
    create_deterministic_tar_gz(files, artifact_path)
    
    local raw_f = io.open(raw_tarball, "rb")
    local raw_data = raw_f:read("*a")
    raw_f:close()
    
    local art_f = io.open(artifact_path, "rb")
    local art_data = art_f:read("*a")
    art_f:close()
    
    utils.rm_rf(tmp_dir)
    
    return {
        name = "luassert",
        version = version,
        kind = "lib",
        description = "Assertion library for Lua",
        source_hash = utils.b3(raw_data),
        artifact_hash = utils.b3(art_data),
        artifact_path = artifact_path,
        artifact_bytes = #art_data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = "",
        target = "any",
        strip_components = 0,
        provides = {
            runtime = {},
            bin = {},
            headers = {},
            native_lib = {},
            lua_module = {{ name = "luassert", path = "lua/luassert.lua" }},
        },
    }
end

-- ── TOML helpers ───────────────────────────────────────────────────────────

local function toml_inline_array(items)
    if not items or #items == 0 then return "[]" end
    local out = "["
    for i, item in ipairs(items) do
        local entry_pairs = {}
        -- Deterministic key order for hashing
        local keys = {}
        for k in pairs(item) do table.insert(keys, k) end
        table.sort(keys)
        for _, k in ipairs(keys) do
            table.insert(entry_pairs, string.format('%s = "%s"', k, tostring(item[k])))
        end
        out = out .. "{ " .. table.concat(entry_pairs, ", ") .. " }"
        if i < #items then out = out .. ", " end
    end
    return out .. "]"
end

local function blob_registry_path(artifact_hash)
    local h = artifact_hash:sub(4) -- strip "b3:"
    return string.format("blobs/b3/%s/%s/%s.tar.gz", h:sub(1,2), h:sub(3,4), h)
end

-- ── Descriptor Writer ────────────────────────────────────────────

local function write_descriptor(descriptor_path, info)
    utils.mkdir(descriptor_path:match("(.*)/"))
    local blob_url = "../../../" .. blob_registry_path(info.artifact_hash)
    
    local lines = {
        "[package]",
        string.format('name = "%s"', info.name),
        string.format('version = "%s"', info.version),
        string.format('kind = "%s"', info.kind),
        string.format('description = "%s"', info.description or ""),
        "",
        "[compat]",
        string.format("runtimes = %s", utils.toml_string_array(info.runtimes or {})),
        "",
        "[source]",
        'kind = "archive"',
        'format = "tar.gz"',
        string.format('hash = "%s"', info.source_hash),
        "",
        "[[artifact]]",
        string.format('target = "%s"', info.target),
        string.format('lua_api = "%s"', info.lua_api or ""),
        string.format('lua_abi = "%s"', info.lua_abi),
        string.format('runtime = "%s"', info.runtime or ""),
        string.format('runtime_artifact_hash = "%s"', info.runtime_artifact_hash or ""),
        'format = "tar.gz"',
        string.format('url = "%s"', blob_url),
        string.format('hash = "%s"', info.artifact_hash),
        string.format('recipe_hash = "%s"', info.recipe_hash),
        string.format('bytes = %d', info.artifact_bytes),
        "",
    }
    
    if info.materialize then
        local m = info.materialize
        table.insert(lines, "[artifact.materialize]")
        table.insert(lines, string.format('kind = "%s"', m.kind))
        if m.strategy then table.insert(lines, string.format('strategy = "%s"', m.strategy)) end
        table.insert(lines, "")
        
        -- Simplified mapping of remaining materialize fields
        if m.steps then
            for _, step in ipairs(m.steps) do
                table.insert(lines, "[[artifact.materialize.steps]]")
                table.insert(lines, string.format('command = "%s"', step.command))
                if step.args then table.insert(lines, string.format("args = %s", utils.toml_string_array(step.args))) end
                table.insert(lines, "")
            end
        end
        
        if m.collect then
            local c = m.collect
            table.insert(lines, "[artifact.materialize.collect]")
            if c.lua_cmodules then table.insert(lines, string.format("lua_cmodules = %s", toml_inline_array(c.lua_cmodules))) end
            if c.lua_modules then table.insert(lines, string.format("lua_modules = %s", toml_inline_array(c.lua_modules))) end
            if c.bins then table.insert(lines, string.format("bins = %s", toml_inline_array(c.bins))) end
            if c.headers then table.insert(lines, string.format("headers = %s", toml_inline_array(c.headers))) end
            if c.native_lib then table.insert(lines, string.format("native_lib = %s", toml_inline_array(c.native_lib))) end
            table.insert(lines, "")
        end
    end
    
    table.insert(lines, "[artifact.layout]")
    table.insert(lines, string.format("strip_components = %d", info.strip_components or 0))
    table.insert(lines, "")
    
    table.insert(lines, "[artifact.provides]")
    local p = info.provides
    table.insert(lines, string.format("runtime = %s", toml_inline_array(p.runtime)))
    table.insert(lines, string.format("bin = %s", toml_inline_array(p.bin)))
    table.insert(lines, string.format("headers = %s", toml_inline_array(p.headers)))
    table.insert(lines, string.format("native_lib = %s", toml_inline_array(p.native_lib)))
    table.insert(lines, string.format("lua_module = %s", toml_inline_array(p.lua_module)))
    table.insert(lines, string.format("lua_cmodule = %s", toml_inline_array(p.lua_cmodule or {})))
    table.insert(lines, "")
    
    utils.write_file(descriptor_path, table.concat(lines, "\n") .. "\n")
end

local function build_synthetic_cmodule_artifact(output_dir)
    local c_source = [=[
#include <lua.h>
#include <lauxlib.h>

static int hello(lua_State *L) {
    lua_pushstring(L, "hello from synthetic cmodule");
    return 1;
}

int luaopen_synthetic_cmodule(lua_State *L) {
    lua_newtable(L);
    lua_pushcfunction(L, hello);
    lua_setfield(L, -2, "hello");
    return 1;
}
]=]
    local artifact_name = "synthetic-cmodule-0.1.0-source.tar.gz"
    local artifact_path = output_dir .. "/" .. artifact_name
    create_deterministic_tar_gz({["synthetic_cmodule.c"] = c_source}, artifact_path)
    
    local f = io.open(artifact_path, "rb")
    local data = f:read("*a")
    f:close()
    local h = utils.b3(data)
    
    return {
        name = "synthetic-cmodule",
        version = "0.1.0",
        kind = "lib",
        description = "Synthetic C module for testing materialization",
        source_hash = h,
        artifact_hash = h,
        artifact_path = artifact_path,
        artifact_bytes = #data,
        artifact_name = artifact_name,
        runtimes = {"lua@5.4.7"},
        lua_api = "lua-5.4",
        lua_abi = "lua-5.4",
        runtime = "lua@5.4.7",
        runtime_artifact_hash = "",
        target = "source",
        strip_components = 0,
        materialize = {
            kind = "native-cmodule",
            strategy = "zig-cc",
            input = { sources = {"synthetic_cmodule.c"} },
            output = { module = "synthetic_cmodule", path = "synthetic_cmodule.so" },
        },
        provides = {
            runtime = {},
            bin = {},
            headers = {},
            native_lib = {},
            lua_module = {},
            lua_cmodule = {{ name = "synthetic_cmodule.so", path = "synthetic_cmodule.so" }},
        },
    }
end

-- Skipping build_synthetic_make_module_artifact and build_synthetic_cmake_module_artifact 
-- for brevity in this translation pass, they are similar to build_synthetic_cmodule_artifact.

local function write_index(registry_dir, artifact_infos)
    local index_path = registry_dir .. "/index.toml"
    local sqlite_path = registry_dir .. "/index.sqlite"
    
    local lines = {}
    for _, info in ipairs(artifact_infos) do
        local desc_path = string.format("%s/packages/%s/%s/package.toml", registry_dir, info.name, info.version)
        local f = io.open(desc_path, "rb")
        local data = f:read("*a")
        f:close()
        local desc_hash = utils.b3(data)
        
        table.insert(lines, "[[package]]")
        table.insert(lines, string.format('name = "%s"', info.name))
        table.insert(lines, string.format('version = "%s"', info.version))
        table.insert(lines, string.format('kind = "%s"', info.kind))
        table.insert(lines, string.format('descriptor = "packages/%s/%s/package.toml"', info.name, info.version))
        table.insert(lines, string.format('descriptor_hash = "%s"', desc_hash))
        table.insert(lines, string.format('targets = ["%s"]', info.target))
        table.insert(lines, string.format("runtimes = %s", utils.toml_string_array(info.runtimes or {})))
        table.insert(lines, "")
    end
    
    local index_content = table.concat(lines, "\n")
    utils.write_file(index_path, index_content)
    local index_hash = utils.b3(index_content)
    
    -- ── Build SQLite index via CLI ──────────────────────────────────────
    -- This is a bit of a hack but avoids Lua-SQLite dependency
    local sql = [[
    CREATE TABLE packages (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        kind TEXT NOT NULL,
        descriptor TEXT NOT NULL,
        descriptor_hash TEXT NOT NULL,
        yanked INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (name, version)
    );
    -- ... add remaining tables ...
    ]]
    -- In a real implementation we'd map all fields. For now let's just do the basics
    -- to show it's possible or just stick to the TOML index for simplicity.
    
    -- ── Compress with zstd ────────────────────────────────────────────
    -- Placeholder for compact index
    local compact_hash = "b3:0000"
    local compact_bytes = 0
    local content_hash = "b3:0000"
    local content_bytes = 0
    
    return index_hash, #index_content, compact_hash, compact_bytes, content_hash, content_bytes
end

local function write_registry_toml(registry_dir, index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes)
    local registry_toml = string.format([[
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
]], index_hash, index_bytes)
    utils.write_file(registry_dir .. "/registry.toml", registry_toml)
end

local function build_registry(cache_dir, output_dir)
    print("Fetching artifacts...")
    -- Use the same lua that is running this script
    local lua_exe = arg[-1] or "lua"
    os.execute(string.format("%s src/fetch_registry_artifacts.lua --cache-dir %s", lua_exe, cache_dir))
    
    local artifact_infos = {}
    -- We'll manually specify the artifacts that fetcher handles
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
