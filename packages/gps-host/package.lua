-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "gps-host",
  version = "0.0.0-dev",
  kind = "application",
  description = "Makes this computer a GPS host (four give every computer its position)",
  optional = true,
  category = "System",
  -- Shown by pkg install: the one step left.
  setup = {
    "Give this computer its own coordinates (look at the computer, F3: Targeted Block):",
    "  gps-host set <x> <y> <z>",
    "Then 'gps-host' shows whether it hosts; 'gps locate' elsewhere tests the cluster.",
  },
  apps = {
    { command = "gps-host", title = "GPS host",
      description = "Whether this computer hosts GPS, and where", keep_open = true },
  },
}
