"""Compare key estimators on cached features against Essentia's KeyExtractor (bgate)."""
import json
import os
import sqlite3
import sys

import numpy as np

NAMES = {"C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6, "G": 7, "G#": 8,
         "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11}
KRUMHANSL = {"major": [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
             "minor": [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]}


def load():
    db = sqlite3.connect("file:" + os.path.expanduser("~/mediasage-docker/data/analysis-check.db") + "?mode=ro",
                         uri=True)
    lab = {rk: (NAMES[k], s, st) for rk, k, s, st in db.execute(
        "SELECT rating_key, key, scale, key_strength FROM checks WHERE error IS NULL")}
    X, B, Y, S = [], [], [], []
    for line in open("/tmp/keylab/feats.jsonl"):
        r = json.loads(line)
        if "error" in r or r["rk"] not in lab:
            continue
        X.append(r["hpcp"]); B.append(r["bass"]); Y.append(lab[r["rk"]][:2]); S.append(lab[r["rk"]][2])
    return np.array(X), np.array(B), Y, np.array(S)


def fold12(v36):
    return v36.reshape(-1, 12, 3).sum(axis=2) if v36.ndim == 2 else v36.reshape(12, 3).sum(axis=1)


def corr(a, b):
    a = a - a.mean(); b = b - b.mean()
    d = np.sqrt((a * a).sum() * (b * b).sum())
    return float((a * b).sum() / d) if d > 0 else 0.0


def classify(v, templates, step):
    """v: feature for C-rooted bins; templates[mode]: C-rooted. Returns (root, mode, best, second)."""
    scores = []
    for mode, t in templates.items():
        for root in range(12):
            scores.append((corr(np.roll(v, -root * step), t), root, mode))
    scores.sort(reverse=True)
    return scores[0][1], scores[0][2], scores[0][0], scores[1][0]


def learn(feats, ys, step):
    t = {}
    for mode in ("major", "minor"):
        rows = [np.roll(f, -root * step) for f, (root, m) in zip(feats, ys) if m == mode]
        t[mode] = np.mean(rows, axis=0)
    return t


def relation(pred, true):
    (pr, pm), (tr, tm) = pred, true
    if pr == tr and pm == tm:
        return "exact"
    if pm != tm and ((pm == "minor" and (pr + 3) % 12 == tr) or (pm == "major" and (pr + 9) % 12 == tr)):
        return "relative"
    if pm == tm and (pr - tr) % 12 in (5, 7):
        return "fifth"
    if pr == tr:
        return "parallel"
    return "other"


def report(name, preds, ys, extra=None):
    rel = [relation(p, y) for p, y in zip(preds, ys)]
    n = len(rel)
    c = {k: rel.count(k) / n for k in ("exact", "relative", "fifth", "parallel", "other")}
    print(f"{name:38s} exact {c['exact']:.3f}  rel {c['relative']:.3f}  fifth {c['fifth']:.3f}  "
          f"par {c['parallel']:.3f}  other {c['other']:.3f}" + (f"  {extra}" if extra else ""))
    return rel


def main():
    X, B, Y, S = load()
    n = len(Y)
    rng = np.random.default_rng(0)
    test = rng.random(n) < 0.5
    tr, te = ~test, test
    print(f"{n} tracks, {tr.sum()} train, {te.sum()} test")
    Ytr = [y for y, t in zip(Y, tr) if t]
    Yte = [y for y, t in zip(Y, te) if t]
    X12, B12 = fold12(X), fold12(B)

    kr = {m: np.array(v) for m, v in KRUMHANSL.items()}
    report("krumhansl hpcp12", [classify(v, kr, 1)[:2] for v in X12[te]], Yte)

    for name, F, step in [("learned hpcp12", X12, 1), ("learned hpcp36", X, 3),
                          ("learned hpcp12+bass12", np.hstack([X12, B12]), None)]:
        if step is None:  # two 12-blocks rolled together
            def rollf(f, r):
                return np.concatenate([np.roll(f[:12], -r), np.roll(f[12:], -r)])
            t = {}
            for mode in ("major", "minor"):
                t[mode] = np.mean([rollf(f, root) for f, (root, m) in zip(F[tr], Ytr) if m == mode], axis=0)
            preds, margins = [], []
            for v in F[te]:
                sc = sorted(((corr(rollf(v, r), t[m]), r, m) for m in t for r in range(12)), reverse=True)
                preds.append(sc[0][1:]); margins.append(sc[0][0] - sc[1][0])
        else:
            t = learn(F[tr], Ytr, step)
            res = [classify(v, t, step) for v in F[te]]
            preds = [r[:2] for r in res]
            margins = [r[2] - r[3] for r in res]
        rel = report(name, preds, Yte)
        # confidence: accuracy among the most confident half
        m = np.array(margins)
        top = m >= np.median(m)
        ex = np.array([r == "exact" for r in rel])
        print(f"{'':38s} confident half exact {ex[top].mean():.3f}, other half {ex[~top].mean():.3f}")
        if name.endswith("bass12"):
            np.save("/tmp/keylab/templates.npy", np.stack([t["major"], t["minor"]]))


if __name__ == "__main__" and len(sys.argv) == 1:
    main()


def candidates(v36):
    """24 candidate keys -> rotated, standardised feature (major rows 0..11, minor 12..23)."""
    rows = []
    for r in range(12):
        x = np.roll(v36, -3 * r)
        rows.append((x - x.mean()) / (x.std() + 1e-9))
    return np.array(rows)


def clogit_train(F, ys, lam=1.0, iters=300, lr=0.5):
    """Conditional logit: score(key) = w_mode · rotated feature; softmax over the 24 keys."""
    W = np.zeros((2, F.shape[1]))
    C = np.array([candidates(v) for v in F])           # n x 12 x 36
    tgt = np.array([r + (12 if m == "minor" else 0) for r, m in ys])
    for _ in range(iters):
        S = np.concatenate([C @ W[0], C @ W[1]], axis=1)  # n x 24
        S -= S.max(axis=1, keepdims=True)
        P = np.exp(S); P /= P.sum(axis=1, keepdims=True)
        P[np.arange(len(tgt)), tgt] -= 1
        g0 = np.einsum("nk,nkd->d", P[:, :12], C) / len(tgt) + lam * W[0] / len(tgt)
        g1 = np.einsum("nk,nkd->d", P[:, 12:], C) / len(tgt) + lam * W[1] / len(tgt)
        W[0] -= lr * g0; W[1] -= lr * g1
    return W


def clogit_predict(W, v):
    C = candidates(v)
    s = np.concatenate([C @ W[0], C @ W[1]])
    p = np.exp(s - s.max()); p /= p.sum()
    k = int(np.argmax(p))
    return (k % 12, "minor" if k >= 12 else "major"), float(p[k])


def extra():
    X, B, Y, S = load()
    rng = np.random.default_rng(0)
    te = rng.random(len(Y)) < 0.5
    tr = ~te
    Ytr = [y for y, t in zip(Y, tr) if t]
    Yte = [y for y, t in zip(Y, te) if t]
    for name, F in [("sqrt hpcp36", np.sqrt(X)), ("log hpcp36", np.log1p(10 * X))]:
        t = learn(F[tr], Ytr, 3)
        report("templates " + name, [classify(v, t, 3)[:2] for v in F[te]], Yte)
    for name, F in [("hpcp36", X), ("sqrt hpcp36", np.sqrt(X))]:
        for lam in (1.0, 30.0):
            W = clogit_train(F[tr], Ytr, lam=lam)
            res = [clogit_predict(W, v) for v in F[te]]
            rel = report(f"clogit {name} lam{lam}", [r[0] for r in res], Yte)
            p = np.array([r[1] for r in res]); ex = np.array([x == "exact" for x in rel])
            for lo, hi in ((0, .4), (.4, .6), (.6, .8), (.8, 1.01)):
                m = (p >= lo) & (p < hi)
                if m.any():
                    print(f"{'':38s} p {lo:.1f}-{hi:.1f}: n {m.sum():4d}, exact {ex[m].mean():.3f}")


if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "extra":
    extra()
