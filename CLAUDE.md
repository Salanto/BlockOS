# BlockOS

## What this project is

BlockOS is a general-purpose, minimal **network operating system** for computers in the
**CC:Tweaked** Minecraft mod. Its goal is to make it easy for several in-game computers to
talk to each other over modems on a **rednet**-enabled network.

It models real-world networking concepts, deliberately simplified, so that PCs can communicate
seamlessly by name instead of by raw computer ID:

- **DNS**: our own name-resolution service mapping human-readable hostnames to computer IDs.
- **Dynamic computer lookup**: computers announce/discover each other at runtime, so the
  network keeps working as machines join, leave, reboot, or change roles.

## Target environment

- **Mod:** CC:Tweaked **1.115.0**
- **Modpack:** SkyFactory 5 (Minecraft 1.20.1, Forge)
- **Language:** Lua, as run by CC:Tweaked's Cobalt VM (Lua 5.2 semantics, with a few 5.3
  additions; see https://tweaked.cc/reference/feature_compat.html). Use freely:
  `table.pack/unpack/move`, `string.pack/unpack`, `utf8`, `goto` (sparingly), `bit32`,
  `__pairs`, `load` with an environment. Never use: `//` and the bitwise operators
  (`&`, `|`, `<<`...), integers (`math.tointeger`, `math.type`, `math.maxinteger`),
  `collectgarbage`, `os.exit`, `os.execute`, `string.dump`, `__ipairs`, `<const>`/`<close>`,
  and Lua 5.5 additions such as `table.create` (newer than the CC:Tweaked we are locked
  to). Features added in recent CC:Tweaked versions may be missing in 1.115.
