-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "machine-icons-foregoing",
  version = "0.0.0-dev",
  kind = "library",
  description = "Machine pictures for Industrial Foregoing",
  depends = { ["machine-icons"] = ">=0.1.0-0" },
  optional = true,
  category = "Storage",
}
