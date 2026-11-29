-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "gps-host",
  version = "0.0.0-dev",
  kind = "application",
  description = "Makes this computer a GPS host (four give every computer its position)",
  optional = true,
  category = "System",
  apps = {
    { command = "gps-host", title = "GPS host",
      description = "Whether this computer hosts GPS, and where", keep_open = true },
  },
}
