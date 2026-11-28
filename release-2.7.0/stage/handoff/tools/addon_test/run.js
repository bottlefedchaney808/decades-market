#!/usr/bin/env node
/*
 * Headless DecadesMarket test runner (no game needed).
 *
 *   set NODE_PATH=<dir containing node_modules with fengari + luaparse>
 *   node tools\addon_test\run.js [--only=full,no_board] [--dump=<dumps\file.lua>] [--keep]
 *
 * Or point DM_NODE_MODULES at that node_modules directory. fengari is a Lua 5.3
 * VM written in JS; wowstub.lua stubs the client API strictly (see its header).
 * Scenarios, each in a fresh Lua state:
 *   legacy_1_4_0    the old addon from decades-market.zip: regression reference dump
 *   full            all toc files, Auctionator + board present
 *   no_auctionator  Auctionator absent
 *   no_board        DecadesMarketBoard absent
 *   probe_complete  price table hidden, itemID probe runs to the end
 *   probe_flush     price table hidden, logout mid-probe
 *   own_only        2.1.0: no Auctionator installed, own replicate scan of 240,670 rows, depth, ledger, vendor
 *   both_auto       Auctionator + own scan, priceSource auto / own / auctionator
 *   equiv           own-scan dump vs Auctionator-sourced dump of the same data
 *   scan_failures   AH closes mid-scan, silent server, errors, throttle, missing API
 *   scantest_answer / scantest_silent   /dm scantest with a server that answers / stays silent
 *   sellthrough     scripted scans with known sold / expired / cancelled units
 *   display         display layer: trend classification, timeframes, categories, the item card
 *                   (depth + evidence, depth only), vendor sell price, tooltip line (own scans only)
 *   real_store      the owner's REAL saved store (DecadesMarketPrices after one real scan) and Auctionator's real price
 *                   table (tools\addon_test\real_fixture.py), under each price source: tabs, card, tooltip, pulse
 *   board           the board the addon carries (BoardData.lua): absent, bundled only, another addon's newer / older board,
 *                   the disabled Pipeline control
 *   market_basis    2.2.0: market-price movers vs minimum-price movers on scripted bait listings, the evidence
 *                   floor, old history without per-day market prices, momentum on scripted histories, the card
 *                   meter, the Movers tab cue / sort / filter, board percentages
 * Then tools\addon_test\check_sv.py parses every written dump with
 * tools\sv_parser.py, ingests it with tools\ingest_wow.py, and diffs the 2.0.0
 * login dump against the 1.4.0 one (only the documented additive keys may differ).
 * Exit code is non-zero if any step FAILs, a Lua state errors, or the python check fails.
 */
"use strict";
const fs = require("fs");
const path = require("path");
const cp = require("child_process");

function tryRequire(name) {
  try { return require(name); } catch (e) { /* fall through */ }
  const extra = [process.env.DM_NODE_MODULES, process.env.NODE_PATH].filter(Boolean);
  for (const base of extra) {
    for (const b of base.split(path.delimiter)) {
      try { return require(path.join(b, name)); } catch (e) { /* next */ }
    }
  }
  console.error("cannot find node module '" + name + "'. Install it somewhere outside the repo and set NODE_PATH or DM_NODE_MODULES.");
  process.exit(2);
}
const fengari = tryRequire("fengari");
const luaparse = tryRequire("luaparse");
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = fengari;

const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..");
const ADDON_DIR = path.join(REPO, "addon", "DecadesMarket");
const OUT = path.join(HERE, "_out");

const args = process.argv.slice(2);
const opt = (k) => { const a = args.find((x) => x.startsWith("--" + k + "=")); return a ? a.slice(k.length + 3) : null; };
const ALL = ["legacy_1_4_0", "full", "no_auctionator", "no_board", "probe_complete", "probe_flush",
  "own_only", "both_auto", "equiv", "scan_failures", "scantest_answer", "scantest_silent", "sellthrough", "display", "market_basis", "real_store", "board", "tools", "tools_real"];
