**For the guild:** download `DecadesMarket-2.7.0.zip` and unzip it into `World of Warcraft\_forever_\Interface\AddOns\` (it makes a `DecadesMarket` folder). If you have an older copy, replace it. `/dm` opens the window.

**For the Decades integration:** download `decades-market-handoff.zip` and start with `HANDOFF_INTEGRATION.md` (revision 4). Section 0a lists what changed since 2.5.1, and what is and is not proven in the live client.

### New since 2.5.1
- **Buying (2.6.0).** A docked Buy panel, fed by every page that recommends a purchase (Sniper, Resets, Shopping lists, Craft, item card, Alt-click any row). Each line is searched live and bought only at or under its cap. Commodity buys are proven live.
- **Item versions (2.7.0).** "... of the Boar" and "... of the Hawk" are priced separately, so the Sniper never calls a cheap version a snipe against a dearer one's price. The item card has a Versions section.
- **Search by name** in the header, the watchlist, shopping lists and slash commands.
- **The "auction house is busy" lockup** (2.5.2 to 2.7.0): items post one unit per click, single items are refused under 1s (the server silently ignores them and then locks the house until logout), and a watchdog tells you when the house has stopped answering.
- **No hitch on leaving the auction house.** The pipeline dump is now built at logout or `/reload`.

Test rig: 847 pass, 0 fail, 0 skipped.

**Not yet confirmed in the live client:** a single-item buyout completing, cancel and repost, and the 2.7.0 version pricing, watchdog and hitch fix.
