# key-lab — training and checking `KeyAnalyzer`'s templates

The analyzer's key estimator (`Sources/CLAPEngine/KeyAnalyzer.swift`) correlates a 36-bin pitch profile with a
major and a minor template. The templates and the confidence curve (`KeyTemplates.swift`) are learned here from
library tracks whose key Essentia's `KeyExtractor` (bgate profile) measured with strength >= 0.7. Essentia is only
used as a reference measurement on the host; none of its code or tables ship in RoonSage.

Needs a Python with numpy and essentia (the MediaSage fork's `.venv-analyse`) and the reference database
`~/mediasage-docker/data/analysis-check.db` (written by MediaSage `tools/verify_analysis.py`).

| step | command | output |
|---|---|---|
| 1. pitch profiles | `python features.py` (resumable; `/tmp/keylab/feats.jsonl`) | Python twin of `KeyAnalyzer.pitchProfile` |
| 2. compare methods | `python evaluate.py` / `python evaluate.py extra` | accuracy table vs Essentia |
| 3. train + emit | `python train.py <repo>/native/RoonSage/Sources/CLAPEngine/KeyTemplates.swift` | 5-fold report, Swift file |
| 4. parity | `python parity.py 30` (after `swift build -c release --product roonsage-analyzer`) | Swift profile vs Python profile, Swift vs Essentia |

The scripts expect to run from `/tmp/keylab` (copy them there); paths are at the top of each file.
Change `features.py` and `KeyAnalyzer.pitchProfile` together, then retrain — the templates only fit the profile
they were learned on.
