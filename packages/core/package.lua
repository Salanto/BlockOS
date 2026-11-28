-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "core",
  version = "0.0.0-dev",
  kind = "base",
  description = "BlockOS kernel, session, package manager and installers",
  depends = {},
  -- Only needed to build install media (the installers read them straight from
  -- the package), so they are not installed into /blockos.
  media_only = { "blockos/installer/", "blockos/loader.lua" },
  category = "System",
  apps = {
    { command = "blockos status", title = "This computer", short_title = "Computer",
      keep_open = true,
      description = "Version, disk use, services and notices" },
  },
}
