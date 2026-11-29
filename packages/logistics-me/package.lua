-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "logistics-me",
  version = "0.0.0-dev",
  kind = "library",
  description = "An AE2 ME system as logistics storage and crafting unit (AP ME Bridge)",
  depends = { ["logistics-node"] = ">=0.1.0-0" },
  optional = true,
  category = "Storage",
}
