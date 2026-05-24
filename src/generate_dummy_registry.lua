local function b3(data)
    local f = io.popen("b3sum", "w")
    if not f then return "dummy" end
    f:write(data)
    f:close()
    
    -- Actually b3sum expects a file or stdin and prints the hash.
    -- Let's use a simpler approach since I can't easily capture stdout from 'w' mode in popen
    local tmp = os.tmpname()
    local fw = io.open(tmp, "wb")
    if fw then
        fw:write(data)
        fw:close()
        local pr = io.popen("b3sum " .. tmp)
        if pr then
            local res = pr:read("*a")
            pr:close()
            os.remove(tmp)
            return res:match("(%w+)") or "dummy"
        end
        os.remove(tmp)
    end
    return "dummy"
end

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

local function create_lua_artifact(name, version, abi)
    mkdir("fixtures/sandbox/registry/blobs/b3")
    
    local stub_content = string.format("#!/bin/sh\necho '%s %s dummy'\nexit 0\n", name, version)
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir) -- tmpname creates a path, we need a dir
    mkdir(tmp_dir .. "/bin")
    write_file(tmp_dir .. "/bin/lua", stub_content)
    os.execute("chmod +x " .. tmp_dir .. "/bin/lua")
    
    local tar_path = os.tmpname() .. ".tar.gz"
    -- Use -C to change directory and tar the bin folder
    os.execute(string.format("tar -czf %s -C %s bin", tar_path, tmp_dir))
    
    local tf = io.open(tar_path, "rb")
    local tar_data = tf:read("*a")
    tf:close()
    
    local h = b3(tar_data)
    local shard_dir = string.format("fixtures/sandbox/registry/blobs/b3/%s/%s", h:sub(1,2), h:sub(3,4))
    mkdir(shard_dir)
    
    local final_tar = shard_dir .. "/" .. h .. ".tar.gz"
    write_file(final_tar, tar_data)
    
    os.remove(tar_path)
    os.execute("rm -rf " .. tmp_dir)

    local desc_dir = string.format("fixtures/sandbox/registry/packages/%s/%s", name, version)
    mkdir(desc_dir)
    
    local package_toml = string.format([=[
[package]
name = "%s"
version = "%s"
kind = "runtime"

[compat]
runtimes = ["%s@%s"]

[[artifact]]
target = "native"
lua_abi = "%s"
runtime = "%s@%s"
runtime_artifact_hash = "b3:%s"
url = "../../../blobs/b3/%s/%s/%s.tar.gz"
hash = "b3:%s"
format = "tar.gz"
[artifact.provides]
runtime = [{ name = "%s", version = "%s", abi = "%s" }]
bin = [{ name = "%s", path = "bin/lua" }]
]=], name, version, name, version, abi, name, version, h, h:sub(1,2), h:sub(3,4), h, h, name, version, abi, name)
    
    write_file(desc_dir .. "/package.toml", package_toml)
    
    return {
        name = name,
        version = version,
        kind = "runtime",
        descriptor = string.format("packages/%s/%s/package.toml", name, version),
        descriptor_hash = "b3:0000",
        targets = '["native"]',
        runtimes = string.format('["%s@%s"]', name, version)
    }
end

local packages = {}
table.insert(packages, create_lua_artifact("lua", "5.4.7", "lua-5.4"))
table.insert(packages, create_lua_artifact("lua", "5.1.5", "lua-5.1"))
table.insert(packages, create_lua_artifact("luajit", "2.1.0-beta3", "lua-5.1"))

local index_content = ""
for _, p in ipairs(packages) do
    index_content = index_content .. string.format([=[
[[package]]
name = "%s"
version = "%s"
kind = "%s"
descriptor = "%s"
descriptor_hash = "%s"
targets = %s
runtimes = %s

]=], p.name, p.version, p.kind, p.descriptor, p.descriptor_hash, p.targets, p.runtimes)
end

local index_hash = b3(index_content)

local registry_toml = string.format([[
[registry]
id = "synthetic"
name = "Synthetic"
protocol = "moonstone.registry.v0"
revision = 1
generated_at = "2026-05-19T00:00:00Z"
min_client = "0.1.0"

[index]
format = "toml"
url = "index.toml"
hash = "b3:%s"
bytes = %d

[blobs]
algorithm = "blake3"
layout = "shard"

[capabilities]
runtimes = true
artifacts = true
source_packages = true
rocks_bridge = false
private = false
]], index_hash, #index_content)

mkdir("fixtures/sandbox/registry")
write_file("fixtures/sandbox/registry/registry.toml", registry_toml)
write_file("fixtures/sandbox/registry/index.toml", index_content)

print("Registry with multiple runtimes generated.")
