#!/usr/bin/env python3
"""Export one encoder-frame fixture and Python-oracle scores for Swift parity tests."""
import json, runpy, struct
from pathlib import Path
import numpy as np

root = Path(__file__).resolve().parents[1]
out_dir = root / "build" / "acoustic-fixture"
out_dir.mkdir(parents=True, exist_ok=True)
ns = runpy.run_path(str(root / "scripts" / "tdt_score.py"))
T2 = lambda s, k=2: " ".join([s] * k)
FULL = "استغفر الله العظيم ان الله غفور رحيم"
FALSE = "غفور استغفر الله العظيم الا الله"
r, d, E, greedy = ns["segment_E"]("22-59-08Z", 59.95)
lg, _ = ns["loglik"](E, greedy)
hyps = []
for name, text in [
    ("greedy", greedy),
    ("full-custom-x2", T2(FULL, 2)),
    ("false-rotation-x2", T2(FALSE, 2)),
    ("subhanallah-x2", T2("سبحان الله", 2)),
]:
    ll, u = ns["loglik"](E, text)
    hyps.append({
        "name": name,
        "text": text,
        "token_ids": ns["tok"].encode(text).ids,
        "python_loglik": ll,
        "python_tokens": u,
        "python_delta_vs_greedy": ll - lg,
    })
bin_name = "encoder-22-59-59.95.f32"
E.astype("<f4").tofile(out_dir / bin_name)
fixture = {
    "session": "22-59-08Z",
    "segment_time": 59.95,
    "greedy_text": greedy,
    "encoder_bin": bin_name,
    "encoder_frame_count": int(E.shape[0]),
    "encoder_dimension": int(E.shape[1]),
    "hypotheses": hyps,
}
(out_dir / "fixture.json").write_text(json.dumps(fixture, ensure_ascii=False, indent=2))
print(out_dir / "fixture.json")
for h in hyps: print(h["name"], h["python_loglik"], h["python_delta_vs_greedy"])
