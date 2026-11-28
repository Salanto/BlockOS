-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "desktop",
  version = "0.0.0-dev",
  kind = "tools",
  description = "The desktop: a top bar with clock and notices, apps launcher, app switching",
  depends = { core = ">=0.1.0-0" },
  optional = true,
  category = "System",
  apps = {
    { command = "apps", title = "Apps", description = "Open apps and get new ones" },
  },
}
