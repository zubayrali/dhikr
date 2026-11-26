#!/usr/bin/env python3
"""Build a deterministic latency corpus in .build/evalharness/latency.

One trimmed TTS repetition is concatenated ten times with 150ms micro-gaps,
so repetition end times are exact by construction while the whole chain stays
inside one continuous speech segment (800ms hangover).
"""
import array
import json
import subprocess
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".build" / "evalharness" / "latency"
OUT.mkdir(parents=True, exist_ok=True)
rep_aiff = OUT / "subhanallah-rep.aiff"
rep_wav = OUT / "subhanallah-rep.wav"
out_wav = OUT / "subhanallah-latency-x10.wav"
out_json = OUT / "subhanallah-latency-x10.json"

if not rep_wav.exists():
    subprocess.run(
        ["say", "-v", "Majed", "-r", "190", "-o", str(rep_aiff), "سبحان الله"],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    subprocess.run(
        ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(rep_aiff), str(rep_wav)],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

with wave.open(str(rep_wav), "rb") as r:
    if r.getframerate() != 16000 or r.getnchannels() != 1 or r.getsampwidth() != 2:
        raise SystemExit("reference repetition has unexpected format")
    rep = array.array("h")
    rep.frombytes(r.readframes(r.getnframes()))

# Trim digital silence/near-silence. Keep 24ms padding on both sides so plosive
# edges are not clipped; the padding is small compared with the latency budget.
threshold = 120
first = next((i for i, x in enumerate(rep) if abs(x) > threshold), 0)
last = next((i for i in range(len(rep) - 1, -1, -1) if abs(rep[i]) > threshold), len(rep) - 1)
pad = int(0.024 * 16000)
first = max(0, first - pad)
last = min(len(rep) - 1, last + pad)
rep = rep[first : last + 1]
if len(rep) < 1600:
    raise SystemExit(f"reference repetition too short after trimming: {len(rep)} samples")

rate = 16000
gap = array.array("h", [0] * int(0.150 * rate))
leading = array.array("h", [0] * int(0.200 * rate))
trailing = array.array("h", [0] * int(1.000 * rate))
combined = array.array("h", leading)
ends = []
for _ in range(10):
    combined.extend(rep)
    ends.append(len(combined) / rate)
    combined.extend(gap)
combined.extend(trailing)

with wave.open(str(out_wav), "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(rate)
    w.writeframes(combined.tobytes())

out_json.write_text(json.dumps({"repetitionEndTimes": ends}, indent=2) + "\n")
print(f"{out_wav} {len(combined)/rate:.2f}s repetition={len(rep)/rate:.2f}s")
