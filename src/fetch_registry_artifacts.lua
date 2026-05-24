local function mkdir(path)
    os.execute("mkdir -p " .. path)
end

local function exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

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
local function download(name, version, cache_dir, force)
    local info = ARTIFACTS[name].versions[version]
    local url = info.url
    local cache_path = cache_dir .. "/" .. name .. "-" .. version .. ".tar.gz"

    if exists(cache_path) and not force then
        return cache_path
    end

    mkdir(cache_dir)
    print(string.format("[fetch] %s@%s from %s", name, version, url))

    -- Use curl with retries to match the Python requests logic
    local cmd = string.format("curl -fsSL --retry 3 --retry-delay 1 -o %s %s", cache_path, url)
    local success = os.execute(cmd)

    if not success then
        error(string.format("Failed to download %s@%s", name, version))
    end

    print(string.format("[fetch] cached: %s", cache_path))
    return cache_path
end

local function download_all(cache_dir, force)
    local paths = {}
    -- Sort keys for deterministic order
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
