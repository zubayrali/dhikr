#!/usr/bin/env python3
"""Shadow-verification stability across ±1 LSB noise seeds.

Runs pipeline_eval with PIPELINE_ACOUSTIC_VERIFY=1 on the original recording plus
dithered copies and reports nullMargin per segment/candidate. Tests whether the
verify-before-commit evidence flips under inaudible perturbation.
"""
import os, re, struct, subprocess, tempfile, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np

ROOT = os.path.expanduser("~/Library/Application Support/Dhikr/eval-set")
BIN = ".build/evalharness/pipeline_eval"
CASES = "eval/harness/acoustic_pipeline_cases.json"
SIDS = sys.argv[1].split(",") if len(sys.argv) > 1 else ["22-53-36Z", "22-44-48Z", "22-59-08Z"]
SEEDS = int(sys.argv[2]) if len(sys.argv) > 2 else 2

def dithered_copy(src, seed, tmp):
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

def verdicts(out):
    pat = r"^ACOUSTIC_VERIFY seg=(\d+) candidate=(\S+) source=(\S+) intervals=(\d+) score=(-?\d+\.\d+) count=(\d+) abest=(\d+) null=(-?\d+\.\d+) nullMargin=(-?\d+\.\d+)"
    rows = {}
    for m in re.finditer(pat, out, re.M):
        seg = int(m.group(1)); cand = m.group(2); src = m.group(3)
        rows.setdefault(seg, []).append((cand, src, float(m.group(9)), int(m.group(6)), int(m.group(4))))
    return rows

def one(job):
    sid, seed, path = job
    env = dict(os.environ, PIPELINE_USER_LIBRARY="1", PIPELINE_ACOUSTIC_CASES=CASES,
               PIPELINE_ACOUSTIC_VERIFY="1", LC_ALL="en_US.UTF-8")
    out = subprocess.run([BIN, path, "freeform"], capture_output=True, text=True, env=env, timeout=600).stdout
    return sid, seed, verdicts(out)

def main():
    jobs = []
    tmp = tempfile.mkdtemp(prefix="verify-noise-")
    for sid in SIDS:
        src = None
        for f in os.listdir(ROOT):
            if sid in f and f.endswith(".wav") and "-d" not in f:
                src = os.path.join(ROOT, f); break
        if not src:
            print(f"## {sid}: missing wav"); continue
        jobs.append((sid, "orig", src))
        for seed in range(SEEDS):
            jobs.append((sid, f"d{seed}", dithered_copy(src, 1000 + seed, tmp)))
    results = {}
    with ThreadPoolExecutor(max_workers=4) as pool:
        for sid, seed, rows in pool.map(one, jobs):
            results[(sid, seed)] = rows
    for sid in SIDS:
        print(f"## {sid}")
        seeds = [s for (sd, s) in results if sd == sid]
        for seed in sorted(seeds, key=lambda x: (x != "orig", x)):
            rows = results[(sid, seed)]
            parts = []
            for seg in sorted(rows):
                for cand, src, nm, count, intervals in rows[seg]:
                    if src == "decoded":
                        parts.append(f"seg{seg}/{cand}={nm:+.1f}(x{count})")
            print(f"  {seed}: " + " ".join(parts))

main()
