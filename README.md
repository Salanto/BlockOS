# BlockOS

A small network operating system for [CC:Tweaked](https://tweaked.cc) computers and turtles.
BlockOS gives every device a login, background services, a package manager, and a name on the
network, so your computers can find and talk to each other by name instead of by ID.

Built for CC:Tweaked 1.115 (SkyFactory 5), on basic and advanced computers and turtles.

## Install

**From a disk (no HTTP needed).** Download `blockos-disk.zip` from the
[latest release](https://github.com/Salanto/BlockOS/releases/latest) and unzip it onto a
floppy. In singleplayer, a floppy's files live in
`saves/<world>/computercraft/disk/<disk id>/`. Put the floppy in a disk drive next to the
computer (or turtle), reboot it, and choose **Install BlockOS**. Remove the disk when it's done.
The install disk fits on a standard 125KB floppy; if a server lowers `floppy_space_limit` in the
CC:Tweaked config, raise it again or use the online install.

**Online.** On the computer, run:

```
wget run https://github.com/Salanto/BlockOS/releases/latest/download/install.lua
```

Either way, the first boot asks you to create an administrator account.

## The desktop

`pkg install desktop` gives every computer a point-and-click desktop, a bit like Windows
(basic computers and turtles too, by keyboard).

- **Taskbar** at the bottom: **Start**, a button for every open window (click to switch,
  click the one in front to minimise, right-click for more; `_` marks a minimised one) and
  the tray: `!` problems, `*` messages (click to read them) and the clock (click to choose
  Minecraft or server time).
- **Start** lists your apps by category; just type to search. All apps, Get apps,
  Notices, Keyboard shortcuts, Log out, Restart and Shut down are at the bottom.
  Right-click an app to put it on the desktop.
- **Windows** have a shadow: drag the title bar to move, drag the shadow's corner to
  resize, double-click the title (or `+`) to maximise, `-` minimises, `x` closes. Ctrl+E
  opens the window menu, whose Move and Size work with the arrow keys. An app that fails
  keeps its window with the error instead of vanishing. On a computer's own screen
  windows open maximised (it is too small to overlap them well; `+` makes one smaller),
  and the tools leave out their own header inside a window; on big monitors they overlap.
- **Drawn in dots**: CC's teletext characters split every cell into 2x3 dots, so the
  desktop has six times the screen's resolution where it matters: the wallpaper (Meadow,
  green hills under a blue sky; `set blockos.desktop.wallpaper plain` for a plain one),
  little pictures for the icons, and one-dot outlines and shadows around windows (`set
  blockos.desktop.big_clock true` adds a large clock at the top right). Icons for your
  pinned apps, their names straight on the wallpaper: double-click opens, right-click to
  remove. Right-click the desktop for a new Terminal, Apps or Get apps.
- **Toasts**: a new notice (mail, an alert, a problem) pops up above the tray; problems
  stay until you dismiss them (click, or Ctrl+N).
- **Readable everywhere**: every text has a contrast of at least 4.5:1, and nothing is
  told by colour alone (a pointer marks the window in front and the menu entry chosen).

**Get apps** shows what the package server offers, grouped by what it is for, with what is
installed (`*`) or has an update (`^`): Enter shows the details (and which services come
along), `i` installs, `u` updates, `d` removes.

| Keys | |
|---|---|
| Ctrl+Space | Start (type to search, Enter opens) |
| Ctrl+Tab | Next window |
| Ctrl+Enter | A new Terminal |
| Ctrl+W / Ctrl+M / Ctrl+Up | Close / minimise / maximise the window in front |
| Ctrl+E | Window menu (Move and Size with the arrow keys, Enter when done) |
| Ctrl+N | Notices and the clock |
| Ctrl+D | Show the desktop (arrows and Enter open an icon) |

The clock shows Minecraft time; `set blockos.desktop.clock real` shows the server's clock
(it can follow you: `profile set blockos.desktop.clock real`). `set blockos.desktop.enabled
false` turns the desktop off on one computer.

## Everyday commands

| Command | What it does |
|---|---|
| `blockos` | Status: version, device, hostname, services |
| `blockos services` | List services and their state (`--all` adds those not for this device) |
| `blockos start\|stop\|restart <service>` | Control a service (admins) |
| `blockos log [lines]` | Show the system log |
| `peers` | Other BlockOS devices on the network |
| `hostname [name]` | Show or change this device's network name |
| `pkg list` / `pkg install <name>` / `pkg remove <name>` | Manage optional packages |
| `pkg update` | Upgrade BlockOS and installed packages (`--check`, `-y`; `update` is a short alias) |
| `useradd`, `userdel`, `passwd` | Manage local accounts |
| `logout` | Log out (closes all tabs) |
| `blockos autologin <user>` | Log a local user in at boot (farms, displays, turtles) |
| `blockos motd <text>` | A message of the day on the login screen |

## Optional packages

The base install only contains what a device needs to join the network. Extra software comes
as optional packages, installed from a release (`pkg install <name>`) or from an add-on disk
(`pkg install <name> --disk`). Packages are split by what a computer needs, so every computer
installs only its part (`pkg list` shows the kind):

| Kind | What it holds | Examples |
|---|---|---|
| protocol | how computers talk to a service, and its client library | `logistics-protocol`, `mail-protocol` |
| library | code several applications share | `logistics-hub` |
| application | what runs on a computer (services) | `logistics-node`, `mail-server`, `turtle-remote` |
| tools | commands and screens people use | `logistics-tools`, `domain-tools`, `mail-tools` |
| bundle | nothing but other packages | `logistics` (tools and boards for a player's computer) |

Protocol and library packages come along by themselves as dependencies. A storage node needs
`logistics-node` and nothing to type into; a player's computer gets `logistics`.

| Family | On the computer that serves it | On players' computers |
|---|---|---|
| Domain | `domain-controller` (alone, with `mail-server` allowed next to it) | `domain` (every joined computer), `domain-tools` for admins (`dsa`, `rsh`, `profile`) |
| Logistics | `logistics-node` (next to chests), `logistics-controller`, `logistics-crafter` | `logistics` (or `logistics-tools` / `logistics-display` alone) |
| Mail | `mail-server` (needs disk drives) | `mail-client` (notices, sound), `mail-tools` (the mail app) |
| Messages | | `msg` (receives), `msg-tools` (the msg command) |
| Turtles | `turtle-remote` on the turtle | `turtle-tools` (the remote command) |
| Players | `player-locator` (next to a Player Detector) | none (turtles ask it) |
| Alerts | `alerts-hub` (one per network; fine on the domain controller) | `alerts-tools` (the alerts command) |
| Packages | `pkg-server`, `pkg-server-tools` | |

## A domain (one login for all computers)

1. On a computer that will do nothing else: `pkg install domain-controller`, then `dcpromo`
   (choose a domain name like `home` and the first domain admin).
2. On every other computer or turtle: `pkg install domain`, then `domain join home` and log in
   with any domain account when asked.
3. Log in with domain accounts from then on. Local accounts still work as `.\name`, for example
   when the controller is down.
4. Manage users, groups, computers and service records with `dsa` (full screen) or the admin
   commands of `domain`: install `domain-tools` on the computers you manage from.

**Managed mode.** Every package works on its own and open. In a domain, packages that have roles
(for example turtle-remote's `turtle-drivers`) stay open until a domain admin runs
`domain setup <package>`; the login screen reminds you. The setup creates the roles with friendly
defaults (everyone may use it, you administer it). Narrow them later in `dsa` (Groups tab: `e`
switches "everyone" on or off) or with `domain group`. A module's admins (e.g. `logistics-admins`)
manage its roles themselves, without a domain admin. `domain setup` lists what is set up.

**Computer roles (install and update from one place).** In `dsa`, Roles tab, `a` adds a role
for a kind of computer, e.g. `farm-display`: type its name, then tick its packages in the list
of what your package server (or the latest release) offers, then tick the computers that get
it. Space ticks, Enter saves. Later, `p` changes its packages, `c` its computers and `s` adds a
setting such as `blockos.autologin farmer`; in the Computers tab `o` ticks one computer's
roles. Every joined
computer installs what its roles list and keeps all its packages up to date from your package
server by itself: within 30 minutes, at boot, or right away with `domain update` on it. Updates
apply when nobody is logged in; otherwise you get a notice and it happens after you log out.

Roles describe what a computer should look like, and the computer works towards it, a bit like
Puppet or Terraform. Normally that only adds and updates packages. Press `k` on a role
(**keep only**, or `domain computer only <role> on`) and its computers also remove packages
none of their roles list, so a temporary app installed by hand is gone at the next update.
BlockOS itself, the `domain` package and whatever the kept packages need always stay. To see
what would happen first, press `i` on a computer in `dsa` (the **Plan** at the bottom: `+`
install, `~` update, `-` remove, `=` setting) or run `domain update --plan` on it.

**Remote admin.** Domain admins manage any joined computer from `dsa` (Computers tab): `i` shows
its health (version, services, disk, turtle fuel and position), `u` updates it now, `b` reboots
it, `s` starts or stops a service, `l` reads its log, and `c` opens a **remote shell**: its
screen on yours, your keys on it, like ssh. `rsh <computer>` does the same from any shell. Hold
Ctrl+T to leave; F12 sends Ctrl+T to the remote computer.

**Roaming profiles.** Your apps and some settings follow you to every joined computer.
`profile app add logistics` opens logistics in its own tab whenever you log in on an advanced
computer (basic ones list your apps on the welcome screen); `profile set
blockos.logistics.server kitchen` makes every terminal you log into use that controller.
`profile` shows yours, `profile keys` which settings can follow you. Profile settings apply
only while you are logged in and never change the computer's own settings.

**Mail.** Install `mail-server` on a computer with disk drives (the domain controller's computer
is fine, it is allowed next to it). `pkg install` waits until a floppy is in a drive; it needs
one of its own (a BlockOS install disk doesn't count). The mail server claims every blank floppy
(no label, no files) and labels it `MAIL-1`, `MAIL-2`, ..., so you can see what is on it; disks
with anything else on them are left alone. Mailboxes live on its disks, never on the computer,
and move to the next disk when one is full. Players install `mail-tools` and `mail-client`. `mail`
opens the mail app: folders (Inbox, Sent) on the left, the messages at the top, the selected one
below (on pocket computers one screen after the other); `n` writes, `r` answers, `d` deletes.
`mail send bob the iron farm is jammed` still works from scripts, and `mail send miners ...`
reaches every member of a group. The server keeps the newest 20 messages per folder.

New mail arrives at once on the computer you are logged into, with a sound from an attached
speaker: a "ding dong" by default. Pick your own with `profile set blockos.mail.sound
file:/sounds/mail.dfpwm` (any clip converted to DFPWM, like music), `note:<instrument>`,
`sound:<minecraft sound>` or `off`; it follows you to every computer. Your own scripts can
react too: the `blockos_mail` event carries the sender and how many messages are unread.

## Alerts (Discord, mail, other computers)

Anything that needs attention (an item running low, a reactor too hot, a farm jammed) is raised
as an alert, and one **alert hub** decides who hears about it. Install `alerts-hub` on one
computer (the domain controller's computer is fine) and `alerts-tools` where you manage it.
Then add channels:

```
alerts add discord discord https://discord.com/api/webhooks/123/abc --level=warn
alerts add miners mail miners --source=logistics
alerts add wall computer wall --level=info
alerts test discord
```

Kinds: `discord` (a webhook URL from the Discord channel's Integrations settings), `webhook`
(any URL; each alert is POSTed as JSON), `mail` (a user or group; needs a mail server) and
`computer` (a hostname, `#id` or `everyone`; `alerts watch` there shows them, e.g. on a monitor
with `monitor top alerts watch`). Each channel takes alerts from `--level` up (default `warn`),
only from the `--source`s you name, and says when a problem is over unless `--no-resolved`.
`alerts` lists what is active and what happened lately, `alerts channels` how delivery goes.
Discord and webhooks need HTTP, which CC:Tweaked allows by default.

What reaches the hub by itself:

- **Every joined computer's problems**, through the domain controller: a service that keeps
  crashing, a mail server without a floppy, a player locator without its detector, a logistics
  node that reports too much, the controller's own disk filling up. When it is fixed, the
  channels hear that too (unless `--no-resolved`).
- **Computers that stop reporting** (info level: often just an unloaded chunk, so only channels
  with `--level=info` hear of it).
- **Logistics**: items going low and recovering, storage nodes that stop reporting, failed
  crafting jobs (source `logistics`).

Computer problems have source `system`, so `--source=system` or `--source=logistics` splits
them between channels. Your own scripts raise alerts with
`alerts send --level=error --source=reactor --key=heat Reactor too hot` (and
`--level=ok ... Reactor cool` when it is over), or from Lua:

```lua
import("alerts").raise({ source = "reactor", key = "heat", level = "error",
  title = "Reactor too hot", text = "1840 C" })
```

Raise as often as you like: while a problem is active, the same alert is sent again at most
every 5 minutes. In a domain, `domain setup alerts` limits who may change channels to
`alerts-admins`.

## A package server

`pkg install pkg-server pkg-server-tools`, then `pkgserver import --latest`. Packages are kept
on the computer itself until it is full, then on the floppies of attached disk drives (add as
many as you like with wired modems). `pkgserver storage disks` turns that around: disks first,
the computer only when every disk is full; packages on the computer move to a disk as soon as
one has room (for example a new floppy), and a warning shows while they cannot.
It registers itself in the domain,
so other computers install and update from it right away: `pkg` uses a package server when it
finds one (setting, domain record or the network). In a domain that is the only place packages
come from (computer roles and Get apps too): GitHub only on request (`pkg ... --github`, `g`
in Get apps). Without a domain, `pkg` uses GitHub when it finds no server.
`pkgserver allow <name> <group>` limits a package to a group.

`pkgserver` on its own opens the manager (full screen, like `dsa`): a Packages tab (import,
limit to groups by ticking them, move to another disk, remove) and a Disks tab (each disk with
its drive, free space and packages; switch between disks first and computer first). The package
server claims every blank floppy (no label, no files) and labels its disks with what is on them
(`PKG-core, net +3`), so hovering the item in-game tells you; disks with anything else on them
are never used. `pkgserver disks` prints the same
per disk.

`pkg-server-tools` works from any computer: `pkgserver` manages the package server `pkg` uses
(or `--server <name>`), and on the server itself it works directly. Installing the tools
never turns a computer into a package server; only `pkg install pkg-server` does. In a domain
only domain admins may change the server; without one anyone may.

## Logistics

Know what you have and where, get items delivered, and know when you are running out, with
lamps, a sound and a board. The packages:

- **logistics-node**, on the computer next to a group of chests (attach as many as you like
  with wired modems; Create Item Vaults work too). It counts them, sorts input chests into
  storage and delivers requested items. Nothing to set up: the wired modem that sees chests
  becomes the node's storage network (closed for rednet, so it never mixes with the main
  network); its other modem talks to the controller.
- **logistics-controller**, on a computer of its own: merges every node into one catalog,
  routes requests to the node that can deliver, and runs the levels (limits and alarms).
- **logistics-crafter**, on a node next to its machines: crafts by following recipes.
- **logistics** for players' computers: a bundle of `logistics-tools` (the `logistics`
  command) and `logistics-display` (boards, lamps, sound, notices). Either works alone.

**Start small:** a single node works alone. Run `logistics` on it and everything works there
(catalog, requests, levels, map). When you add a controller later, the node finds it and
reports to it, and `logistics levels import <node>` on the controller moves the node's limits
over. Many small nodes count faster than one big one (every chest read costs a game tick).

Run `logistics` (from any computer once there is a controller):

- **Overview:** counts against limits.
- **Catalog:** every item; `g` gets some, `w` watches it (a limit), `W` watches everything.
- **Alarms:** redstone outputs per item, plus the alarm sound.
- **Alerts:** recent changes.
- **Storage:** every chest with its node and role (see below).
- **Nodes:** each node, how many chests and items it has, and when it last reported.

Alarms:

- **Lamps:** on the controller, or on Redstone Relays on its wired network. Feed a Create
  Redstone Link to light lamps wirelessly.
- **Speaker:** plays a note, any Minecraft sound, or a `.dfpwm` recording (an "ALERT!" voice
  clip works). Set it with `logistics sound ...`.
- **Board:** `logistics board <monitor or Display Link>`, on any computer. A big monitor (about
  5x3 blocks) shows the **wall**: the controller on the left, every node stacked on the right
  with its chests coloured by how full they are, items flying along the rows as they move,
  and low items, alerts and recent moves under the controller. Nodes that can reach GPS
  hosts are grouped by height. Smaller monitors and Display Links show the list of levels
  (`logistics board <name> list` forces it).

**Run a farm until it is refilled:** give an item a refill target (Overview tab, `f`), for
example "low below 200, refill to 1000". An alarm output for that item then stays on until
the target is reached, so it can drive the farm directly. To drive a farm next to *another*
computer, add a reaction there: `logistics react add iron computer back`. Reactions follow the
real levels, so a missed alert (an unloaded chunk) never leaves the farm running.

**Item variants.** Items with NBT (enchanted books, potions, damaged tools, filled fluid
cells) are told apart: the Catalog lists each variant ("Enchanted Book (Mending)") when
there is more than one, under the plain item that counts them all. Watching or
requesting the plain item means any variant; a variant's row means exactly that one. A
taught recipe remembers the exact variant it saw go into the machine.

**Machine pictures.** Machines get a small picture that moves while they work, for boards and
the logistics screens (CraftNet). The pictures come one package per mod, so a computer only
installs the mods it shows: `machine-icons` (the library, vanilla machines and a gear for
anything unknown) plus `machine-icons-create`, `-thermal`, `-ie`, `-enderio`, `-ae2`,
`-foregoing`, `-botania`, `-mystical`, `-exnihilo`, `-draconic`, `-ars`, `-hostilenet`,
`-cyclic` or `-silentgear`. A machine's picture is found by its cell kind or by the block
it is (`thermal:machine_pulverizer`). The drawings are made by `tools/machine_icons.py`.

**Chest roles.** Every chest has a role, set in the **Storage** tab (or
`logistics storage role <chest> <role>`):

- **storage** (the default for chests, barrels, drawers, vaults and crates): counted, and where
  items are sorted into and taken from.
- **input**: a dump chest, emptied into storage automatically (next to the same item first).
- **output**: where requested items arrive: `g` in the Catalog tab, or
  `logistics request iron 64 [output]` from any computer.
- **ignore** (the default for everything else: furnaces, machines, trash cans): never counted
  or touched, so sorting never fills a machine by accident.
- **port**: how items cross between nodes (see below).
- **machine**: a crafting machine's block (see Crafting); never counted or sorted into.
- **recycle**: the input of a recycling setup (Create crushing wheels, a mill...): scrap from
  failed crafts goes here instead of into storage.

Give chests labels with `l`. To find out which chest is which, press `f` and drop any item into
it (sorting pauses meanwhile). A chest whose modem was re-placed gets a new name; its old entry
shows as **missing**, and `d` forgets it. Two nodes may both have a `minecraft:chest_0`: name
it as `node/chest` then.

**Ports: items between nodes.** Run one wired cable, the main cable, from the controller past
every node. Next to each node, put a chest with two modems: one on the node's storage cable,
one on the main cable, both switched on (red). Give it the **port** role (`t` in the Storage
tab). The controller pairs it by itself: the node drops one item in, and the controller sees
which chest on its cable changed (the Storage tab shows "pairing", then "paired"). From then
on a request for an output on node B takes what B lacks from the node that has the most:
node A fills its port, the controller moves the items to B's port over the main cable, and B
puts them into the output. Anything left in a port goes back into storage on the next
round.

**Depots.** Give an output chest a position and it becomes a depot: `p` in the Storage tab,
or `logistics storage pos <chest> here` from a pocket computer standing next to it (GPS), or
`x y z`. `logistics request coal 16 here` then delivers to the nearest depot that has enough,
and `logistics depots` lists them by distance. Programs do the same with `logistics_api`,
e.g. a mining turtle that refuels on its way:

```lua
local logistics_api = import("logistics_api")
local result, err = logistics_api.request("minecraft:coal", 16, { here = true })
-- result.pos is where the depot is, result.moved how many are waiting there
```

**Crafting.** `pkg install logistics-crafter` on a node next to its machines (a Create mixer's
basin, a press's depot, a deployer's chest...), and give those blocks the **machine** role.
Then teach a recipe by doing it once: `logistics craft teach create:brass_ingot`, put the
ingredients into the machines yourself, and press Enter once the result is there. The node
saves what went where and how long it took (adjust with `logistics craft show/step/set`, or
write a recipe by hand with `logistics craft new`). For Create's sequenced assembly, list the
scrap item (`logistics craft set <item> scrap create:...`): a run that ends in scrap empties
the machines and starts over, up to the recipe's retries. The scrap goes to a **recycle**
chest when the node has one (scrap already in storage follows within half a minute); point the
recycler's output at an input chest and what it recovers is sorted back into storage, ready
for the next run.

Jobs run side by side as long as they use different machines; two recipes for the same
basin take turns. Built three mixers? Make them a group, `logistics craft group mixers basin_1
basin_2 basin_3`, and point the recipe at it (`logistics craft set create:brass_ingot machine
basin_1 @mixers`): every run takes a free mixer, so three batches go at once. A station of
several blocks (a depot and its output chest) is written `depot_1,out_1`, and the recipe uses
`@presses:1` and `@presses:2`. A supply step can name a slot, e.g. a furnace's fuel slot.

Watched items keep themselves stocked: when one drops below its limit and a node has a recipe,
that node crafts it up to the refill target. Ingredients come from the node's own storage
first; missing ones are brought from other nodes through the ports, straight into the machine.
The crafter talks to its node on the same computer, so watching the machines adds no network
traffic. `logistics craft` (or the Crafting tab) shows what can be crafted and the jobs;
`logistics craft brass 16` orders some by hand.

**Orders (CraftNet).** Every craft is an order, kept on the controller in
`/etc/blockos/craftnet-book`, so a restart loses none. `logistics order brass 16 depot`
orders 16 brass and delivers them to the chest `depot` once made; `logistics orders` lists
orders and refills with how far they are and why one waits ("waiting for ingredients", "no
node has a recipe"). Refills of watched items are one entry per item that follows the real
level, so taking items by hand never makes them stack up. A job that fails three times in a
row is **held** (one alert, nothing more is tried) until `logistics order resume <id>`;
`logistics order cancel <id>` stops an order and empties its machines into storage. Programs
place orders like players do (the `order` operation).

Crafting nodes ask for work themselves: whenever machines are free, a node asks the
controller and gets batches of the most urgent orders it can start (player orders before
refills), at most 16 runs each, so one big order spreads over every free machine on every
node. Each batch reserves its ingredients, and requests can't take reserved items. A node
that goes quiet gives its batches back after two minutes. `logistics capabilities` shows the
crafting machines per node (each machine group and machine block, how many are busy) and
the totals for the network.

**Chains.** Order pistons when there are no planks, and the planks get made first: every
couple of seconds the controller checks each order's ingredients against stock, and orders
whatever is short from the nodes that can make it (only what stock, earlier batches and
items held for it don't cover). What a step makes is held for the step that needs it, so a
refill or another order can't take it in between. `logistics order` first shows what an
order would make, use and lack, then asks (`--yes` skips that); `logistics order show <id>`
shows the whole chain, why each part waits ("needs 4 cobblestone (nothing makes it)") and
the order's log. A recipe that needs its own result, or a chain deeper than 8 steps, is
refused instead of looping.

**Workbench (crafting-table recipes).** A crafty turtle crafts grid recipes for its node:
`pkg install logistics-agent` on the turtle, put a chest above it (inbox) and one below
(outbox), wire both to the node's storage cable and give them the **machine** role. Lay one
set of a recipe out on the turtle's 3x3 grid (slots 1-3, 5-7, 9-11) and run `bench teach`:
it crafts once and keeps the pattern. Then teach the node the recipe by example as usual
(`logistics craft teach minecraft:piston`, putting the ingredients into the inbox). From then
on the turtle crafts whenever the inbox holds a full set, and CraftNet uses it like any
other machine. `bench list` shows its patterns.

**Cells: any machine, any build.** A cell is whatever sits between two chests on a crafting
node: a row of furnaces behind a funnel, Create mixers fed by belts, your own sand-and-dye
line. BlockOS fills the inbox and empties the outbox; the mod's own transport does the rest,
so the machines need no modems. Give both chests the **machine** role, then:

- `logistics cell add smelt-1 @smelt in=chest_3 out=chest_4` (add `kit` when a run needs
  several different inputs at once, like a mixer: those runs are fed as whole sets, one
  recipe at a time; `max=8` caps how many runs it takes at once).
- `logistics cell teach smelt-1`: put one set into the inbox and press Enter; it watches
  what comes out and saves the recipe. Teach `red_dye` into `red_concrete` once and it
  offers the same recipe for the other 15 colours.
- `logistics cell producer cobble-gen out=chest_9 switch=back` and `logistics cell makes
  cobble-gen minecraft:cobblestone`: a build that makes things from nothing, switched on by
  redstone (a side, or `redstone_relay_0:top`) only while something is wanted.
- `logistics cell list` shows each cell and how busy it is; `logistics cell scan` lists
  machine blocks no cell uses yet, with their block type.

A cell learns how many runs it takes at once: it starts at one and grows while it keeps up,
so a furnace added behind the funnel adds speed without typing anything. What comes out is
credited to the oldest run waiting for it; byproducts just go to storage. A cell that gives
nothing for twice its usual time is stuck; after three times its runs fail (an alert) and
the inbox is emptied into storage.

**Setting up machines: `logistics machines scan`.** Place the machines, connect them to the
node's storage cable and run `logistics machines scan` on the crafting node. It finds every
machine block (inventories that are not containers, which the node otherwise leaves alone),
groups the same ones (five furnaces become `@furnaces` with five stations) and, for what you
tick, gives them the machine role. Run it again after placing more: new machines join their
group. Blocks you set to `ignore` yourself stay ignored. It cannot see recipes (teach one, or
use the library) or cells. For furnaces, blast furnaces and smokers it knows the slots, so a
taught recipe puts fuel in the fuel slot and the rest in the input slot.

**Terminals nobody logs into (domain autologin).** A domain admin can let a computer log one
domain user in by itself at boot: `domain computer autologin <computer> <user>` (or `a` in
`dsa`'s Computers tab). The computer asks the controller with its own computer token; no
password is stored anywhere, the session renews itself, and `domain computer autologin
<computer> off`, disabling the user or removing the computer stops it at once. Local accounts
still work the old way (`blockos autologin <user>`).

**Kiosk mode.** `blockos kiosk logistics` (or the setting `blockos.kiosk` in a computer role)
makes the automatic login run only that app, full screen, started again whenever it exits.
Hold Ctrl+T to get to the login screen: whoever logs in by hand gets the normal shell, and
after a minute without input the computer goes back to its kiosk. Combined with a domain
autologin this is a terminal anyone can walk up to. `blockos kiosk off` ends it.

**Access points (a terminal's chests).** A computer far from storage, with an input and an
output chest next to it: install `logistics-node` there and put the two chests and a port
on its own chest cable; the port's second modem goes on logi01's main cable. With no storage
chests it is an access point: whatever goes into its input is sent through its port into the
network (filtered chests first), and items requested to its output cross to it through the
ports. Add `logistics-tools` to use it as a terminal too.

**Storage, crafting, or both.** A node is whatever its chests make it: storage chests make
a storage node, machines with `logistics-crafter` a crafting node, both a combined node (most
machine rooms: machines are fed from the node's own stock with one direct push).
`logistics machines` shows each node's kind. A crafting-only node (machines and a port,
no storage) gets every ingredient through its port and sends results, leftovers and scrap to
the storage node that already holds the most of them; whatever waits in its port is sent
again every 30 seconds. Items in machines never count as stock. Crafting makes at most 32
item moves per round, so a busy machine room never slows a node's sorting; when crafting
uses most of a node's rounds, `logistics machines` suggests moving those machines to a
crafting-only node.

**The recipe library.** A recipe taught in a cell can be shared: `logistics library add
minecraft:iron_ingot from smelt-1` (on that node) puts it in the controller's library under
the cell's kind, and from then on every node with a `@smelt` cell can make iron ingots, no
teaching needed. A second smelting cell anywhere doubles smelting without new recipes.
`logistics library` lists the library; `logistics library prefer minecraft:iron_ingot
@crush @smelt` says which kind to use first when several nodes can make an item.
`logistics capabilities` also says how many items the network can make, which kinds exist on
only one node (losing it stops that work), which library recipes have no machine yet, and
which cells no recipe uses.

**The short commands.** `logistics get <item> [count] [output | here]` is the one way to
get items: what is in stock is delivered now, and what is missing is made after it shows
what that takes and you say yes (`--yes` or `-y` skips the question). `logistics chests`
lists every chest and `logistics chest <chest>` shows one (add `role`, `label`, `pos`,
`filter` or `hold` to change it). `logistics machines` shows every node's machines and, on a
crafting node, its groups; `machines scan` sets new ones up. `logistics recipes` and
`logistics recipe <item> [teach | new | edit | remove]` handle this node's recipes; `edit`
changes one line at a time. Settings live under `logistics set sound | backup | name |
react`. The old words (`request`, `storage`, `capabilities`, `craft teach`, `rename`, ...)
still work for one release and print their new spelling. Everywhere, `remove` drops
something (`del` and `forget` still work).

**Searching.** In the full-screen `logistics` tool, `/` opens a search bar on the Catalog,
Overview, Storage, Nodes and Crafting tabs: type part of a name or item id and the list
filters as you type (every word must match), Enter keeps the filter so the tab's keys work
on what is left, Backspace clears it. The same `/` search works in `dsa` (users, groups, computers, roles, DNS), the `pkgserver` manager and the apps launcher. In the Catalog, `g` works like `logistics get`: what
is in stock comes now, the rest is made after a yes.

**Taking a node off the network.** On the node: `pkg remove logistics-node` (and
`logistics-crafter` if it crafts), or `logistics node alone` to keep it running on its own.
Then on any computer: `logistics node forget <node>`. Forgetting a node whose computer
still runs logistics-node does nothing lasting: its next report brings it back.

**What moved where.** `logistics moves [text]` lists recent moves, newest first: when, how
many of what, on which node from which chest to which, and why (sorted from an input, out of
a hold chest, into its filtered chest, delivered, crossed from another node...). The
full-screen tool has the same list as its Moves tab; `/ pink` finds every move of pink dye.
The controller keeps the last 200 moves since it started.

**Identifying inventories.** Find a chest (Storage tab, `f`: drop any item into it) or press
Enter on any row of the Storage tab and its card opens: what it holds (the biggest first),
its role, rules and fill. From there: label it after what is inside (it suggests the main
item, or "create items" when everything is from one mod), set its role, tick its filter
from the items inside (or a whole mod), or make it a hold chest. `logistics chest <chest>`
prints the same contents.

**Wired and wireless together (`relay`).** Rednet messages stay on the modem network they
were sent on: a computer only on cable cannot reach one with only an ender modem. Run
`relay on` on one computer that has both kinds (the domain controller is a good choice) and
it passes messages between them: rednet's own repeat protocol, the same as CC's `repeat`
program. `relay` shows whether it relays and how much. One or two relays are enough. When
`dsa` gets no answer from a computer, this is the usual cause.

**GPS (`gps-host`).** Positions come from CC's GPS: four host computers with wireless or
ender modems, not all at the same height. Install `gps-host` on each (`pkg install
gps-host`, which ends by showing the command below) and give it that computer's own coordinates: look at the computer, read
"Targeted Block" in F3, then `gps-host set <x> <y> <z>` (a fifth host and later can use
`gps-host set auto`). The host answers GPS requests as a service, so it keeps running BlockOS
like any other computer; until it has a position and a wireless modem it shows a notice.
`gps-host` alone shows its position and how many requests it answered; `gps locate` on any
computer tests the cluster. Keep the hosts in a loaded chunk.
Every host checks itself every 10 minutes: it sends one GPS request itself, and for every
other host that answers, the distance its modem measured must match the distance between the
two settings. When one does not, it warns (a notice, and an alert in a domain) and names the
host that is off, so a moved host or a typo is caught before it makes every reading wrong.
One other host in range is enough to check.

**Computers without a wireless modem.** GPS needs a wireless or ender modem on the device
itself. A placed computer (not a turtle or pocket) keeps its position once it has had a GPS
fix: put a modem on for a few seconds (it saves the position at once, also at boot) and take
it off again. `position` shows where it is and how it knows, `position save` asks GPS now,
`position set <x> <y> <z>` gives it by hand. Turtles and pocket computers move, so they always
need their own wireless modem. When hosts disagree, `gps-host check` on one of them lists every
answer it hears: where each host says it is, the distance the modem measured and the
distance it should be; a single row off points at that host, every row off at this one.

**Double chests.** A double chest with a modem on each half shows up as two inventories
holding the same slots. The node finds such pairs (same size, same contents), checks once
by moving one item and putting it back, and from then on counts, sorts into and takes from
the first half only; the Storage tab shows the other as "half of ...". One modem per
double chest is still enough.

**Chest filters and hold chests.** `logistics chest <chest> filter <item...>` limits a
storage chest to some items (`mod:*` takes a whole mod): sorting puts those items there
first and nothing else goes in; `chest <chest> filter clear` lifts it. `logistics chest
<chest> hold on` makes a hold chest: sorting never fills it, the controller keeps there what
CraftNet holds for orders (made items waiting for the order or the parent recipe that needs
them), and BlockOS takes from it last. Put hold chests outside AE2, so ME crafting and
terminals cannot use held items.

Filtered chests win across the whole network: an item dropped into any node's input goes
to a node with a filtered chest for it (through the ports, so they must be paired), unless
the node it came in on has one itself. Without a filtered chest anywhere it stays on its
own node, as before. For what is already stored, `logistics tidy` moves it: every node
puts what its plain chests hold into its filtered chests, and stock a node has no filtered
chest for goes to the node that has one (through the ports). It prints what it will move
and works in the background; items held for crafting orders stay where they are.

**The ME system (`logistics-me`).** Install `logistics-me` on a node whose storage
network has an Advanced Peripherals ME Bridge: the whole ME system becomes one storage block
(its items count, requests take from it, inputs are sorted into it), and it crafts for
CraftNet as the unit `@me`: whatever AE2 can craft is offered, one batch is one crafting job
on a free crafting CPU, and it is done when AE2 stops crafting and the items came in. AE2
uses its own stock for ingredients, so CraftNet reserves nothing for it; keep held items in
hold chests outside the ME system. AE2 cannot be told to cancel a job: a cancelled batch is
only no longer followed.

**The master board.** `logistics board <monitor> master` shows the whole network on one
screen: every node with its kind and crafting load, the watched levels (low ones first),
CraftNet's open orders with every unit kind's busy/slots (`@me` included) and the latest
alerts. Side by side on a wide monitor, stacked on a narrow one.

**Words.** A *node* is a computer with its own storage cable. A *chest role* says what a
block is for (storage, input, output, port, machine, recycle, ignore); a *machine block* is
one with the machine role. A *unit* takes runs: a station, a cell, a producer (a workbench
turtle and the ME system are cells too). A *station group* is interchangeable stations on
one node (`@mixers`, also written `@craft-a/mixers`); a *kind* is units that run the same
recipes across the network (`@smelt`); a *pool* is a kind's figures (slots, busy, free),
never configured. An *order* makes *demands*; a node works on a demand in *batches*. A
*hold* keeps made items for the demand that needs them; a *reservation* keeps a batch's
ingredients for it.

**What is kept where** (all in `/etc/blockos`):

| Computer | Files |
|---|---|
| controller | `logistics-controller` (levels, ports), `logistics-nodes` (node snapshot), `craftnet-book` (orders), `craftnet-library` (shared recipes); copies on `BAK-` floppies with `logistics backup on` |
| every node | `logistics-node` (chest roles and labels), `logistics-levels` (only alone) |
| crafting side | `logistics-recipes`, `logistics-machine-groups`, `logistics-cells` |
| workbench turtle | `bench-recipes` |

**The CraftNet board.** `logistics board <monitor> craftnet` shows the open orders (how far,
and why one waits) and every crafting machine of every node as a picture that moves while it
works, with how many of its slots are busy; an offline node's machines turn grey. Install
`machine-icons` (and `machine-icons-<mod>` for your mods) on that computer for the
pictures; without them the board shows the same as text.

**Backups.** `logistics backup on` on the controller copies the crafting orders, the recipe
library and the controller's config onto floppies every five minutes: put a blank floppy in
a disk drive there and it is claimed as `BAK-1` (only blank ones are ever touched). A
controller that starts without its books, say on a new computer, takes the newest copy.

`logistics map` (or `m` in the Storage tab) shows a node as a map: inputs and outputs on the
left, storage on the right with fill bars, and items flying along the lines as they are sorted
or requested; Tab shows the next node. Advanced computers get colours and mouse clicks; basic
ones a plain text map. Select a chest (arrows and Enter, or a click) to label it, change its
role or get items into an output.

**Who may do what.** Open to everyone, like every module, until a domain admin runs
`domain setup logistics`: then `logistics-users` may look and request (everyone by default)
and `logistics-admins` may change levels, alarms and chest roles. To keep one node to some
players (Alice's magic storage), `logistics node private <node>` creates the role
`logistics-node-<node>`; take `everyone` off it and add its members, and nobody else sees that
node's items.

**Coming from storage-monitor:** `pkg install logistics-node` on the old stock computer
replaces it. On its first start it takes over the chest roles and labels and keeps the old
limits and alarms running on the node itself. On other computers, `pkg install logistics` (and
`pkg remove storage-monitor`); settings like `blockos.stock.board` move to
`blockos.logistics.*` by themselves.

## Driving turtles

`pkg install turtle-remote` on the turtle and `pkg install turtle-tools` where you drive from,
then `remote <turtle>` (`remote list` shows them). `w`/`s` move, `a`/`d` turn, space and `c`
go up and down, `f`/`r`/`v` dig, `e`/`t`/`g` place.

**The map.** Next to the inventory you see what the turtle sees, from above and turned with
it, so ahead is always up: `#` walls, `.` floor you can stand on, `~` water (red: lava), `&`
trees and plants, `C` chests, `@` machines, and the arrow is the turtle. Every turtle knows
what is directly in front, above and below. Make it a **Geoscanning Turtle** (Advanced
Peripherals' Geo Scanner on a turtle) and the map fills in 8 blocks around it. `z`/`x`
show the level below or above, `l` looks again, `m` switches between map and inventory on
small screens. The turtle works out which way it faces from GPS after the first step, or by
comparing the block in front with the scan; until then the map points north and shows `?`.

**Follow a player.** Press `p` and type a name: the turtle walks after that player and stays
about 3 blocks away. It never digs; it goes around or climbs over what is in the way. Any move
key takes over again, `p` stops it. It stops by itself when stuck, low on fuel, when the
player is more than 128 blocks away or out of sight for half a minute. It needs GPS hosts and
one **player locator** somewhere: a computer with an Advanced Peripherals Player Detector next
to it and `pkg install player-locator` (one is enough for the whole world).

## Music

`pkg install music`, then `music <song.dfpwm> [volume]` plays a song on every attached speaker
(a link to a `.dfpwm` file works too). `+`/`-` change the volume, `q` stops. Convert songs to
DFPWM with an online converter (e.g. music.madefor.cc) before copying them over.

## Upgrading from 0.4

0.5 splits packages by what a computer needs (see Optional packages). `pkg update` updates
everything you have and brings new dependencies along, but the parts that became optional
packages of their own are only installed when you ask for them:

- Computers you manage the domain from: `pkg install domain-tools` (`dsa`, `rsh`, `profile`,
  `domain setup`).
- Mail now has its own server: `pkg install mail-server` on a computer with disk drives (the
  domain controller's computer is fine). Players: `pkg install mail-client mail-tools`. Old
  mailboxes on the controller are not carried over.
- Instant messages: `pkg install msg` to receive them, `msg-tools` for the `msg` command.
- Turtle drivers: `turtle-tools` replaces `turtle-driver`; `logistics-crafter` replaces
  `logistics-crafting` (both by themselves on update).

A computer role in `dsa` that lists the new packages installs them everywhere at once.

**Domain controllers from 0.4 or older** still have the `domain` package (it came along as a
dependency then), and `pkg update` there stops with "domain-controller must run alone on its
computer, but domain is also installed". Upgrade it once with

```
pkg install domain-controller --force
```

which updates everything like `pkg update` does (the `pkg update` of 0.6 and older ignores
`--force`). Newer versions allow `domain` and `domain-tools` next to the controller, so later
updates need nothing special. Install `domain-tools` there for `dsa`, which 0.4 had in `domain`.

## Recovery

If BlockOS keeps failing to start, it rolls back to the previous version by itself. You can
also put the install disk in and reboot: the menu offers **Boot**, **Upgrade/Reinstall**,
**Safe mode** (a plain CraftOS shell) and **Roll back**. Every release has the install disk as
`blockos-disk.zip`.

## Development

See [CLAUDE.md](CLAUDE.md) for the architecture, code style and conventions. Tests run in CI
inside the [CraftOS-PC](https://www.craftos-pc.cc) emulator (`tools/test.sh`). Pushing a `v*` tag
builds and publishes a release.
