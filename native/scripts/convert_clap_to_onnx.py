#!/usr/bin/env python3
"""Export LAION-CLAP (music & speech) to ONNX for RoonSage Linux / Docker.

Produces the exact model files + mel/tokenizer sidecars that `CLAPEngine` loads
on Linux via ONNX Runtime:
  - CLAPAudio.onnx     (input_features: [1, 1, 1001, 64] float32 -> embedding: [1, 512] float32)
  - CLAPText.onnx      (input_ids: [1, 64] int64, attention_mask: [1, 64] int64 -> embedding: [1, 512] float32)
  - clap_mel.json
  - clap_mel_filters.f32
  - clap_mood_embeds.f32
  - vocab.json / merges.txt

Requires:
  pip install torch transformers onnx onnxruntime numpy
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

DEFAULT_MODEL = os.environ.get("CLAP_MODEL", "laion/larger_clap_music_and_speech")
MOOD_LABELS = ["danceable", "aggressive", "happy", "party", "relaxed", "sad"]
TEXT_LEN = 64


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--out", required=True, type=Path)
    args = ap.parse_args()

    import numpy as np
    import torch
    from transformers import ClapModel, ClapProcessor

    out: Path = args.out
    out.mkdir(parents=True, exist_ok=True)

    print(f"Loading {args.model}...")
    processor = ClapProcessor.from_pretrained(args.model)
    model = ClapModel.from_pretrained(args.model)
    model.eval()

    class AudioTower(torch.nn.Module):
        def __init__(self, m: ClapModel):
            super().__init__()
            self.m = m

        def forward(self, input_features: torch.Tensor) -> torch.Tensor:
            return self.m.get_audio_features(input_features=input_features)

    class TextTower(torch.nn.Module):
        def __init__(self, m: ClapModel):
            super().__init__()
            self.m = m

        def forward(self, input_ids: torch.Tensor, attention_mask: torch.Tensor) -> torch.Tensor:
            return self.m.get_text_features(input_ids=input_ids, attention_mask=attention_mask)

    dummy_mel = torch.zeros(1, 1, 1001, 64, dtype=torch.float32)
    torch.onnx.export(
        AudioTower(model),
        (dummy_mel,),
        str(out / "CLAPAudio.onnx"),
        input_names=["input_features"],
        output_names=["embedding"],
        opset_version=17,
        do_constant_folding=True,
    )
    print(f"Wrote {out / 'CLAPAudio.onnx'}")

    dummy_ids = torch.ones(1, TEXT_LEN, dtype=torch.int64)
    dummy_mask = torch.ones(1, TEXT_LEN, dtype=torch.int64)
    torch.onnx.export(
        TextTower(model),
        (dummy_ids, dummy_mask),
        str(out / "CLAPText.onnx"),
        input_names=["input_ids", "attention_mask"],
        output_names=["embedding"],
        opset_version=17,
        do_constant_folding=True,
    )
    print(f"Wrote {out / 'CLAPText.onnx'}")

    fe = processor.feature_extractor
    mel_filters = np.asarray(fe.mel_filters, dtype=np.float32)
    if mel_filters.shape != (513, 64):
        mel_filters = mel_filters.T
    assert mel_filters.shape == (513, 64), f"unexpected mel_filters shape {mel_filters.shape}"
    mel_filters.tofile(out / "clap_mel_filters.f32")

    with torch.no_grad():
        tok = processor(text=MOOD_LABELS, return_tensors="pt", padding="max_length", max_length=TEXT_LEN, truncation=True)
        mood_emb = model.get_text_features(**tok).cpu().numpy().astype(np.float32)
        norms = np.linalg.norm(mood_emb, axis=1, keepdims=True)
        mood_emb = mood_emb / np.maximum(norms, 1e-9)
    mood_emb.tofile(out / "clap_mood_embeds.f32")

    (out / "clap_mel.json").write_text(
        json.dumps(
            {
                "model": args.model,
                "sample_rate": 48000,
                "n_fft": 1024,
                "hop_length": 480,
                "n_mels": 64,
                "frames": 1001,
                "mood_labels": MOOD_LABELS,
            },
            indent=2,
        )
    )
    processor.tokenizer.save_vocabulary(str(out))
    print(f"Done. Place {out} at /data/clap inside your Docker volume.")


if __name__ == "__main__":
    main()
