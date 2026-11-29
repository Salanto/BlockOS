--- Crash-safe file helpers.
--
-- CC gives no warning before a computer stops (chunk unload, server stop), so all
-- persistent state is written atomically: write `path.tmp`, delete `path`, then
-- move the temp file into place. Readers fall back to `path.tmp` when `path` is
-- missing, which covers a crash between the delete and the move.
-- @module fsx

local fsx = {}

local function ensure_parent_dir(path)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then
    fs.makeDir(dir)
  end
end

--- Read a whole file as bytes.
-- @tparam string path
-- @treturn string|nil The contents, or nil if the file does not exist.
function fsx.read_raw(path)
  if not fs.exists(path) or fs.isDir(path) then
    return nil
  end
  local handle = fs.open(path, "rb")
  if not handle then
    return nil
  end
  local data = handle.readAll() or ""
  handle.close()
  return data
end

--- Write bytes to a file directly (not atomic), creating parent directories.
-- @tparam string path
-- @tparam string data
function fsx.write_raw(path, data)
  ensure_parent_dir(path)
  local handle, err = fs.open(path, "wb")
  if not handle then
    error("cannot write " .. path .. ": " .. tostring(err), 2)
  end
  handle.write(data)
  handle.close()
end

--- Atomically replace a file's contents.
-- @tparam string path
-- @tparam string data
function fsx.write(path, data)
  local tmp = path .. ".tmp"
  fsx.write_raw(tmp, data)
  if fs.exists(path) then
    fs.delete(path)
  end
  fs.move(tmp, path)
end

--- Read a file written with `fsx.write`, recovering from an interrupted write.
-- @tparam string path
-- @treturn string|nil
function fsx.read(path)
  return fsx.read_raw(path) or fsx.read_raw(path .. ".tmp")
end

--- Atomically write a table as serialised Lua.
-- @tparam string path
-- @tparam table value
function fsx.write_table(path, value)
  fsx.write(path, textutils.serialise(value))
end

--- Read a table written with `fsx.write_table`.
-- @tparam string path
-- @treturn table|nil The table, or nil if missing or unreadable.
function fsx.read_table(path)
  local data = fsx.read(path)
  if not data then
    return nil
  end
  local value = textutils.unserialise(data)
  if type(value) ~= "table" then
    return nil
  end
  return value
end

--- Delete a file and any leftover temp copy.
-- @tparam string path
function fsx.delete(path)
  if fs.exists(path) then
    fs.delete(path)
  end
  if fs.exists(path .. ".tmp") then
    fs.delete(path .. ".tmp")
  end
end

------------------------------------------------------------------------------
-- Transactions: several files, maybe on several disks, changed all or not at all
------------------------------------------------------------------------------
--
-- Moving data from one disk to another (a mailbox, a package) is a write there and a
-- delete here; a package is two files. A transaction makes such a change atomic:
--   1. the journal (on the computer's own disk) is written: state "prepare", the paths
--   2. every new file is written next to its place as `path.new`
--   3. the journal is rewritten with state "commit": from here on the change happens
--   4. each `path.new` is moved into place, then the deletes run; the journal goes
-- fsx.recover settles a journal left by a crash: before the commit it removes the
-- `.new` files (nothing changed), after it does steps 4 again (every step can repeat).

--- Suffix of a file staged by a transaction.
fsx.STAGED = ".new"

local function apply_plan(plan)
  local written = {}
  for _, path in ipairs(plan.writes or {}) do
    written[path] = true
    local staged = path .. fsx.STAGED
    if fs.exists(staged) then
      if fs.exists(path) then
        fs.delete(path)
      end
      fs.move(staged, path)
    end
  end
  for _, path in ipairs(plan.deletes or {}) do
    if not written[path] then
      fsx.delete(path)
    end
  end
end

--- Settle a transaction a crash interrupted (see above). Safe to call any time.
-- @tparam string journal The journal's path.
-- @treturn boolean True if there was one.
function fsx.recover(journal)
  if not fs.exists(journal) and not fs.exists(journal .. ".tmp") then
    return false
  end
  local plan = fsx.read_table(journal)
  if plan and plan.state == "commit" then
    apply_plan(plan)
  elseif plan then
    for _, path in ipairs(plan.writes or {}) do
      if fs.exists(path .. fsx.STAGED) then
        fs.delete(path .. fsx.STAGED)
      end
    end
  end
  fsx.delete(journal)
  return true
end

--- Start a change to several files that happens completely or not at all.
-- @tparam string journal Where to keep the journal: on the computer's own disk, which
--   does not go away like a floppy.
-- @treturn table { write(path, data), delete(path), commit() -> true | nil, err }
function fsx.transaction(journal)
  fsx.recover(journal)
  local writes, deletes = {}, {}
  local transaction = {}

  function transaction.write(path, data)
    writes[#writes + 1] = { path = path, data = data }
  end

  function transaction.delete(path)
    deletes[#deletes + 1] = path
  end

  function transaction.commit()
    local plan = { state = "prepare", writes = {}, deletes = deletes }
    for index, write in ipairs(writes) do
      plan.writes[index] = write.path
    end
    fsx.write_table(journal, plan)
    for _, write in ipairs(writes) do
      local ok, err = pcall(fsx.write_raw, write.path .. fsx.STAGED, write.data)
      if not ok then
        fsx.recover(journal) -- still "prepare": the staged files go, nothing changed
        return nil, tostring(err)
      end
    end
    plan.state = "commit"
    fsx.write_table(journal, plan)
    apply_plan(plan)
    fsx.delete(journal)
    return true
  end

  return transaction
end

--- Tidy up after writes that were cut off (e.g. the chunk unloaded mid-save).
--
-- For every `name.tmp` in `dir`: if `name` exists, the temp file is a leftover
-- and is deleted; if not, the write got as far as deleting the old file, so the
-- temp file is the newest complete copy and is moved into place.
-- @tparam string dir
-- @treturn number How many temp files were handled.
function fsx.finish_interrupted_writes(dir)
  if not fs.isDir(dir) then
    return 0
  end
  local handled = 0
  for _, name in ipairs(fs.list(dir)) do
    local final_name = name:match("^(.+)%.tmp$")
    if final_name then
      local tmp = fs.combine(dir, name)
      local final = fs.combine(dir, final_name)
      if fs.exists(final) then
        fs.delete(tmp)
      else
        fs.move(tmp, final)
      end
      handled = handled + 1
    end
  end
  return handled
end

--- List all files below a directory.
-- @tparam string dir
-- @treturn {string...} Sorted paths relative to `dir`.
function fsx.walk(dir)
  local found = {}

  local function visit(current, relative)
    for _, name in ipairs(fs.list(current)) do
      local full = fs.combine(current, name)
      local rel = relative and (relative .. "/" .. name) or name
      if fs.isDir(full) then
        visit(full, rel)
      else
        found[#found + 1] = rel
      end
    end
  end

  visit(dir, nil)
  table.sort(found)
  return found
end

--- Total size of all files below a directory.
-- @tparam string dir
-- @treturn number Bytes (0 if the directory does not exist).
function fsx.tree_size(dir)
  if not fs.exists(dir) then
    return 0
  end
  local total = 0
  for _, relative in ipairs(fsx.walk(dir)) do
    total = total + fs.getSize(fs.combine(dir, relative))
  end
  return total
end

return fsx
