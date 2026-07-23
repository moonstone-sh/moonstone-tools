package.path = package.path .. ";src/?.lua"
local utils = require("lib.utils")

-- Try to load luasocket.http; fall back to curl
local http_ok, http = pcall(require, "socket.http")
if not http_ok then http = nil end

-- ── Artifact Catalog ─────────────────────────────────────────────────────────
local ARTIFACTS = {
    lua = {
        kind = "runtime",
        description = "Lua programming language runtime",
        versions = {
            ["5.4.7"] = {
                url = "https://www.lua.org/ftp/lua-5.4.7.tar.gz",
            },
            ["5.4.6"] = {
                url = "https://www.lua.org/ftp/lua-5.4.6.tar.gz",
            },
        },
    },
    inspect = {
        kind = "lib",
        description = "Human-readable representation of Lua tables",
        versions = {
            ["3.1.3"] = {
                url = "https://github.com/kikito/inspect.lua/archive/refs/tags/v3.1.3.tar.gz",
            },
            ["3.1.2"] = {
                url = "https://github.com/kikito/inspect.lua/archive/refs/tags/v3.1.2.tar.gz",
            },
        },
    },
    luassert = {
        kind = "lib",
        description = "Assertion library for Lua",
        versions = {
            ["1.9.0"] = {
                url = "https://github.com/Olivine-Labs/luassert/archive/refs/tags/v1.9.0.tar.gz",
            },
            ["1.8.0"] = {
                url = "https://github.com/Olivine-Labs/luassert/archive/refs/tags/v1.8.0.tar.gz",
            },
        },
    },
}

-- ── Download ─────────────────────────────────────────────────────────────────
local function download_with_curl(url, dest)
    local cmd = string.format("curl -fsSL --retry 3 --retry-delay 1 -o %s %s", dest, url)
    local success = os.execute(cmd)
    return success == true or success == 0
end

local function download_with_socket(url, dest)
    if not http then return false end
    local body, status = http.request(url)
    if not body or status ~= 200 then return false end
    utils.write_file(dest, body)
    return true
end

local function download(name, version, cache_dir, force)
    local info = ARTIFACTS[name].versions[version]
    local url = info.url
    local cache_path = cache_dir .. "/" .. name .. "-" .. version .. ".tar.gz"

    if utils.exists(cache_path) and not force then
        return cache_path
    end

    utils.mkdir(cache_dir)
    print(string.format("[fetch] %s@%s from %s", name, version, url))

    local success = download_with_socket(url, cache_path)
    if not success then
        success = download_with_curl(url, cache_path)
    end

    if not success then
        error(string.format("Failed to download %s@%s", name, version))
    end

    print(string.format("[fetch] cached: %s", cache_path))
    return cache_path
end

local function download_all(cache_dir, force)
    local paths = {}
    local names = {}
    for name in pairs(ARTIFACTS) do table.insert(names, name) end
    table.sort(names)

    for _, name in ipairs(names) do
        local info = ARTIFACTS[name]
        local versions = {}
        for v in pairs(info.versions) do table.insert(versions, v) end
        table.sort(versions)
        
        for _, version in ipairs(versions) do
            table.insert(paths, download(name, version, cache_dir, force))
        end
    end
    return paths
end

-- ── Main ──────────────────────────────────────────────────────────────────────
local function main()
    local cache_dir = nil
    local force = false

    for i = 1, #arg do
        if arg[i] == "--cache-dir" or arg[i] == "-c" then
            cache_dir = arg[i+1]
        elseif arg[i] == "--force" or arg[i] == "-f" then
            force = true
        end
    end

    if not cache_dir then
        print("Usage: lua src/fetch_registry_artifacts.lua --cache-dir <dir> [--force]")
        os.exit(1)
    end

    local ok, err = pcall(function()
        download_all(cache_dir, force)
        print("All artifacts fetched.")
    end)

    if not ok then
        io.stderr:write(string.format("Error: %s\n", err))
        os.exit(1)
    end
end

main()