- Code runs **inside the game**. For testing outside the game it runs in the **CraftOS-PC**
  emulator (see Testing). CraftOS-PC uses C Lua 5.2 rather than Cobalt and targets an older
  CC:Tweaked (about 1.112), so passing tests are strong evidence, not proof: still check
  behaviour in-game and against the CC:Tweaked docs (https://tweaked.cc).

## CC:Tweaked constraints to keep in mind

- **Yielding:** a computer that runs too long without yielding is killed
  ("Too long without yielding"). Long loops must yield (`os.pullEvent`, `sleep`, `coroutine.yield`).
- **Event-driven:** networking is built on events (`rednet_message`, `modem_message`, `timer`).
  Use `parallel.waitForAny` / `parallel.waitForAll` or a coroutine scheduler to run the network
  stack alongside user programs.
- **Modems:** wired modems (with networking cable), wireless modems (limited range), and ender
  modems (unlimited range, cross-dimension). A modem must be opened (`rednet.open(side)` or
  `peripheral.find("modem", rednet.open)`) before rednet works.
- **Built-in rednet:** `rednet.send`, `rednet.broadcast`, `rednet.receive(protocol, timeout)`,
  and the built-in `rednet.host` / `rednet.lookup` name service. Messages can be any
  serialisable Lua value (tables included).
- **No security by default:** any computer can send any message and claim any ID or hostname.
  Validate message shape before acting on it, so a buggy or misconfigured computer can't break
  others.
- **Filesystem:** each computer has its own disk (about 1MB; floppies hold 125KB).
  `startup.lua` (or `startup/`) runs on boot, and a disk's startup runs *instead of* the
  computer's own. Each program's `require` only searches next to that program and the rom, so
  BlockOS code uses the kernel's `import` instead (see Architecture).
- **No shutdown notice:** chunk unloads and server stops kill a computer without any event.
  Anything persistent must be written atomically (`fsx.write`).
- **Computer IDs** (`os.getComputerID()`) are stable per computer and are the underlying address
  that rednet uses; hostnames are BlockOS's layer on top.

## Security and authentication

A simple security layer loosely modelled on **Active Directory**, using **basic auth**
(decided: no NTLM-style challenge-response, no Kerberos, no message signing). It controls who
may log in, which packages a computer may pull, and who may use services and control panels.

| AD | BlockOS |
|---|---|
| Domain / domain controller | `dcpromo` (package `domain-controller`) creates a domain such as `home`; the controller serves protocol `blockos.domain`. It is **exclusive**: no other optional packages on it unless `--force`. |
| Users and groups | Stored on the controller. Flat groups; built in: `domain-admins` and `domain-users` (everyone). A group may be open to `everyone` (every domain user, now and later) and may be `managed_by` another group, whose members can change it without a domain admin. |
| Module roles | Packages declare roles in their manifest. Not joined: the module is open (standalone). Joined: still open until a domain admin runs the guided `domain setup <package>`, which creates the roles (defaults: admins = the installing admin, users = everyone); from then on access comes from the roles (`roles.allows`). A module's `<module>-admins` role manages its other roles and may create more (`<module>-...`, e.g. one per storage node). The mode is read from the directory (`group_get`), so every computer agrees. |
| Computer accounts | `domain join` needs any domain user's login (friends only: joining is not guarded). The computer gets a long-lived **computer token** (on disk on both sides; revoked by removing the account). It authorises status reports, user logins, registering its own service records and system-to-system calls (`rpc.require_computer`). `domain leave` needs no password when a domain user is logged in. |
| Logging in | The password goes once, in plain text, to the controller, which returns a **session token** (24 hours of real time, saved on the controller so it survives restarts). Services check the token with the controller on **every** request (`rpc.require_user`): no cached logins, so logout and group changes apply at once. When a program finds its login expired it asks for the password once and retries (`rpc.call` option `relogin`; never in services). Farm computers, displays and turtles can log a local user in at boot (`blockos autologin <user>`); a domain admin can let a computer log a domain user in by itself (`domain computer autologin <computer> <user>`, op computer_autologin; the computer asks with op autologin and its computer token, no password stored; the session renews itself). |
| Local accounts | Always available as `.\name`, e.g. when the controller is down. A bare name means a domain user once joined. Domain admins are admins on every joined computer. |
| AD-integrated DNS | The controller holds host records (`<host>.<domain>`, updated by each computer itself) and service records (e.g. `pkg -> storage`). Services register records pointing at their own computer at start (`domain.register_service`); domain-admins can add any record. |
| Users and Computers tool | `dsa` (full-screen) and `domain` (command line). |
| Roaming profiles | Each domain user's profile (`profiles[name]`: up to 8 apps and `blockos.*` settings, 1KB) lives in the directory. At login the domain-client's session hook (`session.set_login_hook`) fetches it: apps open in tabs on advanced devices (the rom multishell is started with its first shell running `bin/session-apps.lua`, see `session.patch_multishell`; plain multishell if the rom file differs) and are listed on basic ones; settings defined with `roams = true` (`config.define`) apply for the session only (`config.set_session`). `profile` command. |
| Group policy (computer roles) | Named computer roles in the directory (`computer_roles`: packages + `blockos.*` settings), assigned to computers in `dsa`/`domain computer assign`. Each joined computer's `computer-config` service fetches its merged config (`computer_config`, computer token) after boot, every `blockos.domain.update_interval` s (30 min) and on `blockos_update_now` (`domain update`, later remote admin), applies settings, installs missing packages and updates changed ones (only those) from the domain's pkg server (never GitHub by itself); it reboots when nobody is logged in, otherwise a notice says the update applies after logout. `blockos.domain.auto_update = false` turns automatic installs off. Roles are a desired state (like Puppet or Terraform): by default packages are never removed; a role marked keep-only (`prune`, `dsa` `k`, `domain computer only <role> on`) makes its computers remove optional packages none of their roles list, except `computer_config.KEEP` (domain), the base and dependencies of what is kept. `domain update --plan` and the manage op `plan` (dsa computer info) show installs, updates, removals and settings without applying. |

Login providers: `auth.register_provider(name, provider)`; core has `local`, the `domain`
package adds `domain`. Left out on purpose: organisational units, group policy, trusts,
replication, cached logins.

**Threat model:** the network is used only by our own players; there are no outside
attackers. Do **not** design against man-in-the-middle, eavesdroppers, or malicious third
parties, and don't add encryption or hardening for them. The security layer exists to build a
proper, realistic network the fun way (accounts, domains, logins, permissions), and to
guard against accidents and misconfiguration, not adversaries.

Things to keep in mind:

- Keep it proportionate. Plaintext stored passwords are acceptable; at most use a simple salted
  hash. Don't implement SHA-256/HMAC or other crypto for auth.
- `math.random` is fine for session tokens and salts given the threat model.

## Design principles

- **Fun first (friends only):** we only play with friends, so when realism and fun disagree,
  fun wins. Default to open (e.g. logistics is usable by everyone), avoid extra
  password prompts and admin chores, give common actions a short path, and don't add
  permission tiers or safety rules that only matter against strangers. Keep only safeguards
  against *accidents* (bad updates, full disks, missed events).

- **Standalone first, managed in a domain:** every module works on its own and open, with no
  domain needed. In a domain it switches to managed mode only after a guided setup by a domain
  admin, and its roles start open to everyone. Joining never locks anyone out; complexity
  (e.g. one person's storage node kept private) is opt-in. See Module roles above.

- **Build our own:** this is a hobby project to build a proper network stack ourselves. Do not
  pull in or copy existing community OSes, networking libraries, or crypto/DNS packages; write
  our own implementation. (Using CC:Tweaked's built-in APIs, including rednet, is expected;
  see below.)

- **Reuse rednet, don't reinvent it:** if rednet already provides a feature (addressing,
  message delivery, protocol filtering, repeating, `rednet.host` / `rednet.lookup` name
  hosting, etc.), use it directly or build on top of it. Only implement our own version when
  rednet genuinely lacks the capability, and note in code/docs why the built-in wasn't enough.

- **Minimal:** small footprint, few files, easy to copy onto a fresh computer.
- **Simplified realism:** borrow concepts (DNS, discovery, protocols) from real networking, but
  drop complexity that doesn't pay off in-game.
- **Robust to churn:** computers and chunks unload, servers restart, players break things. Handle
  timeouts, stale entries, and missing peers gracefully.
- **Clear protocols:** every message type should have a named rednet protocol string and a
  documented message shape.

- **Lean base, optional extras:** the base install (`core` + `net`) does just enough to get a
  device onto the network. Specialised software (for example the auth server, or a service that
  polls machines on a subnet modem, ...) ships as **optional packages** installed with `pkg`.
- **Every device behaves the same:** basic and advanced computers and turtles (pockets later).
  See Device rules.

## Code style

Readability comes first. Based on the Olivine Labs and LuaRocks Lua style guides:

- **Naming:** `snake_case` for our variables, functions and fields; `PascalCase` only for class
  tables (e.g. `Scheduler`); `UPPER_CASE` for real constants. Booleans read as questions
  (`is_admin`, `is_online`). CC:Tweaked's own APIs are camelCase; that is fine, don't wrap them.
  Never name a variable `arg`.
- **Locals everywhere.** Modules return a table and set no globals. The only intentional
  globals are `blockos` (public API) and `import` (module loader).
- **Modules:** `local m = {}` ... `return m`; private helpers are `local function`; public
  functions are `function m.name()`. Import dependencies at the top into locals named after
  the module.
- **One statement per line.** `if` always gets a block. One-line functions are fine only for
  tiny lambdas such as `function() return x end`.
- **Small functions with early returns.** Split long functions into named steps
  (see `pkg.apply`).
- **Errors:** expected failures return `nil, "message"`; programming errors use `error()`.
  Programs called non-interactively signal failure by raising.
- **Formatting:** 2-space indent, double quotes, 100-column lines (enforced by luacheck).
- **Doc comments:** LDoc style. `---` summary sentence, then `@tparam type name`, `@treturn`,
  with `@treturn[1]`/`@treturn[2]` for `value` vs `nil, err` results. Each module starts with
  a `--- summary` and `@module name`. Comments explain *why*; the code shows *what*.

## Architecture

### Repository layout

```
packages/<name>/package.lua    manifest { name, version, description, depends, optional }
packages/<name>/files/...      files, at the path they are installed to (relative to /)
installer/install.lua          online installer (release asset)
tools/build.lua                builds release assets (runs in CraftOS-PC)
tools/craftos-run.sh           runs a program in a fresh headless CraftOS-PC computer
tools/test.sh                  run the tests in CraftOS-PC (used by CI)
tools/build.sh                 builds dist/ for a release
tests/run.lua, tests/*_spec.lua  test runner and specs (run inside CraftOS-PC)
```

Packages: `core` (kernel, session, package manager, installers) and `net` (modems, hostname,
peers). Both are required; anything else should be `optional = true`.

Every optional package has a manifest `kind` (checked by `pkg.check_kind` in the build):
`protocol` (protocol names, schemas, client library: `<family>-protocol`, and where a
family's directory `roles` are declared), `library` (code several applications share, e.g.
`logistics-hub`), `application` (services), `tools` (commands and screens: `<family>-tools`)
and `bundle` (no files, only `depends`, e.g. `logistics`). A computer installs only the part it
needs: a storage node gets `logistics-node`, not the tools. Tools manage their server over the
network from any computer and never depend on it (installing tools must not start a server);
`pkg install` lists what comes along and marks services. Families: domain (`domain-protocol`,
`domain`, `domain-tools`, `domain-controller`), logistics, mail (`mail-server`, `mail-client`,
`mail-tools`), msg, turtle (`turtle-remote`, `turtle-tools`), pkg-server, alerts
(`alerts-protocol`, `alerts-hub`, `alerts-tools`).

Logistics commands use short words: `get` (stock first, the rest ordered after a preview), `chests`/`chest <chest> ...`, `machines [scan]`, `recipes`/`recipe <item> ...`, `set sound|backup|name|react`; old spellings are mapped (`RENAMED` in bin/logistics.lua, `NEW_SPELLING` in logistics_craft_cli) for one release. `remove` is the word for dropping things, `--yes`/`-y` and `--server name`/`--server=name` are taken everywhere.

Shared kernel/lib helpers worth knowing before writing another copy: `events` (per-coroutine
event buffering), `fsx.transaction` (several files, also on several disks, changed all or not at
all: moves between disks go through it), `lock`, `diskstore` (data on disk drives, spilling to the next one;
`diskstore.claim` takes blank floppies for one server by label prefix: `MAIL-`, `PKG-`),
`notices`, `pixels.colours_per_cell` (a picture fits CC's two colours per cell), `machine_icons` (machine pictures per mod: sets in `lib/machine_icons/<set>.lua` from `machine-icons-<mod>` packages, generated by `tools/machine_icons.py`), `ui.checklist` (let people tick from what exists instead of typing names),
`alerts` (`alerts.raise`: tell the network's alert hub something needs
attention; it routes to Discord, webhooks, mail, computers), `tab_app` (tabbed screens; when a
tab's hints do not fit, the footer ends in `? More` and `?` lists every key; `searchable = true` gives a tab the `/` search bar, `search_text(row)` says what a row is found by),
`logistics_scan` (`logistics craft scan`: machine blocks seen by the storage modem, grouped by block id into station groups; known slot layouts fill a taught recipe's supply slots), `logistics_hub_link` (how node-side services reach the hub: the controller here directly, elsewhere by rpc, else the node's own hub for claim and library), `logistics.persisted(path, default)` (a table in a file: `state`, `save(value)`), `discovery` (service lookup with a 60 s cache), `net.self_name`/`net.position`, service providers (`ctx.provide`, `services.await`).
When the controller is unreachable, roles degrade open: stale role info is kept and roles open
to everyone stay usable.

**Alerts are the one way to say something needs attention.** A problem on the computer itself
(a failed service, missing hardware, a full disk) is a notice with a level:
`notices.set(key, text, "warn" | "error")` (no level = a message for the user, e.g. new mail).
Controllers are the alert brokers, so other computers never need the alerts package: joined
computers send their problems in the status report (and a moment after they change), and the
domain controller raises and resolves them (`dc_alerts`, `alerts.problem_tracker`), plus its
own problems and an info alert for computers that stop reporting. The logistics hub raises
level alerts, silent nodes and failed crafting jobs for its nodes. Without a domain, the alert
hub raises its own computer's problems. Other code with something to report and a hub it can
reach calls `alerts.raise` (from a loop: `alerts.sender()`); keys name the problem so repeats
are dropped and `ok` resolves it. Local outputs (redstone lamps, speaker chimes, the
`blockos.logistics.alert` feed for logistics boards) stay where they are.

### On the device

```
/startup.lua            the loader (core/files/blockos/loader.lua); upgrades never replace it
/blockos/boot.lua       kernel entry point: sets up `blockos`, starts services and the session
/blockos/kernel/*.lua   core modules (paths, fsx, log, config, device, ui, auth, setup,
                        pkg, scheduler, services, session)
/blockos/lib/*.lua      modules from other packages (e.g. net)
/blockos/services/*.lua service definitions
/blockos/bin/*.lua      commands, prepended to the shell path
/blockos/packages.db    installed packages (inside the tree, so it always matches it)
/blockos.old/           previous version, for rollback
/etc/blockos/           passwd, bootcount, upgrade.state, startup.bak/
/var/log/blockos.log    system log (rotated at blockos.log.max_size, default 8KB; one old copy)
/.settings              CC settings; BlockOS keys are `blockos.*`, defaults defined in code
```

`import("name")` loads `/blockos/kernel/name.lua` or `/blockos/lib/name.lua` once. All paths
go through `paths.lua`, so tests and installers can redirect everything with `paths.prefix`.

### Boot and recovery rules

- The loader finishes or undoes an interrupted upgrade/rollback (`upgrade.state` = `swap` or
  `rollback`), counts boots that never reached the login screen, rolls back once at the 4th
  failure and gives up (plain CraftOS shell) at the 7th or when nothing is left to roll back to.
- The kernel resets `bootcount` once the login screen is up. If the kernel ever returns or
  crashes, the loader logs it and reboots: never fall through to an unauthenticated shell.
- Upgrades build the complete new tree in `/blockos.new`, check every `.lua` file compiles,
  then swap. Never write into `/blockos` in place. Space is checked first; if it is short the
  update refuses and says how much to free.
- The install disk doubles as the recovery disk (boot, upgrade, safe mode, rollback).
  Never set `shell.allow_disk_startup=false`.

### Services

`/blockos/services/<name>.lua` returns
`{ name, description, after, restart, condition, run(ctx) }`. Services run in the kernel's
scheduler, never receive `terminate`, and have `print`/`write`/`printError` redirected to the
log: they must never draw to the terminal. A crash restarts with backoff; 5 crashes in 2
minutes marks the service `failed`. `condition` returning false marks it `n/a`.

### Device rules

- Detect the device type only through `device.kind()` / `device.is_advanced()`.
- Choose colours only through `ui` theme roles; basic devices get a greyscale theme.
- Every screen must work with the keyboard alone; mouse input is optional.
- Lay out from `term.getSize()`; never assume 51x19 (turtles are 39x13).
- One session code path: with the optional `desktop` package every device gets the desktop,
  a point-and-click UI like Windows (taskbar with Start, window buttons and tray; windows
  that move, resize, minimise and maximise, `wm`; desktop icons; right-click menus; toasts;
  Ctrl shortcuts for everything; windows open maximised below 60 columns, i.e. on a
  computer's own screen; tab_app leaves out its header inside a window, `desktop.owns`).
  It draws into one off-screen buffer (no flicker) and only the window in front writes to
  the screen directly. Accessibility: every text pair in the desktop roles has a contrast
  of 4.5:1 or more with CC's palette (greyscale too), no state is shown by colour alone
  (pointer glyphs, `_`, `!`/`*`), the tray and window menu work by keyboard. Wallpapers
  (`wallpaper`), icon pictures (`icons.SPRITES`, 6x6 dots), the large clock and one-dot
  window outlines, shadows and rounded title corners are drawn in dots (`pixels`, a core
  module any screen may use: 2x3 teletext dots per cell, a cached canvas plus an overlay
  that only re-works the rows it touches; `ui.logo` and `ui.meter`, a bar in half-cell
  steps, use it too); text stays CC's font. Without it, advanced devices get a
  nested multishell and basic
  ones a plain shell. Logout drops the whole session, including tabs. A desktop crash falls
  back to the plain session. The desktop is the one place where usability beats "minimal":
  it stays optional, and everything still works from the keyboard on a basic computer.
- Access points: a node with neither storage chests nor a crafter is `access` (a terminal's input/output and a port): its inputs all go through the port into the network, and it is never a home for items. Storage, crafting, or both: a node's kind comes from its chests (storage role = a storage side; machine blocks with logistics-crafter = a crafting side). Four rules for every node: machine contents are never stock; results land in a storage side (own, else a home node through the port, `hub.deposit`); the crafter makes at most `logistics_crafter.MAX_CALLS` peripheral calls per round and reports its `load`; reports carry the kind.
- Turtle services only use read-only turtle functions (never move, dig or select). Two
  exceptions: `turtle-remote` (driving is its purpose, and it only acts on a logged-in domain
  user's request) and `logistics-agent`, the workbench (`logistics_bench`: it selects, sucks
  from the chest above, drops, moves items between its slots and crafts; it never moves or
  digs).

### Wire protocols

| Protocol           | Message                                                        |
|--------------------|----------------------------------------------------------------|
| `blockos`          | rednet's built-in `rednet.host` / `rednet.lookup` hostname records |
| `blockos.announce` | event `announce` `{ hostname, kind, version, services, info, hello? }`, broadcast at boot and every 5 min, **only by computers not in a domain**; a `hello` gets a direct reply |
| `blockos.domain`   | rpc. join, leave, login, validate, logout, validate_computer, host_update (`{ hostname, info?, kind?, version?, problems? }`; problems = `notices.problems()`, raised as alerts by the controller), resolve, list_hosts, service_find/add/del/register/unregister, list_users/groups/computers/services, user_add/del/passwd/enable, group_add/del/addmember/rmmember/set_everyone/set_manager, group_get (any joined computer: role info for modules), computer_role_set/del, computer_assign, list_computer_roles, computer_config (the calling computer's merged roles), computer_remove, profile_get, profile_set `{ apps?, settings? }` (the logged-in user's own roaming profile), route `{ to }` (joined computers: a user's or group's members and the computers they are logged in at; used by the mail server), dc_status. The controller also hosts this protocol under the domain name, so `rednet.lookup("blockos.domain", "home")` finds it. |
| `blockos.manage`   | rpc, served by the `manage` service on every joined computer; domain-admins only. status (version, uptime, user, services, disk, packages, turtle fuel/position, notices), reboot, update (applies roles and updates now, even if someone is logged in), service `{ name, action }`, log `{ lines }`, plan (what applying its roles would change: `computer_config.preview`), shell_open `{ width, height }`. |
| `blockos.manage.shell` | events of a remote shell session (`remote_shell.lua`, `rsh <computer>`): target -> viewer `frame` `{ session, lines = { { y, text, fg, bg } }, x, y, blink }` (changed lines only) and `closed`; viewer -> target `input` `{ session, event }` (keys, chars, paste, mouse, terminate), `ping`, `close`. The session runs a real shell (BlockOS path, as the admin who opened it) in a hidden window; local keyboard input never reaches it; it closes after 60 s without ping. |
| `blockos.mail`     | rpc, served by `mail-server` (domain service record `mail`; mailboxes on disk drives via `diskstore`). send `{ to (user or group), subject?, text }` (a user, or a joined computer for notices), list `{ folder? }` (inbox or sent), unread, read `{ id, folder? }`, delete `{ id, folder? }`; newest 20 per folder. |
| `blockos.mail.notify` | event `new_mail` `{ to, from, unread }`, sent by the mail server to each computer the recipient is logged in at (found with the controller's `route`); `mail-client` checks it came from the mail server, updates the notice, queues the local event `blockos_mail` (from, unread) and plays the user's `blockos.mail.sound` (roaming). |
| `blockos.msg`      | event `message` `{ ... }` (max 200 chars), direct or broadcast chat between computers (`msg` receives, `msg-tools` sends). |
| `blockos.logistics.moves` | event `moves` `{ moves }`, pushed by a hub to computers that called `subscribe_moves` (wall boards; lease 60 s, renewed). |
| `blockos.pkg`      | rpc. index (filtered by the caller's groups), fetch `{ name }` (raw .pkg), publish `{ raw }` (domain-admins). Managing (`pkgserver` from any computer, schemas `pkg_remote.MANAGE_ARGS`): overview (anyone), rule_set `{ name, groups? }`, remove `{ name }`, move `{ name, place }`, storage_set `{ storage }`, label, import `{ from = latest \| tag \| disk, tag? }` (domain-admins in a domain, the server's local admin, open without a domain; never retried). |
| `blockos.logistics` | rpc, served by the hub (the controller; a lone node only to its own terminal). status, alerts, catalog (with per-node counts), watches, nodes, storages (with node), moves `{ since? }` (with a `log` id that changes on restart), find_start, find_finish, request `{ item, count, output?, near? }` (near `{ x, y, z }`: the nearest depot, an output with a position, whose node has enough, else the nearest with some), depots `{ near? }`, recipes, jobs, craft `{ item, count }` (an order without output), order `{ item, count, output?, preview? }` (preview: `{ preview = { make, use, missing, ok } }`, nothing placed), orders, order_status `{ id }` (the chain: rows with depth, state, reason, held; the order's log), order_cancel `{ id }` (the whole chain), order_resume `{ id }` (CraftNet, `craftnet_book`; logistics-users); capabilities (machine slots per node and in total, craftable, single_node, no_machine, no_recipe); library, library_set `{ recipe = { item, makes?, kind, inputs, timeout? } }`, library_del `{ item }`, path_order `{ item, order? }` (the shared recipe library: logistics-admins; nodes fetch it when the `library` version in a claim answer changes); deposit `{ node, items }` (a crafting-only node sends what waits in its port to a home storage node: the one with the most of each item; a crossing that starts and ends in the ports); claim `{ node, ask, free = { [item] = { runs, makes } } }` (a crafting node with free machines asks for work: joined computers; the same `ask` gets the same answer; returns `{ batches = { { tag, item, count } } }` or `{ wait }`); supply `{ node, item, count, target, tag? }` (a node's crafter: joined computers, open without a domain; carried through the ports into the machine `target`; it may take free stock plus what the batch `tag` reserved, never another batch's reservation); inspect `{ storage }` (one inventory's row plus what it holds: items with labels, kinds, total; node op inspect `{ storage }`, read-only), tidy (plain chests into filtered chests on every node, stock to the node with a filtered chest for it; plan returned, moving deferred; node op tidy, crossings with `into_storage`), outputs, watch, unwatch, watch_all, settings, test_sound, set_storage `{ storage, role?, label?, pos?, clear_pos?, forget?, filter?, clear_filter?, hold? }` (filter: item ids or `mod:*` a storage chest takes; hold: a hold chest), forget_node, import_levels `{ node }` (logistics-admins or domain-admins). Open until `domain setup logistics`; a node whose role `logistics-node-<node>` exists is only visible to its members. Items and chests may be named by id, label or part of it; chests also as `node/name`. Found via the domain service record `logistics` / `logistics-<name>`, else rednet name. |
| `blockos.logistics.node` | controller <-> nodes. Node -> controller event `report` `{ node, totals, blocks, moves, sources, poll_seconds, kind }` (kind: storage, combined or crafting, from its chest roles and logistics-crafter) every round (full state). Controller -> node rpc (never retried): request `{ item, count, output? }`, set_storage, find_start, find_finish, export_levels, and for ports port_hold `{ seconds? }`, to_port `{ item, count, port }`, from_port `{ port, item, count, output? }`, push_marker `{ port }` (one item into the port, so the controller can pair it with the main-cable inventory that changed), craft `{ item, count, tag? }` and hold_sync `{ items }` (how many of each held item to keep in its hold chests; sent to nodes whose report says `hold`), craft_cancel `{ item, tag? }` (when logistics-crafter runs there; reports then carry `crafting = { recipes, needs, makes, kinds, jobs, claims, units }`, each job with its CraftNet tag `<demand>.<attempt>`; `claims = true`: the node asks for work and is never pushed; `units` `{ [unit] = { slots, busy } }`). In a domain only joined computers may call a node (computer token). |
| `blockos.remote`   | rpc, served by the `turtle-remote` service on joined turtles. info, act `{ action, slot? }` (domain users; only the actions listed in `turtle_remote.ACTIONS`, plus select). Never retried by the driver, so a lost answer cannot move a turtle twice. look `{ radius? }` (read-only, `turtle_vision`): blocks in front/up/down, and with an Advanced Peripherals Geo Scanner the layers around the turtle as world-axis offsets, plus the heading it worked out; the driver draws it ahead-up (`turtle_view`). follow `{ player, distance? }` / stop (`turtle_follow`: walks after a player using `blockos.players` and GPS, never digs; any act takes over; info carries following, follow_status). |
| `blockos.players` | rpc, served by `player-locator` on a computer with an Advanced Peripherals Player Detector (service record `players`, else rednet name). where `{ name }` -> `{ name, x, y, z, dimension? }`, online. Open (friends only). |
| `blockos.alerts` | served by `alerts-hub` (service record `alerts`, else rednet name). event `alert` `{ source, level (info, warn, error, ok), title, text?, key?, host?, time? }` from any computer (`alerts.raise`, one-way); rpc raise (same args, answered), list (channels without their targets, kinds, active, history), channel_set `{ name, kind, target, min_level?, sources?, resolved? }`, channel_del `{ name }`, test `{ name }` (alerts-admins or domain-admins; open until `domain setup alerts`). Repeats of an active `source/key` at the same level wait 5 min; `ok` resolves one. Channel kinds are `lib/alert_channels/<kind>.lua` (discord, webhook, mail, computer). |
| `blockos.alerts.notify` | event `alert` (same payload), sent by the hub to computers named by a `computer` channel; `alerts watch` shows them, programs use `alerts.parse`. |
| `blockos.logistics.alert` | event `level_alert` `{ server, item, label, count, limit, is_low }`, broadcast by the hub only when an item goes low or recovers (also raised to the alert hub as source `logistics`). |

Logistics declares every hub operation's schema once in `logistics_client.OPS` (by schema name) and who calls it in `logistics_client.AUDIENCE` (player, admin, machine); the node report's crafting part in `logistics_client.CRAFTING_SCHEMA`. The README has the logistics vocabulary and the list of saved files.

**Wire format** (`net/lib/wire.lua`): every message uses one envelope, so nothing is parsed by
hand:

- request `{ v = 1, kind = "request", id, op, args, token?, computer_token? }`
- response `{ v = 1, kind = "response", reply_to, ok, result | error }`
- event `{ v = 1, kind = "event", topic, data }` (one-way: announces, alerts)

Each protocol declares its payload once as a schema (`{ hostname = { type = "string", max = 32 } }`).
Receivers call `wire.parse(message, kind, schema)`, and rpc handlers are wrapped in
`rpc.with_args(schema, fn)`. Unknown fields are ignored, and messages with a newer major version
are dropped. **New protocols must use wire and declare schemas.** Declare each protocol
name, event topic, schema and local event name once, in the module both sides load (e.g.
`domain.MAIL_*`, `logistics_client.REPORT_*`, `manage.PROTOCOL`), and build outgoing events
with a function that checks them against the schema (`domain.mail_event`,
`logistics_client.report_event`); never retype a protocol string.

**rpc** (`net/lib/rpc.lua`): handlers return a result, or `nil, err`. Rednet has no
request/response, so rpc only adds reply matching, timeouts/retries and a server loop that
runs each request in its own coroutine.

**Discovery:** joined computers resolve names and services by asking the controller (one
direct message, answers cached 60s) instead of broadcasting; they still `rednet.host` their
name, which costs nothing unless queried. `rednet.lookup` is only used to find the controller
(and when it moved), and by computers without a domain. Reason (per "reuse rednet"): every
`rednet.lookup` is a broadcast plus a 2-second wait, and rednet has no service records, access
control or last-seen data. Short hostnames contain no "."; it is reserved for the domain
suffix.

Peer liveness uses the local receive time, never the sender's clock.

### Packages and releases

- A `.pkg` is `textutils.serialise({ manifest, files = { [path] = content } })`, compressed with
  `lz.lua` (LZ77-style, byte-oriented, "BLZ1" header; plain packages still decode).
  `index.lua` lists `{ version, depends, optional, exclusive, kind, description, category,
  apps, size, sum }`
  per package (size and sum of the
  compressed file). Installed files are not compressed. The installers need `lz.lua` before
  they can open `core.pkg`, so it ships next to them on install disks and in releases.
- Sources (`pkg.disk_source`, `pkg.github_source`, `pkg_remote.source`) share one interface:
  `describe()`, `index()`, `fetch(name)`.
- Package server (`pkg-server`): stores packages in `<drive>/blockos-repo/` across every mounted
  drive (wired-modem drives included) plus the local disk, the computer first unless
  `blockos.pkg_server.storage = "disks"` (`pkgserver storage disks`: disks first, the service
  moves packages off the computer whenever a disk has room and keeps a `pkg_server` warn notice
  while it cannot; the server claims every blank floppy (no label, no files,
  `diskstore.claim`) and uses only its own disks, labelled `PKG-<names>`);
  `pkgserver` alone is the manager (`pkgserver_manager`, tab_app);
  `pkgserver allow <name> <group...>` restricts a package. Every `pkg`
  command (including `pkg update`, which replaced `update`;
  `update` stays as an alias) uses a package server when one is found: `--server[=name]`, else
  the `blockos.pkg.server` setting, the domain's `pkg` service record, then `rednet.lookup` of
  `blockos.pkg` (the server hosts it, for computers without a domain). In a domain that is
  the only default (`pkg_remote.default_source`: pkg, computer roles, Get apps, dsa's role
  picker): no server is an error, GitHub only on request (`--github` / `--tag`, `g` in Get
  apps). Without a domain, GitHub when no server is found.
- Manifest flags: `optional` (not in the base install), `exclusive` (must run alone),
  `media_only` (path prefixes kept in the package for building disks but not installed),
  `roles` (directory roles for managed mode: `{ { name, default = "everyone" | "installer" |
  "nobody", description } }`, kept in `packages.db` for `roles.lua`), `replaces` (names of
  packages it takes over: installing it removes them, files it shares with them stay),
  `requires` (what it needs before setup, from `requirements.CHECKS`: `disk` makes
  `pkg install` wait for a floppy, `domain` warns; installs by computer roles skip the checks,
  so the service must wait for them itself), `category` (groups it in Get apps: System,
  Admin, Storage, Communication, Security, Turtles, Fun) and `apps` (`{ { command, title,
  description, keep_open? } }`: what the launcher lists once installed; keep_open for
  commands that only print). Both are kept in `packages.db` and the indexes. `setup` (lines `pkg install` prints for a newly installed package, e.g. the command that configures it, then waits for a key before the reboot). Every package
  with something to open declares its apps, so nobody needs to know a command's name.
- **Storage housekeeping:** `blockos status` shows where disk space goes; `blockos cleanup`
  deletes the previous version (no rollback afterwards) and the old log. Boot finishes or
  removes interrupted `.tmp` writes in `/etc/blockos`. The domain controller saves only
  accounts (status reports, sessions and exact last-seen times stay in memory; last-seen *day*
  is saved so stale computers survive restarts), caps reported info at 1KB, refuses changes
  when a save would not fit (logins and lookups keep working), and warns below 20% free.
- **Floppy budget:** core + net (compressed) must fit on one 125KB install disk (the build
  fails otherwise; servers can also raise `floppy_space_limit` in the CC:Tweaked config).
  The build shrinks packaged Lua files (comment-only lines emptied, indentation dropped) without
  changing line numbers, so keep writing fully commented source. `[[ ]]` long strings are not
  allowed in package files (the shrinker would break them).
- **Package versions:** each package's version is the release it last changed in. The release
  build downloads the latest release's `index.lua` and compares each package's content sum
  (`pkg.content_sum`: files and manifest, not the version); unchanged packages keep their
  version, changed ones get the tag. `pkg update` lists and downloads only packages whose
  version differs (`pkg.changes`). The tag names the release as a whole (`index.version`).
- Releases: push a tag `vX.Y.Z` (or `vX.Y.Z-rcN` for a prerelease). CI tests, builds
  (`tools/build.sh`) and publishes `index.lua`, `*.pkg`, `install.lua`, `lz.lua`, `blockos-disk.zip`
  and `blockos-addon-<name>.zip` per optional package. Online installs use
  `releases/latest/download/...`, never `api.github.com` (rate limits are shared per server IP).

## Testing

- Tests run **inside CraftOS-PC** with the real CC APIs, in CI only (no local test scripts):
  `tools/test.sh [advanced|basic|both]` on the Linux runner. CI runs both computer
  types on every push. Headless CraftOS-PC always reports a colour terminal, so the runner
  simulates a basic computer with a terminal whose `isColour()` returns false; always detect
  the device type through `device.is_advanced()` so this stays accurate.
- Specs live in `tests/*_spec.lua` and return `function(t)`; use `t.it`, `t.ok`, `t.eq`,
  `t.fresh_import()` (modules redirected into `/sandbox`) and `t.with_input()` to type into
  prompts.
- CraftOS-PC does not emulate turtles: turtle logic is tested with a stub `turtle` table, and
  real turtle behaviour must be checked in-game.
- Lint with luacheck (`.luacheckrc`); CI runs it.

## Roadmap

- **Done (milestone 2):** rpc layer, domain controller with DNS, package server.
- **Milestone 3 (done):** stock watching (limits, refill targets, redstone/relay lamps, a
  speaker sound, monitor and Create Display Link boards, reactions on other computers), item
  logistics (chest roles, sorting, requests, the network map), managed mode and computer
  roles in the directory, remote admin (`rsh`, dsa).
- **Logistics family** (replaces `storage-monitor`): `logistics` (tools, hub, levels),
  `logistics-node` (one per storage network; its storage modem is closed for rednet via
  `blockos.net.closed_sides`, sources only see it through `logistics_scope`; works alone in
  lone mode), `logistics-controller` (merges nodes, routes requests, levels). Built: the wall
  board (`logistics_wall`), depots (outputs with a position, `near` routing, `logistics_api`
  for programs), ports (`logistics_ports` on the controller: role `port`, paired by a marker
  item, crossing = node A to_port, controller pushItems port to port on the wired main cable,
  node B from_port; pairings in the controller config), crafting (`logistics-crafter` on a
  node: role `machine`, recipes of supply/wait/retrieve steps taught by example or written,
  retries on timeout or listed scrap; the crafter calls its node in-process, the hub asks
  for a craft when a watched item with a recipe is low and carries missing ingredients). CraftNet (distributed crafting) is built in phases: phase 1 has orders and the books (`craftnet_book` in logistics-hub: orders, counted and level demands, held after 3 failures, saved on the controller); phase 2 has batches (several per demand, each a tagged job with reserved ingredients and a lease its node renews by reporting it), claims (`hub.claim`: free machines ask, the logistics-crafter service asks every few seconds), free stock = stock − reserved − held (enforced in `hub.request` and `hub.supply` for every caller, not only players: `hub.free_for`) and the capability map; phase 3 spreads crossings over each node's least busy port, with three controller work runners; phase 4 has chains (each round the controller expands every open demand: what its ingredients lack beyond free stock, its holds and its children becomes child demands with the root order's priority; a child's output is held for its parent; loops and chains deeper than 8 are refused), the preview and the order tree. phase 5 is the workbench (`logistics-agent` on a crafty turtle: a machine to its node, inbox chest above and outbox below; crafts a taught grid pattern whenever the inbox holds a full set); phase 6 has cells (`logistics_cells` in logistics-crafter: machines behind an inbox and an outbox, bulk or kit, learned size, oldest-first credit, stalls; producers with a redstone switch; cell recipes `{ item, makes, cell, inputs, timeout? }` taught by watching one set, with colour families; `logistics cell ...`). phase 7 has the shared library (on the hub, `craftnet-library`: recipes by cell kind that every node with such a cell runs, path orders per item) and the full capability map. the master board (`logistics_master_board`, board style `master`: nodes, levels, CraftNet, alerts) sits beside it; phase 8 has the CraftNet board (`logistics_craftnet_board`, board style `craftnet`: open orders and every machine unit with its `machine-icons` picture) and `BAK-` floppy copies of the books (`craftnet_backup`, opt-in with `blockos.logistics.backup`, restored when the controller starts without them). The ME node (`logistics-me`): `storage_sources/me` (an ME Bridge as one storage block; sources with `crosses = true` move to and from other sources' blocks, `pull` imports from a chest) and `logistics_me`, the `@me` unit in logistics-crafter (recipes from `listCraftableItems`, slots from `getCraftingCPUs`, a batch is one `craftItem`; offers are `bulk`, capped at `MAX_BULK_RUNS`). Later: courier modules.
- **Then:** roaming profiles, mail. More storage sources (e.g. an ME/RS bridge) as packages
  adding `lib/storage_sources/<kind>.lua`.
- **Desktop (usability: see what you can use, what time it is, what is open):** built: the
  `desktop` package (taskbar, Start with search, windows, icons, right-click menus, toasts),
  the `apps` launcher with Get apps (point and click install from the package server), apps
  declared in manifests. Next: a lock screen, a Network app (only the devices on the
  network: name, kind, online, distance and direction with GPS; never what is installed
  where), the inventory in dsa (packages, services, roles per computer, "which computers
  have X"), themes and wallpapers, the pinned icons roaming with the profile.
- **GPS (built):** `gps-host` answers CC's GPS requests from `blockos.gps_host.position` as a service (`gps-host set x y z | auto | clear`), so GPS hosts run BlockOS too.
- **Rednet relay (built):** `relay on` (setting `blockos.net.relay`, service `relay` in net) speaks rednet's repeat protocol between a computer's open modems, so wired-only and wireless-only computers reach each other; opt-in, one or two per network.
- **Later:** uninstall of BlockOS itself, local IPC via custom events, tab completion,
  pocket computer support.

## Git

- Commit messages: one short summary sentence, then short bullet points.
- No Claude attribution in commits or PRs: no `Co-Authored-By`, no session URL, no
  "Generated with" lines.
