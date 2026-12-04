# BlockOS

A network operating system for CC:Tweaked computers, built for our own server.

**BlockOS is being rebuilt from scratch.** Version 1 is filed away on the branch
`archive/v1` (tag `archive-v1`); its releases (up to v0.17.0) still install as before.

What is here so far:

- The test harness: `tools/test.sh [advanced|basic|both]` runs `tests/*_spec.lua` inside
  CraftOS-PC (set `CRAFTOS` to the binary).
- The machine pictures from v1 (`packages/machine-icons*`, drawn by
  `tools/machine_icons.py`). They need a UI and a dot-drawing module that do not exist
  yet, so their spec is parked in `tests/parked/`.
