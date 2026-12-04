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
  items, takes items, gives items.
- **One network of rooms.** Players see one catalogue over every room. Each room may sit on
  its own cable (a subnet: fast to read, simple to build). Rooms on the same cable move
  items to each other directly (one push, no ports). Rooms on different cables are
  connected by a **link**: something that carries items by itself, set up once as "in here,
  out there". The first link kind is an AE2 Quantum Network Bridge carrying item P2P
  tunnels (any range, across dimensions; both ends chunkloaded): AE2 as transport, not as
  storage. Others later: LaserIO for short gaps, Create trains. There is no ender chest mod.
- **Terminals** are a first-class thing, not something built from chest roles: an input
  chest (whatever goes in is stored) and an output chest (whatever is fetched comes out),
  next to a computer or reached from a pocket computer. Setting one up is one step.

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

- How a room computer knows which inventories are its own when rooms share one cable
  (with one cable per room, the answer is simply everything on that cable).
- AE2 links: does a Quantum Network Bridge with item P2P tunnels work on an ad-hoc network
  (no controller, 8 channels), and how does CC see the tunnel's end (an inventory to push
  into)? Check the AE2 guide, then in-game.
- Which Advanced Peripherals blocks we rely on: likely the Player Detector (where players
  are, for boards and "near me") and the ME Bridge (AE2, later). Check each against the AP
  docs for 1.20.1 before using it.
