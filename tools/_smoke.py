import sys, json
sys.path.insert(0, r"C:\Users\bottl\Documents\deepseek-harness\default-workspace\wow_market\tools")
import sv_parser, cbor_lite

path = r"C:\Program Files (x86)\World of Warcraft\_forever_\WTF\Account\MISTUHDKIM\SavedVariables\Auctionator.lua"
sv = sv_parser.parse_file(path)
print("tables:", {k: (type(v).__name__, len(v) if hasattr(v, "__len__") else v) for k, v in sv.items()})

pdb = sv.get("AUCTIONATOR_PRICE_DATABASE")
print("pdb keys:", list(pdb.keys()))
for k, v in pdb.items():
    if isinstance(v, bytes):
        print(f"blob {k!r}: {len(v)} bytes, head={v[:24].hex()}")
        try:
            dec = cbor_lite.loads(v)
            t = type(dec).__name__
            if isinstance(dec, dict):
                print(f"  CBOR OK dict, {len(dec)} keys, sample keys={list(dec.keys())[:5]}")
                sk = next(iter(dec))
                print("  sample entry:", json.dumps({str(sk): dec[sk]}, default=str)[:400])
            elif isinstance(dec, list):
                print(f"  CBOR OK list, {len(dec)} items, first={str(dec[0])[:200]}")
            else:
                print("  CBOR OK", t, str(dec)[:200])
        except Exception as e:
            print("  CBOR FAIL:", e)
