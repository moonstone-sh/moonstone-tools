local utils = {}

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
    os.execute("mkdir -p " .. path)
end

function utils.write_file(path, content)
    local f = io.open(path, "wb")
    if f then
        f:write(content)
        f:close()
    end
end

function utils.exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

function utils.is_dir(path)
    -- Returns 0 on success (true in Lua 5.1+, but test for truthiness)
    local ok = os.execute("test -d " .. path)
    return ok == true or ok == 0
end

function utils.rm_rf(path)
    os.execute("rm -rf " .. path)
end

function utils.cp_r(src, dst)
    os.execute(string.format("cp -r %s %s", src, dst))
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
