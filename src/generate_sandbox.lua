local function exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function is_dir(path)
    -- Simple check for directory using 'ls'
    return os.execute("test -d " .. path) == true
end

local function setup_sandbox(clean)
    local sandbox = "fixtures/sandbox"
    local reference = "fixtures/sandbox-reference"

    if clean and (exists(sandbox) or is_dir(sandbox)) then
        print("--- Cleaning existing sandbox at " .. sandbox)
        os.execute("rm -rf " .. sandbox)
    end

    if not (exists(reference) or is_dir(reference)) then
        print("ERROR: Reference directory not found at " .. reference)
        os.exit(1)
    end

    print("--- Synchronizing sandbox from " .. reference)

    if exists(sandbox) or is_dir(sandbox) then
        local projects = { "my-lib", "my-app" }
        for _, project in ipairs(projects) do
            local src = reference .. "/" .. project
            local dst = sandbox .. "/" .. project
            if exists(src) or is_dir(src) then
                if exists(dst) or is_dir(dst) then
                    os.execute("rm -rf " .. dst)
                end
                os.execute(string.format("cp -r %s %s", src, dst))
                print("  Updated project: " .. project)
            end
        end

        -- Also copy top level scripts
        -- We'll use a shell command to list and copy since Lua standard lib is basic
        os.execute(string.format("cp %s/*.sh %s/ 2>/dev/null", reference, sandbox))
        print("  Updated scripts (*.sh)")
    else
        os.execute(string.format("cp -r %s %s", reference, sandbox))
        print("  Initialized sandbox from reference")
    end

    print("\n✅ Sandbox ready.")
end

local clean = false
for i = 1, #arg do
    if arg[i] == "--clean" then
        clean = true
    end
end

setup_sandbox(clean)
