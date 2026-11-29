#!/usr/bin/env python3
"""Score the pipeline against ground truth for real session recordings.

The manifest and the recordings it lists live OUTSIDE git (personal audio):
  ~/Library/Application Support/Dhikr/eval-set/ground-truth.json
  ~/Library/Application Support/Dhikr/eval-set/session-*.wav
(eval-set/ is separate from recordings/, which the app prunes to the newest 10.)

Manifest: { "<recording stem>": { "mode": "freeform" | "<dhikrId>",
             "blocks": [ {"dhikr": id | "discovered", "count": n | [min, max] | null} ],
             "verified": bool, "notes": str } }
"blocks" is the expected block sequence; "discovered" matches any discovered-* id.

Each recording is replayed as recorded plus --seeds copies with ±1 LSB of added
noise (inaudible, ~-90 dB). Measured 2026-11-28: noise that small flips counts on
most recordings, so one replay is one sample of a spread. Report ranges, and only
call a change an improvement when it moves the whole range.

Usage: eval/harness/real-scoreboard.py [--bin path/to/pipeline_eval] [--seeds 4] [--manifest path]
"""
import argparse, json, os, re, shutil, struct, subprocess, tempfile
from concurrent.futures import ThreadPoolExecutor
import numpy as np

EVAL_SET = os.path.expanduser("~/Library/Application Support/Dhikr/eval-set")
ap = argparse.ArgumentParser()
ap.add_argument("--bin", default=".build/evalharness/pipeline_eval")
ap.add_argument("--manifest", default=os.path.join(EVAL_SET, "ground-truth.json"))
ap.add_argument("--seeds", type=int, default=4, help="noise-perturbed replays per recording (0 = original only)")
ap.add_argument("--workers", type=int, default=6)
args = ap.parse_args()
manifest = json.load(open(args.manifest))
root = os.path.dirname(args.manifest)
env = dict(os.environ, LC_ALL="en_US.UTF-8", PIPELINE_USER_LIBRARY="1")
tmp = tempfile.mkdtemp(prefix="scoreboard-")

def dithered_copy(src, seed):
    """Same file with ±1 LSB noise (int16) or ±1/32768 (float32) on every sample."""
    raw = bytearray(open(src, "rb").read()); off = 12; fmt = None
    while off + 8 <= len(raw):
        cid, size = raw[off:off + 4], struct.unpack_from("<I", raw, off + 4)[0]
        if cid == b"fmt ": fmt = struct.unpack_from("<H", raw, off + 8)[0]
        if cid == b"data":
            noise = np.random.default_rng(seed).integers(-1, 2, size // (2 if fmt == 1 else 4))
            if fmt == 1:
                x = np.frombuffer(bytes(raw[off + 8:off + 8 + size]), "<i2").astype(np.int32) + noise
                raw[off + 8:off + 8 + size] = np.clip(x, -32768, 32767).astype("<i2").tobytes()
            else:
                x = np.frombuffer(bytes(raw[off + 8:off + 8 + size]), "<f4") + noise.astype(np.float32) / 32768
                raw[off + 8:off + 8 + size] = x.astype("<f4").tobytes()
        off += 8 + size + (size & 1)
    dst = os.path.join(tmp, f"{os.path.basename(src)[:-4]}-d{seed}.wav")
    open(dst, "wb").write(raw)
    return dst

def replay(job):
    stem, run, path, mode = job
    out = subprocess.run([args.bin, path, mode], capture_output=True, text=True, env=env).stdout
    if mode != "freeform":
        m = re.search(r"^COUNT: (\d+)", out, re.M)
        return stem, run, [(mode, int(m.group(1)) if m else 0)]
    blocks = re.findall(r"^BLOCK: (\S+) count=(\d+)", out, re.M)
    return stem, run, [("discovered" if d.startswith("discovered-") else d, int(c)) for d, c in blocks]

def in_range(actual, want):
    lo, hi = (want, want) if isinstance(want, int) else want
    return lo <= actual <= hi

def add(a, c):  # sum two expected counts (int or [lo, hi])
    lo = (a if isinstance(a, int) else a[0]) + (c if isinstance(c, int) else c[0])
    hi = (a if isinstance(a, int) else a[1]) + (c if isinstance(c, int) else c[1])
    return lo if lo == hi else [lo, hi]

def span(vals):
    return f"{min(vals)}" if min(vals) == max(vals) else f"{min(vals)}–{max(vals)}"

def short(d):
    return d[:15] if d.startswith("custom-") else d

try:
    jobs = []
    for stem, spec in manifest.items():
        wav = os.path.join(root, stem + ".wav")
        jobs.append((stem, 0, wav, spec["mode"]))
        jobs += [(stem, s, dithered_copy(wav, s), spec["mode"]) for s in range(1, args.seeds + 1)]
    with ThreadPoolExecutor(args.workers) as pool:
        results = {}
        for stem, run, blocks in pool.map(replay, jobs):
            results.setdefault(stem, {})[run] = blocks
finally:
    shutil.rmtree(tmp, ignore_errors=True)

runs = range(args.seeds + 1)
per_run = {r: {"blocks": 0, "spurious": 0, "ok": 0, "checked": 0} for r in runs}
exp_blocks = 0
for stem, spec in manifest.items():
    want, expected_ids = {}, {b["dhikr"] for b in spec["blocks"]}
    for b in spec["blocks"]:
        d, c = b["dhikr"], b["count"]
        want[d] = None if c is None or (d in want and want[d] is None) else (add(want[d], c) if d in want else c)
    exp_blocks += len(spec["blocks"])
    totals = {}
    for r in runs:
        t = {}
        for d, c in results[stem][r]: t[d] = t.get(d, 0) + c
        totals[r] = t
        per_run[r]["blocks"] += len(results[stem][r])
        per_run[r]["spurious"] += sum(c for d, c in t.items() if d not in expected_ids)
        for d, w in want.items():
            if w is not None:
                per_run[r]["checked"] += 1; per_run[r]["ok"] += in_range(t.get(d, 0), w)
    cols = []
    for d, w in want.items():
        vals = [totals[r].get(d, 0) for r in runs]
        tag = "" if w is None else f" {sum(in_range(v, w) for v in vals)}/{len(vals)}ok"
        cols.append(f"{short(d)}={span(vals)}/{w if w is not None else '?'}{tag}")
    spurious = sorted({d for r in runs for d in totals[r] if d not in expected_ids})
    sp = "  SPURIOUS " + " ".join(f"{short(d)}={span([totals[r].get(d, 0) for r in runs])}" for d in spurious) if spurious else ""
    nblocks = [len(results[stem][r]) for r in runs]
    print(f"{stem[8:]}  blocks {span(nblocks)}/{len(spec['blocks'])}  " + "  ".join(cols) + sp
          + ("" if spec.get("verified") else "  (unverified)"))

def summary(key):
    vals = [per_run[r][key] for r in runs]
    return f"{sum(vals) / len(vals):.1f} ({span(vals)})"
print(f"\nSUMMARY over {len(runs)} runs (recorded + {args.seeds} noise seeds): blocks {summary('blocks')} vs {exp_blocks} expected"
      f"  spurious reps {summary('spurious')}  counts in range {summary('ok')} of {per_run[0]['checked']}")