const only = opt("only") ? opt("only").split(",") : ALL;
const dumpFile = opt("dump") || path.join(REPO, "dumps", "Zinko-Morelaid-20261109-195648.lua");

const fwd = (p) => p.replace(/\\/g, "/");
// _out is cleared on every run except `frozen/`: the snapshot of the owner's saved files that real_fixture.py
// falls back on when the game folder is not there (it holds account details, so it stays under _out).
fs.mkdirSync(OUT, { recursive: true });
for (const f of fs.readdirSync(OUT)) if (f !== "frozen") fs.rmSync(path.join(OUT, f), { recursive: true, force: true });

// the 1.4.0 addon, straight out of the shipped zip, as the regression reference
let legacyFile = path.join(OUT, "legacy_DecadesMarket_1.4.0.lua");
{
  const py = "import zipfile,sys;z=zipfile.ZipFile(sys.argv[1]);open(sys.argv[2],'wb').write(z.read('addon/DecadesMarket/DecadesMarket.lua'))";
  const r = cp.spawnSync("python", ["-I", "-c", py, path.join(REPO, "decades-market.zip"), legacyFile], { encoding: "utf8" });
  if (r.status !== 0) {
    console.error("could not extract the 1.4.0 addon from decades-market.zip: " + r.stderr);
    legacyFile = null;
  }
}

// the owner's real saved data as Lua (only when the game folder is there; the scenario skips otherwise)
let realDir = "";
if (only.includes("real_store") || only.includes("tools_real")) {
  const rd = path.join(OUT, "real");
  const useArg = opt("real") ? ["--use=" + opt("real")] : [];   // --real=live|frozen|auto
  const r = cp.spawnSync("python", ["-I", path.join(HERE, "real_fixture.py"), rd, ...(opt("sv") ? [opt("sv")] : []), ...useArg, ...(args.includes("--refreeze") ? ["--refreeze"] : [])], { encoding: "utf8" });
  if (r.status === 0) realDir = rd;
  else console.error("real_fixture.py failed: " + (r.stderr || r.stdout));
}

const rows = []; // { scenario, step, status, detail }
let stateErrors = 0;

function runScenario(name) {
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  const def = (fname, fn) => { lua.lua_pushjsfunction(L, fn); lua.lua_setglobal(L, to_luastring(fname)); };
  const str = (i) => lua.lua_isnil(L, i) ? null : to_jsstring(lua.lua_tolstring(L, i));
  const pushStr = (s) => lua.lua_pushstring(L, s);

  def("__read", (L) => {
    try { pushStr(fs.readFileSync(str(1))); } catch (e) { lua.lua_pushnil(L); }
    return 1;
  });
  def("__now", (L) => { lua.lua_pushnumber(L, performance.now()); return 1; });
  def("__exists", (L) => { lua.lua_pushboolean(L, fs.existsSync(str(1))); return 1; });
  def("__write", (L) => {
    const p = str(1);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p, Buffer.from(lua.lua_tolstring(L, 2)));
    return 0;
  });
  def("__report", (L) => {
    rows.push({ scenario: str(1), step: str(2), status: str(3), detail: str(4) || "" });
    return 0;
  });
  def("__luaparse", (L) => {
    try {
      luaparse.parse(fs.readFileSync(str(1), "latin1"), { luaVersion: "5.1" });
      lua.lua_pushnil(L);
    } catch (e) { pushStr(to_luastring(String(e.message))); }
    return 1;
  });

  const q = (s) => JSON.stringify(s);
  const outDir = fwd(path.join(OUT, name));
  fs.mkdirSync(outDir, { recursive: true });
  const cfg = `HARNESS = { repo = ${q(fwd(REPO))}, addon_dir = ${q(fwd(ADDON_DIR))}, harness_dir = ${q(fwd(HERE))},
    out_dir = ${q(outDir)}, scenario = ${q(name)}, dump_file = ${q(fwd(dumpFile))}, legacy_file = ${q(legacyFile ? fwd(legacyFile) : "")}, real_dir = ${q(realDir ? fwd(realDir) : "")} }`;
  if (lauxlib.luaL_dostring(L, to_luastring(cfg)) !== 0) throw new Error(to_jsstring(lua.lua_tolstring(L, -1)));

  const src = fs.readFileSync(path.join(HERE, "harness.lua"));
  let status = lauxlib.luaL_loadbuffer(L, src, src.length, to_luastring("@harness.lua"));
  if (status === 0) status = lua.lua_pcall(L, 0, 0, 0);
  if (status !== 0) {
    stateErrors++;
    rows.push({ scenario: name, step: "(harness crashed)", status: "FAIL", detail: to_jsstring(lua.lua_tolstring(L, -1)) });
  }
}

