"""Swift estimator vs Python prototype features vs Essentia, on tracks already in feats.jsonl."""
import json, os, sqlite3, subprocess, sys
import numpy as np
from evaluate import NAMES, classify, corr
N = int(sys.argv[1]) if len(sys.argv) > 1 else 30
BIN = os.path.expanduser("~/roonsage-toonsoort/native/RoonSage/.build/release/roonsage-analyzer")
db = sqlite3.connect("file:" + os.path.expanduser("~/mediasage-docker/data/analysis-check.db") + "?mode=ro", uri=True)
info = {rk: (p, NAMES[k], s) for rk, p, k, s in db.execute("SELECT rating_key, path, key, scale FROM checks WHERE error IS NULL")}
feats = [json.loads(l) for l in open("feats.jsonl")]
feats = [f for f in feats if "error" not in f and f["rk"] in info][-N:]  # newest = still in the page cache
out = subprocess.run([BIN, "key", *[info[f["rk"]][0] for f in feats], "--max-seconds", "360"],
                     capture_output=True, text=True).stdout.splitlines()
res = [json.loads(l) for l in out if l.startswith("{")]
with open("swift.jsonl", "w") as fh:
    for f, r in zip(feats, res):
        fh.write(json.dumps({"rk": f["rk"], **r}) + "\n")
cs, agree_ess, agree_py, py_ess = [], 0, 0, 0
import re
src = open(os.path.expanduser("~/roonsage-toonsoort/native/RoonSage/Sources/CLAPEngine/KeyTemplates.swift")).read()
def arr(name):
    body = re.search(name + r": \[Double\] = \[(.*?)\]", src, re.S).group(1)
    return np.array([float(x) for x in body.replace("\n", " ").split(",") if x.strip()])
TEMPL = {"major": arr("major"), "minor": arr("minor")}
tm = np.load("templates_all.npy", allow_pickle=True).item() if os.path.exists("templates_all.npy") else None
for f, r in zip(feats, res):
    if "error" in r: print("ERR", r["path"]); continue
    c = corr(np.array(r["profile"]), np.array(f["hpcp"])); cs.append(c)
    _, root, scale = info[f["rk"]]
    agree_ess += (r["root"] == root and r["mode"] == scale)
    py = classify(np.array(f["hpcp"]), TEMPL, 3)[:2]
    agree_py += (py == (r["root"], r["mode"]))
    py_ess += (py == (root, scale))
print(f"{len(cs)} tracks: profile correlation Swift vs Python  median {np.median(cs):.4f}  min {np.min(cs):.4f}")
print(f"Swift exact agreement with Essentia: {agree_ess}/{len(cs)}; Python prototype: {py_ess}/{len(cs)}")
print(f"Swift and Python pick the same key: {agree_py}/{len(cs)}")
