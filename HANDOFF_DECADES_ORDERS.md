# Handoff: let Decades GuildOps hear the standalone's listings (DecadesMarket 2.12.0)

**Current tree: addon 2.13.0** at `addon/DecadesMarket/` in this repository. `Bridge.lua` is byte-identical to `backups/game-20261127-2.12.4/Bridge.lua`, so the 2.12.0 message contract below still matches the code.

For the Decades GuildOps maintainer's coding agent. It is self-contained: nothing here needs the DecadesMarket source.

## Why
DecadesGuildOps v0.3.0-beta.1 builds its order book from `mkt_ord` messages (Features/MarketOrders.lua) so members don't post under each other. A few guild members run the standalone **Decades Market** addon instead of (or beside) Decades' Market. Since 2.12.0 that addon **reads** your `mkt_ord` messages, but Decades members can't see the standalone users' listings. So a Decades member can still post under one of them.

The standalone deliberately does **not** send `mkt_ord`. Your envelope's `id = Ids.Make("msg", guid, seq)` and the receivers' persisted `lastSeq` per GUID (Comms/Replay.lua) belong to the character's own Decades client. A second sender for the same character would either be dropped as `stale`, or push `lastSeq` ahead so that character's real Decades messages are dropped.

## The ask
Have MarketOrders also take the standalone's own message into the same book, under your existing rules: opaque holder key, memory only, never named.

### The message
- Prefix `DecadesMkt`, channel `GUILD`, one plain addon message per part (no AceComm, no envelope). Each part is under 250 bytes:
  ```
  O1|<sentAt>|<i>/<n>|<orders>
  ```
  - `sentAt`: the sender's `time()` when the set was sent. It is the same for every part of one set.
  - `i/n`: part i of n (1 ≤ n ≤ 8).
  - `orders`: **your own order string**, `item:unit:qty:secondsLeft` joined by `;` (MarketOrdersLogic.Encode's format, at most 40 orders across all parts, secondsLeft ≤ 48 h). Parts split only between orders, so joining the parts' order strings with `;` gives the whole set.
  - The sender's whole current set replaces their previous one. An empty set (`O1|t|1/1|`) means "I list nothing now".
- When it is sent: 30 to 90 s after login, after the sender's owned list changes (at most once every 30 s), and every 15 min while they list something. It never whispers or replies.
- The same prefix also carries `S1|...` (a scan was made) and `P1|...` (moved prices). Ignore those.

### Suggested receive rule (pure, fits MarketOrdersLogic)
1. `CHAT_MSG_ADDON` with prefix `DecadesMkt` on `GUILD`, from a sender in your roster and not the player.
2. Match `^O1|(%d+)|(%d+)/(%d+)|([%d:;]*)$`. Collect the parts per sender for the same `sentAt`. Drop the set if `n` changes or a part is missing after about 10 s.
3. When all n are in, join the order strings with `;` and pass the result to `OL.Decode(text, now)`.
4. `OL.Receive(book, OL.Token(senderGuid, salt), orders)`, the same token as `mkt_ord`. If a sender is heard both ways, **your `mkt_ord` set should win**: the standalone does this on its side (a holder heard from Decades counts once, with Decades' set). Keying both by the same token gives that for free, as long as an `O1` arriving later does not overwrite a fresh `mkt_ord` set (for example, ignore `O1` from a holder whose `mkt_ord` came within the last 10 minutes).
5. Rate limit: as for `mkt_ord` (10 a minute a sender is plenty).

### Test vectors
```
O1|1795380000|1/1|7001:1501:2:40000;7002:1502:2:40000
O1|1795380000|1/2|7003:1503:2:40000           (then)   O1|1795380000|2/2|7004:1504:2:40000
O1|1795380000|1/1|                              -> the holder lists nothing
O1|1795380000|1/1|7001:1:1:999999               -> the order is dropped (secondsLeft over 48 h)
```

## What the standalone does with Decades (FYI, no action needed)
- Reads `mkt_ord`: plain AceSerializer frames, `z` LibDeflate+LibSerialize frames, and AceComm multipart. It checks the length but not your checksum. It reads `GUILD` only and ignores every other type.
- Reads `DecadesGuildOps_Market` (at its ADDON_LOADED, inside your LoadAddOn) **only** when `DecadesGuildOpsInbox.datasets.access.features` lists `market` **and** `DecadesGuildOpsSettings.global.market.policy` is an accepted `{ version >= 1, acceptedAt }`. It uses each item string's first four fields and the book only, never the trend or crafting tables. If you change the item string's shape, bump `format`: the standalone refuses any `format` other than 1.
- Watches C_AuctionHouse calls with post-hooks only, and waits while another addon's request is out. It refuses to confirm a commodity quote after any search, including yours, since that search resets the commodity list.
