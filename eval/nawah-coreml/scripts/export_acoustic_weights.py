#!/usr/bin/env python3
"""Export the tiny TDT joiner weights for the Swift/Accelerate acoustic scorer.

Writes beside the compiled CoreML models:
  nawah_joiner.bin       magic NWJOIN01 + rows/cols + fp32 row-major weight + bias
  tokenizer_bpe1024.json copy of the BPE tokenizer needed for hypothesis text

The encoder/decoder stay CoreML; only the additive joiner is reimplemented in
Swift, where it can be batched across encoder frames for exact forward scoring.
"""
import json, shutil, struct
from pathlib import Path
import onnx
from onnx import numpy_helper

root = Path(__file__).resolve().parents[1]
onnx_path = root / "models" / "onnx-repo" / "joiner.onnx"
out_dir = root / "build" / "compiled"
out_dir.mkdir(parents=True, exist_ok=True)
model = onnx.load(str(onnx_path))
init = {x.name: numpy_helper.to_array(x) for x in model.graph.initializer}
w = init["o.weight"].astype("<f4", copy=False)  # [1029, 384], row major
b = init["o.bias"].astype("<f4", copy=False)
rows, cols = w.shape
assert (rows, cols) == (1029, 384)
out = out_dir / "nawah_joiner.bin"
with out.open("wb") as f:
    f.write(b"NWJOIN01")
    f.write(struct.pack("<II", rows, cols))
    f.write(w.tobytes(order="C"))
    f.write(b.tobytes(order="C"))
shutil.copy2(root / "models" / "onnx-repo" / "tokenizer_bpe1024.json", out_dir / "tokenizer_bpe1024.json")
print(f"wrote {out} ({out.stat().st_size} bytes) and tokenizer_bpe1024.json")
