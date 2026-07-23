package.path = package.path .. ";src/?.lua"
local utils = require("lib.utils")

local function setup_sandbox(clean)
    local sandbox = "fixtures/sandbox"
    local reference = "fixtures/sandbox-reference"

    if clean and (utils.exists(sandbox) or utils.is_dir(sandbox)) then
        print("--- Cleaning existing sandbox at " .. sandbox)
        utils.rm_rf(sandbox)
    end

    if not (utils.exists(reference) or utils.is_dir(reference)) then
        print("ERROR: Reference directory not found at " .. reference)
        os.exit(1)
    end

    print("--- Synchronizing sandbox from " .. reference)

    if utils.exists(sandbox) or utils.is_dir(sandbox) then
        local projects = { "my-lib", "my-app" }
        for _, project in ipairs(projects) do
            local src = reference .. "/" .. project
            local dst = sandbox .. "/" .. project
            if utils.exists(src) or utils.is_dir(src) then
                if utils.exists(dst) or utils.is_dir(dst) then
                    utils.rm_rf(dst)
                end
                utils.cp_r(src, dst)
                print("  Updated project: " .. project)
            end
        end

        os.execute(string.format("cp %s/*.sh %s/ 2>/dev/null", reference, sandbox))
        print("  Updated scripts (*.sh)")
    else
        utils.cp_r(reference, sandbox)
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
