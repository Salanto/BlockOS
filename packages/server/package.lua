-- The BlockOS server: one per world. Login, computers, names and (later) packages and
-- alerts for every other computer.
return {
  name = "server",
  version = "0.0.0-dev",
  description = "The BlockOS server: accounts, login, computers and names",
  depends = { base = true },
}
