-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "logistics-agent",
  version = "0.0.0-dev",
  kind = "application",
  description = "Workbench: this crafty turtle crafts grid recipes for its logistics node",
  depends = { ["logistics-protocol"] = ">=0.1.0-0" },
  optional = true,
  category = "Turtles",
  apps = {
    { command = "bench list", title = "Workbench", keep_open = true,
      description = "The grid recipes this turtle crafts (teach one: bench teach)" },
  },
}
