-- storage: find and get items from every storage room (see storage_app for the keys).
import("storage_app").run({ terminal = import("storage_terminal").config() })
