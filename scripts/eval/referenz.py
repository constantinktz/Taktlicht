#!/usr/bin/env python3
"""Referenztakt mit beat_this berechnen: referenz.py <ordner mit wav> -> <name>.ref.json"""
import json, sys, pathlib
if len(sys.argv) != 2: sys.exit(__doc__)
import numpy as np, soundfile as sf
from beat_this.inference import Audio2Beats
model = Audio2Beats(checkpoint_path="final0", device="cpu", dbn=False)
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.wav")):
    out = f.with_suffix(".ref.json")
    if out.exists(): continue
    y, sr = sf.read(f)
    beats, down = model(y if y.ndim == 1 else y.mean(1), sr)
    out.write_text(json.dumps({"beats": [float(b) for b in beats], "einsen": [float(b) for b in down]}))
    bpm = round(60 / float(np.median(np.diff(beats))), 1) if len(beats) > 1 else "?"
    print(f.name, len(beats), "Schläge", bpm, "BPM")
