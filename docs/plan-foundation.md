# Plan: the foundation and the first milestone

**Milestone:** a domain with login, one storage room, and a terminal that delivers items to
its output chest, measured against the speed targets in `docs/goals.md`.

Each step is a commit (or a short branch), tested locally with `tools/test.sh` before the
next starts. Nothing is pushed or released until the user says so.

## Packages for the milestone

| Package | On | What it holds |
|---|---|---|
| `base` | every computer | loader, supervisor (import, scheduler, services, log, config, files), installer, network (modems, messages, rpc), domain client (join, login, names, computer roles, status) |
| `server` | the BlockOS server | directory (users, groups, computers, roles), sessions, names, package store, alerts hub with Discord |
| `storage` | players' computers, terminals | storage protocol, the storage app (catalogue, search, fetch), terminal app |
| `storage-server` | a room computer | the room service: reads its cable, keeps counts, watches inputs, moves items, sort |

One base package instead of v1's core + net + domain: every computer needs all of it, and
the install script fetches it (see step 5). It can be split later if it grows.

## Reused from v1 (`archive/v1`), read and copied, then trimmed

- `core/kernel/fsx.lua`: atomic writes (`write` via `.tmp` + move), `read_table`,
  `transaction` (journal), `finish_interrupted_writes`.
- `net/lib/wire.lua`: the message envelope (request / response / event, `v`), schemas,
  `wire.parse`, `wire.validate`.
- Ideas, not code: `rpc.lua` (reply matching, retries, run each request once),
  `scheduler.lua` / `services.lua` (supervised services with backoff), the inventory
  storage source (`logistics-node/lib/storage_sources/inventory.lua`: labels read once,
  double chests).
- Not reused: loader rollback, standalone/managed modes, announces, package kinds, lone
  mode, ports.

## Steps

### 0. Local test runner
Install CraftOS-PC on Windows; make `tools/test.sh` run from Git Bash with `CRAFTOS` set
(patch `tools/craftos-run.sh` where Windows differs). The harness spec passes locally.

### 1. Supervisor
- `/startup.lua` is the loader: finish an interrupted swap, run the supervisor (`boot.lua`), and on a crash
  log it and reboot after a growing delay (5 s, 10 s, ... capped at 5 min; reset after 10
  minutes up). Never a plain shell. The loader is part of `base` and is updated like
  everything else (written atomically).
- `import(name)` loads `/blockos/lib/<name>.lua` once; tests point it at the repo
  (`t.fresh_import` adapted).
- Files (`fsx`), log (rotating, small), config (`blockos.*` settings with defaults in code).
- Scheduler + services: `services/<name>.lua` returns `{ name, run(ctx) }`; crashes restart
  with backoff, five in two minutes mark it failed and raise a problem (sent to the server
  as an alert once step 4 exists). Services never draw to the terminal.
- Specs: loader swap finishing, crash backoff timing, service restart/failed.

### 2. Installer and package format
- A package is `textutils.serialise({ manifest, files })`; manifest `{ name, version,
  description, depends, roles?, apps? }`. No compression until sizes ask for it.
- Install: build the whole new tree in `/blockos.new`, compile-check every `.lua`, check
  space, write the state file, swap `/blockos` -> delete old; the loader finishes a swap
  cut short. No old copy is kept.
- `tools/build.lua` (runs in CraftOS-PC) builds `*.pkg`, `index.lua` (version, size, sum
  per package) and the install script.
- Specs: install, upgrade, interrupted swap, refused when space is short.

### 3. Network
- Open every modem; wireless/ender carry rednet. Wired modems are only for inventories.
- `wire` from v1; `rpc`: `call(id, protocol, op, args, opts)` with reply matching,
  timeout, retries, and a per-request id so a retried request runs once; `serve(protocol,
  handlers)` runs each request in its own coroutine; handlers declared with their schema.
- Specs: two emulated computers (`periphemu`, the optional second computer in
  `craftos-run.sh`) exchange requests and events; a lost reply is retried once, run once.

### 4. Server and domain client
- The server is found with `rednet.lookup("blockos.server")` once, then remembered; every
  other lookup (names, services) asks the server directly.
