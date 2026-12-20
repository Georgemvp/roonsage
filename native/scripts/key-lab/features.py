"""Key-lab: own HPCP-style chroma features per track, cached, for comparing key estimators against Essentia.

Audio as the RoonSage analyzer sees it: mono, 22050 Hz, whole track (capped at 360 s here to keep the lab fast).
"""
import json
import os
import random
import sqlite3
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np

SR = 22050
FRAME, HOP = 4096, 2048
BINS = 36
OUT = "/tmp/keylab/feats.jsonl"


def spectra(x):
    win = np.hanning(FRAME).astype(np.float32)
    n = 1 + max(0, (len(x) - FRAME) // HOP)
    idx = np.arange(FRAME)[None, :] + HOP * np.arange(n)[:, None]
    return np.abs(np.fft.rfft(x[idx] * win, axis=1)).astype(np.float32)


def peaks(mag, fmin, fmax, maxp=60):
    """Per frame: up to maxp local maxima (parabolic interpolation) in [fmin, fmax]. Returns (frame, freq, amp)."""
    k0, k1 = int(fmin * FRAME / SR), int(fmax * FRAME / SR) + 1
    m = mag[:, k0 - 1:k1 + 1]
    a, b, c = m[:, :-2], m[:, 1:-1], m[:, 2:]
    is_peak = (b > a) & (b >= c) & (b > 1e-4)
    la, lb, lc = np.log(a + 1e-12), np.log(b + 1e-12), np.log(c + 1e-12)
    den = la - 2 * lb + lc
    with np.errstate(divide="ignore", invalid="ignore", over="ignore"):
        delta = np.where(is_peak & (np.abs(den) > 1e-12), 0.5 * (la - lc) / den, 0.0)
    delta = np.clip(np.nan_to_num(delta), -0.5, 0.5)
    amp = np.where(is_peak, np.exp(lb - 0.25 * (la - lc) * delta), 0.0)
    if amp.shape[1] > maxp:  # keep the strongest maxp per frame
        thr = -np.partition(-amp, maxp - 1, axis=1)[:, maxp - 1:maxp]
        amp = np.where(amp >= thr, amp, 0.0)
    f, kk = np.nonzero(amp)
    freq = (kk + k0 + delta[f, kk]) * SR / FRAME
    return f, freq, amp[f, kk]


def tuning(freq, amp):
    """Global deviation from A440 equal temperament in semitones (-0.5..0.5), magnitude-weighted circular mean."""
    st = 12 * np.log2(freq / 440.0)
    ang = 2 * np.pi * (st - np.round(st))
    z = np.sum(amp * np.exp(1j * ang))
    return float(np.angle(z) / (2 * np.pi)) if abs(z) > 0 else 0.0


def hpcp(nframes, f, freq, amp, tune, harmonics=4, slope=0.6, width=4 / 3):
    """Per-frame 36-bin pitch-class profile: each peak (and its subharmonics, as candidate fundamentals) adds
    amp² with a cos² window `width` semitones wide; frames normalised to max 1, then averaged."""
    out = np.zeros((nframes, BINS))
    half = width / 2 * 3  # in 1/3-semitone bins
    for h in range(1, harmonics + 1):
        pos = (36 * (np.log2(freq / h / 440.0)) - 3 * tune) % 36  # bin 0 = A
        w = (slope ** (h - 1)) * amp ** 2
        for off in range(-int(np.ceil(half)), int(np.ceil(half)) + 1):
            b = (np.round(pos) + off) % 36
            d = np.abs(((pos - b + 18) % 36) - 18)
            ww = np.where(d < half, np.cos(np.pi / 2 * d / half) ** 2, 0.0) * w
            np.add.at(out, (f, b.astype(int)), ww)
    mx = out.max(axis=1, keepdims=True)
    ok = mx[:, 0] > 0
    out[ok] /= mx[ok]
    return out[ok].mean(axis=0) if ok.any() else out.mean(axis=0)


def roll_to_c(v36):
    """Bin 0 = A in hpcp(); rotate so bin 0 = C (A + 3 semitones = 9 bins)."""
    return np.roll(v36, -9)


def extract(job):
    rk, path = job
    try:
        import essentia
        import essentia.standard as es
        essentia.log.warningActive = False
        x = es.MonoLoader(filename=path, sampleRate=SR)()
        x = x[: SR * 360]
        if len(x) < SR * 10:
            return None
        mag = spectra(x)
        f, freq, amp = peaks(mag, 40, 5000)
        tune = tuning(freq, amp)
        full = hpcp(len(mag), f, freq, amp, tune)
        fb, freqb, ampb = peaks(mag, 40, 250, maxp=10)
        bass = hpcp(len(mag), fb, freqb, ampb, tune, harmonics=1)
        return {"rk": rk, "tune": round(tune, 3), "hpcp": roll_to_c(full).round(5).tolist(),
                "bass": roll_to_c(bass).round(5).tolist()}
    except Exception as e:
        return {"rk": rk, "error": str(e)[:200]}


def main(n=2400, workers=3):
    db = sqlite3.connect("file:" + os.path.expanduser("~/mediasage-docker/data/analysis-check.db") + "?mode=ro",
                         uri=True)
    rows = db.execute("SELECT rating_key, path FROM checks WHERE error IS NULL AND key_strength >= 0.7").fetchall()
    random.Random(42).shuffle(rows)
    done = set()
    if os.path.exists(OUT):
        done = {json.loads(line)["rk"] for line in open(OUT)}
    jobs = []
    for r in rows:  # check existence lazily: tens of thousands of stat() calls on a busy HDD take minutes
        if len(jobs) >= n - len(done):
            break
        if r[0] not in done:  # a vanished file just comes back as an error
            jobs.append(r)
    print(f"{len(done)} cached, {len(jobs)} to do", flush=True)
    with ProcessPoolExecutor(workers) as pool, open(OUT, "a") as out:
        for i, res in enumerate(pool.map(extract, jobs, chunksize=4)):
            if res:
                out.write(json.dumps(res) + "\n")
            if i % 100 == 0:
                out.flush()
                print(i, flush=True)


if __name__ == "__main__":
    main(int(sys.argv[1]) if len(sys.argv) > 1 else 2400)
