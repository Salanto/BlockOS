-- Package dependencies: every module a package imports comes from the package itself, the
-- base (core, net) or a package it depends on (directly or further down). Otherwise it
-- works on a computer that happens to have the other package and breaks on the next one.
-- Optional modules are loaded with pcall(import, "name") and checked by the code itself;
-- this spec only looks at plain import("name") calls.
return function(t)
  local BASE = { "core", "net" }

  local function lua_files(dir, list)
    for _, name in ipairs(fs.list(dir)) do
      local path = fs.combine(dir, name)
      if fs.isDir(path) then
        lua_files(path, list)
      elseif name:sub(-4) == ".lua" then
        list[#list + 1] = path
      end
    end
    return list
  end

  -- Each package: its manifest, its .lua files and the modules it provides.
  local function scan()
    local packages, providers = {}, {}
    local root = fs.combine(t.repo, "packages")
    for _, name in ipairs(fs.list(root)) do
      local manifest = dofile(fs.combine(root, name .. "/package.lua"))
      local files_root = fs.combine(root, name .. "/files/blockos")
      local files = fs.isDir(files_root) and lua_files(files_root, {}) or {}
      packages[name] = { manifest = manifest, files = files }
      for _, path in ipairs(files) do
        local relative = path:sub(#files_root + 2)
        local module = relative:match("^kernel/(.+)%.lua$") or relative:match("^lib/(.+)%.lua$")
        if module then
          providers[module] = providers[module] or {}
          providers[module][name] = true
        end
      end
    end
    return packages, providers
  end

  -- The package, the base and everything it depends on, further down too.
  local function reachable(packages, name, seen)
    seen = seen or {}
    if seen[name] then
      return seen
    end
    seen[name] = true
    for _, base in ipairs(BASE) do
      reachable(packages, base, seen)
    end
    local entry = packages[name]
    for dependency in pairs(entry and entry.manifest.depends or {}) do
      reachable(packages, dependency, seen)
    end
    return seen
  end

  local function provided_by(providers, module, allowed)
    for name in pairs(providers[module] or {}) do
      if allowed[name] then
        return true
      end
    end
    return false
  end

  t.it("every package imports only what it depends on", function()
    local packages, providers = scan()
    local problems = {}
    for name, entry in pairs(packages) do
      local allowed = reachable(packages, name)
      for _, path in ipairs(entry.files) do
        -- Hundreds of files: yield now and then, or CraftOS stops the run.
        os.queueEvent("dependencies_spec")
        os.pullEvent("dependencies_spec")
        local handle = assert(fs.open(path, "r"))
        local line_number = 0
        local line = handle.readLine()
        while line do
          line_number = line_number + 1
          for module in line:gmatch("import%(\"([%w_/]+)\"%)") do
            if providers[module] and not provided_by(providers, module, allowed) then
              problems[#problems + 1] = string.format("%s: %s:%d imports %s", name,
                fs.getName(path), line_number, module)
            end
          end
          line = handle.readLine()
        end
        handle.close()
      end
    end
    table.sort(problems)
    t.eq(#problems, 0, "missing dependencies:\n  " .. table.concat(problems, "\n  "))
  end)
end
