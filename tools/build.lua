-- Build release assets inside CraftOS-PC (run by tools/build.sh):
--
--   build <version> <out dir> <repo dir>
--
-- Writes <out>/<name>.pkg for every package and <out>/index.lua:
--   { version, packages = { [name] = { version, description, depends, size, sum } } }
-- and <out>/install.lua. Every package gets the release's version for now.

local args = { ... }
local version, out_dir, repo_dir = args[1], args[2], args[3]
if not (version and out_dir and repo_dir) then
  error("usage: build <version> <out dir> <repo dir>", 0)
end

-- The pkg module straight from the repository (the same file computers run).
local pkg_path = fs.combine(repo_dir, "packages/base/files/blockos/lib/pkg.lua")
local pkg = assert(loadfile(pkg_path, "t", _ENV))()

local function write(path, data)
  local handle = assert(fs.open(path, "wb"))
  handle.write(data)
  handle.close()
end

local index = { version = version, packages = {} }
local packages_dir = fs.combine(repo_dir, "packages")
local names = fs.list(packages_dir)
table.sort(names)
for _, name in ipairs(names) do
  local bundle, err = pkg.read_dir(fs.combine(packages_dir, name))
  if not bundle then
    error(name .. ": " .. tostring(err), 0)
  end
  if bundle.manifest.name ~= name then
    error(name .. ": the manifest calls it " .. tostring(bundle.manifest.name), 0)
  end
  bundle.manifest.version = version
  local raw = pkg.encode(bundle)
  write(fs.combine(out_dir, name .. ".pkg"), raw)
  index.packages[name] = {
    version = version,
    description = bundle.manifest.description,
    depends = bundle.manifest.depends,
    size = #raw,
    sum = pkg.sum(raw),
  }
  print(string.format("%-24s %7d bytes", name, #raw))
end
write(fs.combine(out_dir, "index.lua"), textutils.serialise(index))

-- The install script, as it is: `wget run .../install.lua` downloads it.
local installer = fs.open(fs.combine(repo_dir, "install/install.lua"), "rb")
write(fs.combine(out_dir, "install.lua"), installer.readAll())
installer.close()
print("index.lua written for " .. version)
