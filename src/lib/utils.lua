local utils = {}

-- Try to load luafilesystem; fall back to shell commands
local lfs_ok, lfs = pcall(require, "lfs")
if not lfs_ok then lfs = nil end

function utils.b3(data)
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

function utils.mkdir(path)
    if lfs then
        -- lfs.mkdir only creates one level; emulate mkdir -p
        local parts = {}
        for part in path:gmatch("[^/]+") do
            table.insert(parts, part)
        end
        local current = ""
        if path:sub(1, 1) == "/" then current = "/" end
        for _, part in ipairs(parts) do
            current = current .. part .. "/"
            local mode, err = lfs.attributes(current, "mode")
            if not mode then
                local ok, mkdir_err = lfs.mkdir(current:sub(1, -2))
                if not ok and mkdir_err ~= "File exists" then
                    -- fallback to shell
                    os.execute("mkdir -p " .. path)
                    return
                end
            elseif mode ~= "directory" then
                os.execute("mkdir -p " .. path)
                return
            end
        end
    else
        os.execute("mkdir -p " .. path)
    end
end

function utils.write_file(path, content)
    local f = io.open(path, "wb")
    if f then
        f:write(content)
        f:close()
    end
end

function utils.read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

function utils.exists(path)
    if lfs then
        return lfs.attributes(path, "mode") ~= nil
    end
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

function utils.is_dir(path)
    if lfs then
        return lfs.attributes(path, "mode") == "directory"
    end
    local ok = os.execute("test -d " .. path)
    return ok == true or ok == 0
end

function utils.rm_rf(path)
    if lfs then
        local mode = lfs.attributes(path, "mode")
        if mode == "directory" then
            for entry in lfs.dir(path) do
                if entry ~= "." and entry ~= ".." then
                    local child = path .. "/" .. entry
                    utils.rm_rf(child)
                end
            end
            lfs.rmdir(path)
        elseif mode ~= nil then
            os.remove(path)
        end
    else
        os.execute("rm -rf " .. path)
    end
end

function utils.cp_r(src, dst)
    if lfs then
        local mode = lfs.attributes(src, "mode")
        if mode == "directory" then
            utils.mkdir(dst)
            for entry in lfs.dir(src) do
                if entry ~= "." and entry ~= ".." then
                    utils.cp_r(src .. "/" .. entry, dst .. "/" .. entry)
                end
            end
        elseif mode ~= nil then
            local data = utils.read_file(src)
            if data then utils.write_file(dst, data) end
        end
    else
        os.execute(string.format("cp -r %s %s", src, dst))
    end
end

function utils.toml_string_array(items)
    local out = "["
    for i, item in ipairs(items) do
        out = out .. '"' .. item .. '"'
        if i < #items then out = out .. ", " end
    end
    return out .. "]"
end

return utils