const t0 = Date.now();
for (const sc of only) {
  if (!ALL.includes(sc)) { console.error("unknown scenario " + sc); process.exit(2); }
  if (sc === "legacy_1_4_0" && !legacyFile) continue;
  const s = Date.now();
  try { runScenario(sc); } catch (e) {
    stateErrors++;
    rows.push({ scenario: sc, step: "(runner crashed)", status: "FAIL", detail: String(e.stack || e) });
  }
  rows.push({ scenario: sc, step: "(time)", status: "INFO", detail: ((Date.now() - s) / 1000).toFixed(1) + "s" });
}

// ---------------------------------------------------------------- report
const counts = { PASS: 0, FAIL: 0, SKIP: 0, WARN: 0, INFO: 0 };
let cur = null;
for (const r of rows) {
  if (r.step === "__done") continue;
  if (r.scenario !== cur) { cur = r.scenario; console.log("\n=== scenario: " + cur + " ==="); }
  counts[r.status] = (counts[r.status] || 0) + 1;
  if (r.step === "(time)") { console.log("    " + r.detail); continue; }
  let line = "[" + r.status + "] " + r.step;
  if (r.status === "PASS" && r.detail) line += "  -- " + r.detail.split("\n")[0].slice(0, 160);
  console.log(line);
  if ((r.status === "FAIL" || r.status === "WARN" || r.status === "INFO" || r.status === "SKIP") && r.detail) {
    for (const l of r.detail.split("\n").slice(0, r.status === "FAIL" ? 14 : 3)) console.log("        " + l.slice(0, 220));
  }
}

// ---------------------------------------------------------------- python pipeline check
console.log("\n=== pipeline: sv_parser + ingest_wow + 1.4.0 diff ===");
const py = cp.spawnSync("python", ["-I", path.join(HERE, "check_sv.py"), REPO, OUT], { encoding: "utf8" });
process.stdout.write(py.stdout || "");
if (py.stderr) process.stdout.write(py.stderr);
const pyBoard = cp.spawnSync("python", ["-I", path.join(HERE, "check_board.py"), REPO, OUT], { encoding: "utf8" });
console.log("\n=== board: bundled board file + exporter in a scratch copy ===");
process.stdout.write(pyBoard.stdout || "");
if (pyBoard.stderr) process.stdout.write(pyBoard.stderr);
const pyFail = py.status !== 0 || pyBoard.status !== 0;

console.log("\n=== summary ===");
console.log(`steps: ${counts.PASS} pass, ${counts.FAIL} fail, ${counts.SKIP} skipped, ${counts.WARN} warnings`
  + `; python pipeline check: ${pyFail ? "FAIL" : "pass"}; ${((Date.now() - t0) / 1000).toFixed(1)}s`);
const skipped = rows.filter((r) => r.status === "SKIP" && r.scenario === "full").map((r) => r.step + " (" + r.detail + ")");
if (skipped.length) console.log("skipped in 'full': " + skipped.join("; "));
if (!args.includes("--keep")) { /* _out is kept: it holds the dumps the python check parsed */ }
process.exit(counts.FAIL > 0 || stateErrors > 0 || pyFail ? 1 : 0);
