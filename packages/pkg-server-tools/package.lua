-- The version is set at build time: the release this package last changed in (tools/build.lua).
-- Like the other tools packages it does not pull in its server: installing the tools never
-- turns a computer into a package server (pkg install pkg-server does).
return {
  name = "pkg-server-tools",
  version = "0.0.0-dev",
  kind = "tools",
  description = "The pkgserver command and manager, used on the package server (pkg-server)",
  depends = { net = ">=0.1.0-0" },
  optional = true,
  category = "Admin",
  apps = {
    { command = "pkgserver", title = "Package server", short_title = "Packages",
      description = "Packages, disks and who may install what" },
  },
}
