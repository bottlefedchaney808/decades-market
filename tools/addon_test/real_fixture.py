"""Writes the owner's REAL saved data out as Lua for the headless rig (read-only on the game folder).

  python real_fixture.py <out_dir> [<SavedVariables dir>] [--use=auto|live|frozen] [--refreeze]

Where the data comes from:
  live    the owner's game folder (DEFAULT_SV, or the directory given), read-only.
  frozen  <out_dir>/../frozen/ : a verbatim snapshot of the two saved files, taken the first time a
          live read succeeds (or again with --refreeze). It holds the owner's character and account
          details, so it lives under tools/addon_test/_out/ (never in a release package); run.js keeps
          that folder when it clears _out.
  auto    (default) live when it is there, else the frozen copy, else the scenario skips.
The steps derive every expectation from the fixture itself, so they hold on either source.

Outputs, in <out_dir>:
  real_dm.lua    a copy of DecadesMarket.lua (DecadesMarketDB + DecadesMarketPrices, untouched)
  real_auc.lua   `return {...}`: Auctionator's decoded price table for the realm (CBOR -> Lua)
  real_meta.json {"ok": true, ...} or {"ok": false, "why": ...} when the files are not there
"""
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import cbor_lite  # noqa: E402
import sv_parser  # noqa: E402

DEFAULT_SV = r"C:\Program Files (x86)\World of Warcraft\_forever_\WTF\Account\MISTUHDKIM\SavedVariables"


def lua(v, out):
    if isinstance(v, bool):
        out.append("true" if v else "false")
    elif isinstance(v, int):
        out.append(str(v))
    elif isinstance(v, float):
        out.append(repr(v))
    elif isinstance(v, str):
        out.append('"' + v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\n") + '"')
    elif isinstance(v, dict):
        out.append("{")
        for k, x in v.items():
            if isinstance(k, int):
                out.append("[%d]=" % k)
            else:
                out.append("[")
                lua(str(k), out)
                out.append("]=")
            lua(x, out)
            out.append(",")
        out.append("}")
    elif isinstance(v, list):
        out.append("{")
        for x in v:
            lua(x, out)
            out.append(",")
        out.append("}")
    else:
        out.append("nil")


def main():
    pos = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = [a for a in sys.argv[1:] if a.startswith("--")]
    use = "auto"
    for f in flags:
        if f.startswith("--use="):
            use = f[6:]
    out_dir = pos[0]
    sv = pos[1] if len(pos) > 1 else DEFAULT_SV
    frozen = os.path.join(os.path.dirname(os.path.abspath(out_dir)), "frozen")
    os.makedirs(out_dir, exist_ok=True)
    meta = {"ok": False}
    try:
        names = ("DecadesMarket.lua", "Auctionator.lua")
        have = lambda d: all(os.path.exists(os.path.join(d, n)) for n in names)
        origin = None
        if use in ("auto", "live") and have(sv):
            origin = "live"
            if "--refreeze" in flags or not have(frozen):
                os.makedirs(frozen, exist_ok=True)
                for n in names:
                    shutil.copyfile(os.path.join(sv, n), os.path.join(frozen, n))
        elif use in ("auto", "frozen") and have(frozen):
            origin = "frozen"
            sv = frozen
        if origin is None:
            raise FileNotFoundError("saved variables not found in " + sv + " and no frozen copy in " + frozen)
        src = os.path.join(sv, "DecadesMarket.lua")
        aucp = os.path.join(sv, "Auctionator.lua")
        shutil.copyfile(src, os.path.join(out_dir, "real_dm.lua"))
        d = sv_parser.parse_file(aucp)
        pd = d.get("AUCTIONATOR_PRICE_DATABASE") or {}
        realm = None
        for k, v in pd.items():
            if k != "__dbversion" and isinstance(v, str):
                realm = k
                raw = v.encode("utf-8", "surrogateescape")
                tbl = cbor_lite.loads(raw)
                break
        else:
            raise ValueError("no CBOR realm in Auctionator's price database")
        buf = ["return "]
        lua(tbl, buf)
        with open(os.path.join(out_dir, "real_auc.lua"), "w", encoding="utf-8") as f:
            f.write("".join(buf))
        meta = {"ok": True, "origin": origin, "auc_realm": realm, "auc_items": len(tbl)}
    except Exception as e:  # the rig skips the scenario with this reason
        meta = {"ok": False, "why": str(e)}
    with open(os.path.join(out_dir, "real_meta.json"), "w") as f:
        json.dump(meta, f)


if __name__ == "__main__":
    main()
