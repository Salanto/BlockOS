# BlockOS

## What this project is

BlockOS is a purpose-built OS for **CC:Tweaked** computers on our own server: it makes
running storage (and later crafting) ourselves fun. The goals, concepts and speed targets
are in `docs/goals.md`; read it before designing anything.

BlockOS v1 is filed away on branch `archive/v1` (tag `archive-v1`). Read it for ideas and
copy from it only what the new design asks for; it is not a reference for how things
should be built.

## Target environment

- **Mod:** CC:Tweaked **1.115.0**
- **Modpack:** SkyFactory 5 (Minecraft 1.20.1, Forge)
- **Language:** Lua, as run by CC:Tweaked's Cobalt VM (Lua 5.2 semantics, with a few 5.3
  additions; see https://tweaked.cc/reference/feature_compat.html). Use freely:
  `table.pack/unpack/move`, `string.pack/unpack`, `utf8`, `goto` (sparingly), `bit32`,
  `__pairs`, `load` with an environment. Never use: `//` and the bitwise operators
  (`&`, `|`, `<<`...), integers (`math.tointeger`, `math.type`, `math.maxinteger`),
  `collectgarbage`, `os.exit`, `os.execute`, `string.dump`, `__ipairs`, `<const>`/`<close>`,
  and Lua 5.5 additions such as `table.create`. Features added in recent CC:Tweaked
  versions may be missing in 1.115.
