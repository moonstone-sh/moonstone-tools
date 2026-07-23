local ballad = require("ballad")

local function env(name, default)
  local value = os.getenv(name)
  if value == nil or value == "" then return default end
  return value
end

return ballad.partiture(function(p)
  local moonstone = p:use(ballad.plugins.moonstone)
  local name = env("RUNTIME_NAME", "lua")
  local version = env("RUNTIME_VERSION")
  local out = env("RUNTIME_REGISTRY_OUT", env("RUNTIME_ARTIFACTS_DIR", "scripts/runtime/artifacts"))

  local runtime_artifact = moonstone.registry.runtime({
    name = name,
    package_name = env("RUNTIME_PACKAGE_NAME", "moonstone/" .. name),
    version = version,
    artifacts_dir = env("RUNTIME_ARTIFACTS_DIR", "scripts/runtime/artifacts"),
    out = out,
    lua_abi = env("RUNTIME_LUA_ABI"),
    lua_api = env("RUNTIME_LUA_API"),
    source_archive = env("RUNTIME_SOURCE_ARCHIVE"),
    source_kind = env("RUNTIME_SOURCE_KIND"),
    source_format = env("RUNTIME_SOURCE_FORMAT"),
    publish = env("RUNTIME_PUBLISH", "0") == "1",
    registry_url = env("MOONSTONE_PUBLISH_URL"),
  })

  p.sink.artifact(runtime_artifact, {
    out = out .. "/moonstone-" .. name .. "-" .. version .. "-package.toml",
  })
end)
