--- What there is to use: the apps installed packages add (the launcher) and the
-- packages a source offers (Get apps), so nobody has to know a name beforehand.
--
-- Packages describe themselves in their manifest: `category` groups them, `apps` lists
-- what can be opened ({ command, title, description, keep_open? }; keep_open leaves the
-- output on screen until a key, for commands that only print).
-- @module app_catalog

local app_catalog = {}

--- Kinds never offered on their own: they come along as dependencies (core and net
-- are on every computer anyway).
app_catalog.HIDDEN_KINDS = { base = true, protocol = true, library = true }

--- Categories in the order they are shown; others follow alphabetically.
app_catalog.CATEGORY_ORDER = { "System", "Admin", "Storage", "Communication", "Security",
  "Turtles", "Fun" }

--- Always there, whatever is installed.
app_catalog.BUILT_IN = {
  { title = "Terminal", description = "A shell for typing commands", category = "System" },
}

local function category_rank(category)
  for index, name in ipairs(app_catalog.CATEGORY_ORDER) do
    if name == category then
      return index
    end
  end
  return #app_catalog.CATEGORY_ORDER + 1
end

local function by_category_then(field)
  return function(a, b)
    local rank_a, rank_b = category_rank(a.category), category_rank(b.category)
    if rank_a ~= rank_b then
      return rank_a < rank_b
    end
    if a.category ~= b.category then
      return tostring(a.category) < tostring(b.category)
    end
    return tostring(a[field]) < tostring(b[field])
  end
end

local function is_app(app)
  return type(app) == "table" and type(app.title) == "string"
    and (app.command == nil or type(app.command) == "string")
end

--- The apps of the installed packages, plus the built-in ones.
-- @tparam table installed pkg.installed() ([name] = { category?, apps? }).
-- @treturn {table...} { title, command?, description?, category, package?, keep_open? }
--   sorted by category, then title.
function app_catalog.installed_apps(installed)
  local apps = {}
  for _, app in ipairs(app_catalog.BUILT_IN) do
    apps[#apps + 1] = { title = app.title, description = app.description,
      category = app.category }
  end
  for name, entry in pairs(installed) do
    for _, app in ipairs(type(entry.apps) == "table" and entry.apps or {}) do
      if is_app(app) then
        apps[#apps + 1] = {
          title = app.title,
          command = app.command,
          description = app.description,
          keep_open = app.keep_open == true,
          icon = type(app.icon) == "string" and app.icon or nil,
          short_title = type(app.short_title) == "string" and app.short_title or nil,
          category = entry.category or "Other",
          package = name,
        }
      end
    end
  end
  table.sort(apps, by_category_then("title"))
  return apps
end

--- Is a package worth offering on its own?
-- @tparam table entry An index entry.
-- @treturn boolean
function app_catalog.is_offered(entry)
  return entry.optional == true and not entry.exclusive
    and not app_catalog.HIDDEN_KINDS[entry.kind or ""]
end

--- The packages a source offers, grouped: a header row per category, then its packages.
-- @tparam table packages index.packages
-- @tparam table installed pkg.installed()
-- @tparam function compare pkg.compare_versions
-- @treturn {table...} rows: { is_header = true, title } or { name, description, category,
--   version, installed_version?, status = "installed" | "update" | "new", apps }
function app_catalog.offered(packages, installed, compare)
  local rows = {}
  for name, entry in pairs(packages) do
    local mine = installed[name]
    if app_catalog.is_offered(entry) or (mine and entry.optional) then
      local status = "new"
      if mine then
        status = compare(entry.version, mine.version) > 0 and "update" or "installed"
      end
      rows[#rows + 1] = {
        name = name,
        description = entry.description,
        category = entry.category or "Other",
        version = entry.version,
        installed_version = mine and mine.version or nil,
        status = status,
        apps = type(entry.apps) == "table" and entry.apps or {},
      }
    end
  end
  table.sort(rows, by_category_then("name"))
  local grouped = {}
  local current = nil
  for _, row in ipairs(rows) do
    if row.category ~= current then
      current = row.category
      grouped[#grouped + 1] = { is_header = true, title = current }
    end
    grouped[#grouped + 1] = row
  end
  return grouped
end

--- Split a command line into words ("remote list" -> { "remote", "list" }).
-- @tparam string command
-- @treturn {string...}
function app_catalog.words(command)
  local words = {}
  for word in tostring(command):gmatch("%S+") do
    words[#words + 1] = word
  end
  return words
end

return app_catalog