- Code runs **inside the game**. Tests run in the **CraftOS-PC** emulator, which uses C Lua
  5.2 rather than Cobalt and targets an older CC:Tweaked (about 1.112): passing tests are
  strong evidence, not proof. Check behaviour in-game and against the docs
  (https://tweaked.cc). Verify mod APIs (Advanced Peripherals, Create, AE2) against their
  official docs, never from memory.

## CC:Tweaked constraints

- **Yielding:** a computer that runs too long without yielding is killed ("Too long without
  yielding"). Long loops must yield (`os.pullEvent`, `sleep`, `coroutine.yield`).
- **Event-driven:** networking is built on events (`rednet_message`, `modem_message`,
  `timer`). Run concurrent work with `parallel` or a coroutine scheduler.
- **Modems:** wired (with networking cable), wireless (limited range) and ender (unlimited
  range, cross-dimension). A modem must be opened before rednet works. A wired cable joins
  every cable it touches.
- **Rednet:** `rednet.send`, `rednet.broadcast`, `rednet.receive`, and the built-in
  `rednet.host` / `rednet.lookup` name service (every lookup is a broadcast plus a 2 s
  wait). Messages can be any serialisable Lua value. Reuse rednet where it already does the
  job; build our own only where it falls short, and say why.
- **No security by default:** any computer can send any message and claim any ID or
  hostname. Validate message shape before acting on it.
- **Filesystem:** about 1MB per computer, floppies hold 125KB. `startup.lua` (or
  `startup/`) runs on boot, and a disk's startup runs instead of the computer's own.
  `require` only searches next to the program and the rom.
- **No shutdown notice:** chunk unloads and server stops kill a computer without an event.
  Anything persistent must be written atomically.
- **Computer IDs** (`os.getComputerID()`) are stable per computer and are rednet's
  addresses. Peer liveness uses the local receive time, never the sender's clock.
- **Devices:** computers and turtles come as basic (greyscale) and advanced (colour).
  Never assume a screen size (turtles are 39x13); every screen works with the keyboard.

## Threat model

The network is used only by our own players; there are no outside attackers. Do not
design against man-in-the-middle, eavesdroppers or malicious third parties, and add no
encryption or hardening for them. Security exists to guard against accidents and
misconfiguration and to make the network fun to run, not against adversaries.

- Keep it proportionate: plaintext stored passwords are acceptable, at most a simple
  salted hash. No SHA-256, HMAC or other crypto for auth.
- `math.random` is fine for tokens and salts.
- Fun first: when realism and fun disagree, fun wins. No permission tiers or safety rules
  that only matter against strangers; keep safeguards against accidents.

## Architecture rules

- **One domain, one mode.** Every world has one BlockOS server (login, computer roles,
  names, alerts, packages); every other computer joins it. An unjoined computer can only
  join or become the server. Never write a "works without the server" path.
- **Packages:** one package per feature (`<feature>`: its protocol, commands, screens), plus
  `<feature>-server` when the feature serves something; the server package depends on its
  client package. The base is only what every computer needs. No other package kinds.
- **Computer roles** say what a computer is for and so what it installs. The roles BlockOS
  comes with live in one file (`server/lib/builtin_roles.lua`): a feature that needs a
  new kind of computer adds its role there, with a description in players' words (the
  join screen shows it). Admins may add their own roles but not change the built-in ones.
- **Permissions:** domain admins may do everything. A feature that needs its own groups
  declares them in its manifest and the server creates them; there is no setup step.
- **Speed is a requirement.** Nothing a player waits for runs on a fixed slow round: changes
  are sent when they happen, counts are kept in memory and updated from our own moves,
  a request goes to the computer that can serve it in one step. Measure against the
  targets in `docs/goals.md`.
- **Storage:** every storage system (chests, vaults, AE2...) sits behind one interface:
  list, take, give. Rooms read their own cable; links carry items between rooms;
  terminals (input + output chest) are a concept of their own, set up in one step.
- **Protocols:** every message has a named protocol and a declared shape, checked on
  receipt; declare each protocol name and shape once, in the module both sides load.
- **One app model** for terminals, pocket computers, monitor boards and the desktop.
- **No automatic recovery modes** (no rollback, no safe mode, no fallback paths): installs
  are atomic (stage, compile-check, swap; an interrupted swap is finished at boot); a
  crashing service is restarted with backoff, then marked failed and alerted; a crashing
  base logs and reboots with a growing delay, never to a plain shell. Fixes arrive as a new
  (or pinned previous) version from the server; repair is running the install command
  again (`wget run .../install.lua`).
- **Wireless first:** computers talk over wireless/ender modems; cables only where CC needs
  them: every inventory items move into or out of is on a wired modem, on the same cable
  as the other end of the move (never rely on pushes between blocks attached straight to
  a computer's sides). Building a room or terminal should need as little cabling as
  possible.

## Working rules

- **Refactor freely:** until a version runs in a world, write no compatibility code, no
  migrations and no aliases for renamed things.
- **This file holds rules, not a feature catalogue.** Describe features in the code and
  the README.
- **Build our own:** no community OSes, networking libraries or crypto/DNS packages.
  CC:Tweaked's built-in APIs are expected.

## Code style

Readability comes first. Based on the Olivine Labs and LuaRocks Lua style guides:

- **Naming:** `snake_case` for variables, functions and fields; `PascalCase` only for class
  tables; `UPPER_CASE` for real constants. Booleans read as questions (`is_admin`).
  CC:Tweaked's camelCase APIs are fine; don't wrap them. Never name a variable `arg`.
- **Locals everywhere.** Modules return a table and set no globals.
- **Modules:** `local m = {}` ... `return m`; private helpers are `local function`; public
  functions are `function m.name()`. Dependencies are loaded at the top into locals named
  after the module.
- **One statement per line.** `if` always gets a block. One-line functions only for tiny
  lambdas such as `function() return x end`.
- **Small functions with early returns.** Split long functions into named steps.
- **Errors:** expected failures return `nil, "message"`; programming errors use `error()`.
- **Formatting:** 2-space indent, double quotes, 100-column lines (luacheck).
- **Doc comments:** LDoc style: `---` summary sentence, `@tparam`, `@treturn` (with
  `@treturn[1]`/`@treturn[2]` for `value` vs `nil, err`). Each module starts with a
  `--- summary` and `@module name`. Comments explain *why*; the code shows *what*.

## Testing

- Tests run inside CraftOS-PC with the real CC APIs: `tools/test.sh [advanced|basic|both]`
  (Git Bash on Windows finds the portable build in `%LOCALAPPDATA%\Programs\CraftOS-PC`;
  elsewhere set `CRAFTOS`). Lint with `luacheck .` (Windows:
  `%LOCALAPPDATA%\Programs\luacheck\luacheck.exe`). Run both before every commit; CI runs
  both computer types and luacheck on every push.
- Specs live in `tests/*_spec.lua` and return `function(t)`; use `t.it`, `t.ok`, `t.eq`,
  `t.skip`, `t.with_input()` (type into prompts), `t.fake_peripherals`, `t.sandbox`.
  `t.fresh_import()` loads modules from `packages/*/files/blockos/lib` with every path
  inside the sandbox.
- The runner simulates a basic computer with a terminal whose `isColour()` is false.
- CraftOS-PC does not emulate turtles: test turtle logic with a stub `turtle` table and
  check real behaviour in-game.
- Parked: `tests/parked/` holds specs for carried-over code that does not run yet (the
  machine icons need a UI and a dot-drawing module).

## Git

- Commit messages: one short summary sentence, then short bullet points.
- No Claude attribution in commits or PRs: no `Co-Authored-By`, no session URL, no
  "Generated with" lines.
