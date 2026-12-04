--- The computer roles BlockOS comes with: every kind of computer a feature needs, in one
-- place. A computer picks one when it joins and installs what it lists; nobody has to
-- know which packages a kind of computer needs. Admins may add roles of their own
-- (domain role set) but cannot change these; a BlockOS update may.
--
-- A new feature adds its roles here. Keep descriptions in players' words: they are what
-- the join screen shows.
-- @module builtin_roles

return {
  {
    name = "storage-room",
    description = "The computer of a storage room: reads its chests and moves items",
    packages = { "storage-server", "storage" },
  },
  {
    name = "terminal",
    description = "A terminal by an input and an output chest: find and get items",
    packages = { "storage" },
  },
}
