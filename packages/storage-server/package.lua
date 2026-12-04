-- A storage room's computer: reads the inventories on its cable and moves items.
return {
  name = "storage-server",
  version = "0.0.0-dev",
  description = "A storage room: counts its chests, stores inputs, delivers items",
  depends = { storage = true },
}
