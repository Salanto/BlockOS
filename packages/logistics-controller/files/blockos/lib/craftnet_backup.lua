--- Copies of the controller's crafting books on BAK- floppies, and back.
--
-- Opt-in (`logistics set backup on`, the setting blockos.logistics.backup): the controller
-- claims blank floppies as BAK-1, BAK-2, ... (only blank ones: diskstore.claim) and every
-- few minutes writes the orders, the recipe library and its config onto each. A
-- controller that starts without its books (a new computer, a wiped disk) takes the
-- newest copy it finds.
-- @module craftnet_backup

local fsx = import("fsx")

local craftnet_backup = {}

--- Who the disks belong to (see diskstore.owned).
craftnet_backup.OWNER = { prefixes = { "BAK-" }, folder = "blockos-backup" }
--- Seconds between copies.
craftnet_backup.SECONDS = 300
-- The file inside each backup folder that says when it was written (real ms).
local STAMP = "written"

-- The backup folders: on every BAK- disk (claiming blank ones), unless given.
local function folders_of(folders)
  if folders then
    return folders
  end
  local diskstore = import("diskstore")
  diskstore.claim(craftnet_backup.OWNER)
  local list = {}
  for _, found in ipairs(diskstore.owned(craftnet_backup.OWNER)) do
    list[#list + 1] = fs.combine(found.path, craftnet_backup.OWNER.folder)
  end
  return list
end

--- Copy files into every backup folder.
-- @tparam table files [name] = path on this computer
-- @tparam[opt] {string...} folders where to (default: the BAK- disks)
-- @treturn number how many folders got a full copy
function craftnet_backup.save(files, folders)
  local written = 0
  for _, folder in ipairs(folders_of(folders)) do
    local ok = true
    for name, path in pairs(files) do
      if fs.exists(path) then
        local data = fsx.read_table(path)
        ok = ok and data ~= nil and pcall(fsx.write_table, fs.combine(folder, name), data)
      end
    end
    if ok then
      ok = pcall(fsx.write_table, fs.combine(folder, STAMP), { at = os.epoch("utc") })
    end
    if ok then
      written = written + 1
    end
  end
  return written
end

--- Put back files that are missing here, from the newest backup folder.
-- @tparam table files [name] = path on this computer
-- @tparam[opt] {string...} folders where from (default: the BAK- disks)
-- @treturn {string...} the names restored
function craftnet_backup.restore(files, folders)
  local newest, newest_at = nil, -1
  for _, folder in ipairs(folders_of(folders)) do
    local stamp_path = fs.combine(folder, STAMP)
    local stamp = fs.exists(stamp_path) and fsx.read_table(stamp_path) or nil
    local at = type(stamp) == "table" and tonumber(stamp.at) or 0
    if at > newest_at then
      newest, newest_at = folder, at
    end
  end
  local restored = {}
  if not newest then
    return restored
  end
  local names = {}
  for name in pairs(files) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local copy = fs.combine(newest, name)
    if not fs.exists(files[name]) and fs.exists(copy) then
      local data = fsx.read_table(copy)
      if data ~= nil and pcall(fsx.write_table, files[name], data) then
        restored[#restored + 1] = name
      end
    end
  end
  return restored
end

return craftnet_backup
