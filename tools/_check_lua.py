r"""Cheap bracket/quote balance check over every addon Lua file (the toc load order).
Run from the repo root:  python tools\_check_lua.py
The real syntax check (Lua 5.1 grammar via luaparse) lives in tools\addon_test\run.js."""
import glob
import os
import re
import sys

root = os.path.join("addon", "DecadesMarket")
toc = open(os.path.join(root, "DecadesMarket.toc"), encoding="utf-8").read().splitlines()
files = [l.strip() for l in toc if l.strip() and not l.lstrip().startswith("##")]
dq = re.compile(r'"(?:\\.|[^"\\])*"')
sq = re.compile(r"'(?:\\.|[^'\\])*'")
bad = 0
for name in files:
    path = os.path.join(root, name)
    if not os.path.exists(path):
        print(name, "MISSING")
        bad += 1
        continue
    src = open(path, encoding="utf-8").read()
    s = re.sub(r"--\[\[[\s\S]*?\]\]", "", src)
    s = re.sub(r"\[\[[\s\S]*?\]\]", "", s)
    s = dq.sub('""', s)
    s = sq.sub("''", s)
    s = re.sub(r"--[^\n]*", "", s)
    problems = [f"{o}{c} {s.count(o)}/{s.count(c)}" for o, c in (("{", "}"), ("(", ")"), ("[", "]"))
                if s.count(o) != s.count(c)]
    if s.count('"') % 2 or s.count("'") % 2:
        problems.append("unbalanced quote")
    print(f"{name}: {'OK' if not problems else 'MISMATCH ' + ', '.join(problems)}")
    bad += bool(problems)
print("addon files:", sorted(os.path.basename(f) for f in glob.glob(os.path.join(root, "*"))))
sys.exit(1 if bad else 0)