- Directory: users (plain or salted-hash passwords), groups (`admins`, `users`; feature
  groups created from manifests), computers (token issued at join), names
  (`<hostname>` -> computer id, service records `storage-room -> id`).
- Login: password once to the server -> session token (24 h, saved on the server); every
  service checks a token with the server on each request. Local admin account only for
  the server's own keyboard.
- Join: from the bootstrap (see 5) or `domain join`: any user's login, the computer gets
  its token and hostname.
- Status: each computer reports every few minutes (version, services, problems); the
  server raises problems as alerts.
- Specs: join, login, token check, name lookup, group check, feature groups from a manifest.

### 5. Install command and the package store
- No floppy. Every computer starts with one command:
  `wget run https://github.com/Salanto/BlockOS/releases/latest/download/install.lua`
  (a small script with a minimal fetch client; the plain release download link, never
  `api.github.com`). It asks one question:
  - **Become the server:** download `server` + `base` from GitHub releases
    (`releases/latest/download/...`, never `api.github.com`), install, create the admin.
  - **Join:** find the server over rednet, log in, fetch `base` from it, install, join.
- Server package store: packages on the server's disk and attached disk drives;
  `blockos.pkg` rpc: `index`, `fetch { name }`, `publish { raw }` (admins), `import`
  (latest GitHub release, admins).
- Computer roles on the server (`role -> packages + settings`); each computer applies its
  roles after boot and when told, installs and updates only from the server, reboots when
  nobody is logged in.
- Specs: bootstrap both paths against a fake server and a fake `http`; role apply.

### 6. Alerts
- The server's alerts hub: `alert { source, level, title, text?, key? }` from any joined
  computer; repeats of an active key wait; `ok` resolves. Channel kinds: Discord webhook
  first (HTTP), in-game computers second. Config with the `admin` app later; a command
  for now.
- Specs: routing by level, repeat suppression, resolve, Discord payload shape (fake http).

### 7. Storage room
- Storage interface: a storage system is `{ list(), take(item, count, to), give(...) }`
  over CC inventories; first kind: any inventory on the room's cable (chests, barrels,
  Colossal Chests, Create vaults, a Sophisticated Storage Controller as one inventory).
- The room service (`storage-server`): finds its cable's inventories; reads all of them
  once at start (in parallel batches); keeps counts in memory and updates them from its
  own moves; re-reads in the background slowly to catch outside changes; registers the
  service record `storage-room`.
- Inputs: input chests are listed every ~0.5 s on their own and emptied at once.
- Requests: `fetch { item, count, to }` moves straight from storage to the target
  inventory and answers with what moved. Events: `changed { item, count }` pushed to
  subscribers right away.
- `sort`: merge partial stacks, empty the fullest-gaps chests into the rest, report what
  moved.
- Specs with `t.fake_peripherals` / `t.fake_chest`: counts after moves, input emptied,
  fetch, sort result; a timing spec for the read of 50 fake chests.

### 8. Terminal and the storage app
- Terminal setup in one step: on the terminal computer, `terminal setup` asks to drop any
  item into the input chest, then into the output chest; the room sees which inventories
  changed and saves the terminal (computer -> input, output). Both chests on the room's
  cable.
- The storage app: catalogue with search (type to filter), amount, fetch to this
  terminal's output; works with the keyboard, on basic and advanced computers and on
  pocket computers (fetch to a chosen terminal). A small UI module (list, search box,
  prompt, status line) shared by later apps; boards and the desktop come later.
- Specs: app with `t.with_input` against a fake room; terminal setup with fake chests.

### 9. Milestone check (in-game, user)
Fresh world computer: install command -> become the server; second computer: install
command -> join; third:
join, role "storage room" installs `storage-server`; place chests and a terminal; measure:
input emptied, fetch arrives, catalogue updates (targets: about a second each).

## Decisions taken in this plan (say if any is wrong)

- One `base` package (supervisor, network, domain client) instead of three.
- No catalogue coordinator for now: clients find rooms through the server's service
  records and subscribe to each room's change events; routing between rooms comes with
  exchanges, after the milestone.
- Packages uncompressed at first.
- GPS, boards, desktop, exchanges and links come after the milestone.
