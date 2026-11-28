# DecadesMarket

SavedVariables-only bridge (v1.2.0): copies Auctionator's market data **plus the
character's crafting profile and bags** into this addon's own SV file so the external
Python pipeline (`wow_market/tools/ingest_wow.py`) can read it — feeding the
craft-margin board (`tools/craft_wow.py`).
No UI, no libs, plain Lua 5.1. Hard-depends on Auctionator.

## Install (done 2026-11-09 — v1.2.0 live in the game folder)
1. Installed at game AddOns folder as `DecadesMarket`
1. Copy this folder to `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\DecadesMarket`
2. In-game: `/reload` (or relog) — dumps automatically ~8s after login and again at 45s.
3. `/dmdump` force now · `/dmdump status` or `/decadesmarket` state.

Output file: `WTF\Account\MISTUHDKIM\<REALM>\<CHAR>\SavedVariables\DecadesMarket.lua`
(SavedVariablesPerCharacter — each alt on each realm gets its own dump; the ingest
labels rows by realm/faction/character from `meta`).

Format contract: see [DUMP_SPEC.md](DUMP_SPEC.md). Pipeline never writes into the
game folder — it only reads copied-out files.
