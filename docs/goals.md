# BlockOS goals (draft, 2026-12-04)

## Purpose

BlockOS is a purpose-built OS for CC:Tweaked computers on our server. It makes running
storage, and later crafting, ourselves fun. Mods like AE2 make these too easy, so BlockOS is
the way we run them; BlockOS talks to AE2 and similar systems for convenience, it does not
lean on them as its backbone.

## First version

1. **Login.** Domain accounts, sessions, admins and users. One domain: our server is the only
   use case, there is no standalone mode.
2. **Storage.** Know what we have and where, get items delivered, keep things sorted, see
   when something runs low.
3. **Alerts to Discord** (and to boards and pockets in-game).
4. **Package server.** Computers install and update from it, never from GitHub on their own
   (GitHub limits unauthenticated downloads per server IP).
5. **Computer management.** Define computer roles easily ("storage room", "board",
   "terminal"); a computer given a role sets itself up and stays up to date.
6. **GPS.** Positions of computers, chests and outputs, so "deliver near me" works.

Crafting comes after storage has been played in-game; storage is not shaped around it now.

## Core concepts

- **The server.** One BlockOS server computer runs login, computer roles, names, alerts and
  the package store (disk drives attached). Everything else is a client of it.
- **Computers** join the domain once and get their roles from the server.
- **Storage rooms.** A room is a group of storage that one room computer reads. A room can
  hold any mix of storage systems: chests, barrels, Colossal Chests, Sophisticated Storage
  and Create vaults first; AE2 later (we have no AE2 controller yet, and it needs Advanced
  Peripherals' ME Bridge). Every system looks the same to the rest of BlockOS: it lists
  items, takes items, gives items. A Sophisticated Storage Controller shows up in CC as one
  inventory over all its linked storage (confirmed in-game), so a whole Sophisticated room
  needs a single modem.
- **Sort.** A sort command packs storage for space: merges partial stacks, frees slots,
  and puts items back where they belong.
- **One network of rooms.** Players see one catalogue over every room. Each room may sit on
  its own cable (a subnet: fast to read, simple to build). Items cross between two cables
  through an **exchange**: one chest with a modem on each cable (CC can only push between
  inventories on the same cable network, so something must touch both). An exchange is set
  up in one guided step (link two rooms, drop any item into the chest between them), never
  paired in the background, and shows what crossed.
- **Routing.** Rooms and exchanges form a map; BlockOS finds the route by itself (fewest
  pushes). Each hop is one push by the computer that sees both chests, started at once
  over the network. A **main route** (a cable with no storage, an exchange to each room it
  touches) is optional: to the router it is a room like any other, weighted so it is
  preferred when it is there. A failing hop (full, missing, offline) is routed around and
  reported, never left with items sitting in it.
- **Links** connect rooms that share no cable at all: something that carries items by
  itself, set up once as "in here, out there". Links come later: first, items only move
  over cables (within a room, and through exchanges between rooms). Candidates for later: an AE2 Quantum Network
  Bridge with item P2P tunnels, LaserIO, Create trains. There is no ender chest mod.
- **Terminals** are a first-class thing, not something built from chest roles: an input
  chest (whatever goes in is stored) and an output chest (whatever is fetched comes out),
  next to a computer or reached from a pocket computer. Setting one up is one step. Both
  chests sit on a room's cable (a wired modem each): we assume items never move between
  inventories attached straight to a computer's sides, so every move goes over a cable.

## Speed

The old system lagged badly; BlockOS must feel instant. Targets (to be checked in-game):

- An item dropped into a terminal's input is gone within about a second.
- A fetch from the same room arrives within about a second; from another room, one link
  trip more.
- The catalogue shows a change within about a second, anywhere.

How: room computers keep their item counts in memory and update them from their own moves
(no full re-read after every move); input chests are watched often and on their own, not as
part of a slow full scan; rooms send changes as they happen, not full state every round; a
fetch goes straight to the room that has the item, in one step.
- **Where players meet BlockOS:** full-screen terminal apps, pocket computers, monitor
  boards and the desktop. One app model serves all four.

## Out of scope (for now)

- Crafting and machine control (next, after storage).
- Standalone computers without a domain, and compatibility with BlockOS v1.
- Security against outsiders (friends only, see CLAUDE.md).

## v1 lessons to keep

- One mode only. No "works alone, then managed" code paths.
- Few packages: one per feature, plus a server part where there is one.
- No compatibility code before anything runs in a world.
- CLAUDE.md holds rules, not a feature catalogue.
- Tests run locally as well as in CI.
- Ports were hard to build, to pair, slow (a few stacks per trip, three steps) and hard to
  understand: moving items between rooms must be one step and visible.
- Nodes worked in 10 s rounds and sent their full state every round, and requests went
  through the controller and an rpc chain: the delay was built in. Speed is a goal from the
  start (see Speed).
- Input/output terminals were hard to set up from chest roles: they are a concept of their
  own.

## The pack (SkyFactory 5, 5.0.8)

Checked against the CurseForge file's mod list (2026-12-04): storage mods in the pack are
AE2 (+ Polymorphic Energistics), Colossal Chests, Sophisticated Storage and Backpacks,
Create (+ Steam 'n' Rails), LaserIO, Little Logistics, Ender IO, Thermal, Industrial
Foregoing, RFTools. Not in the pack: Refined Storage, Storage Drawers, Functional Storage,
Iron Chests, Ender Storage, Mekanism, XNet, Pipez, Integrated Dynamics. CC:Tweaked and
Advanced Peripherals are not in the stock pack either: our server adds both (confirmed).

## Open questions

- LaserIO's range on our server (not needed until links).
- How fast one computer reads a room: measure once a room exists.

- How a room computer knows which inventories are its own when rooms share one cable
  (with one cable per room, the answer is simply everything on that cable).
- Links (later): does an AE2 Quantum Network Bridge with item P2P tunnels work without a
  controller, and how does CC see a tunnel's end?
- Which Advanced Peripherals blocks we rely on: likely the Player Detector (where players
  are, for boards and "near me") and the ME Bridge (AE2, later). Check each against the AP
  docs for 1.20.1 before using it.
