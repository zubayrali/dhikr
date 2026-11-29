#!/usr/bin/env python3
"""Phase 1 acoustic-decision stability across ±1 LSB noise seeds.

Runs the eval-only PIPELINE_ACOUSTIC_CASES hook on selected real recordings and
compares key margins/counts. This does not judge text-pipeline counts; it tests
whether the acoustic comparisons themselves flip for inaudible perturbations.
"""
import json, os, re, struct, subprocess, tempfile, shutil, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np

ROOT = os.path.expanduser("~/Library/Application Support/Dhikr/eval-set")
BIN = ".build/evalharness/pipeline_eval"
CASES = "eval/harness/acoustic_pipeline_cases.json"
SIDS = sys.argv[1].split(",") if len(sys.argv) > 1 else ["22-59-08Z", "22-53-36Z", "22-44-48Z", "06-45-11Z"]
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

def exacts(out, seg):
    pat = rf"^ACOUSTIC_EXACT segment={seg} ([^=]+)=(-?\d+\.\d+)"
    return {m.group(1): float(m.group(2)) for m in re.finditer(pat, out, re.M)}

def loops(out, seg):
    pat = rf"^ACOUSTIC_LOOP_EXACT segment={seg} ([^=]+)=(-?\d+\.\d+) count=(\d+)"
    return {m.group(1): (float(m.group(2)), int(m.group(3))) for m in re.finditer(pat, out, re.M)}

def coverage(out, seg):
    pat = rf"^ACOUSTIC_COVERAGE segment={seg} ([^=]+)=(-?\d+\.\d+) count=(\d+)"
    return {m.group(1): (float(m.group(2)), int(m.group(3))) for m in re.finditer(pat, out, re.M)}

def summarize(sid, out):
    rows = []
    if sid == "22-59-08Z":
        for seg in range(5):
            x = exacts(out, seg); l = loops(out, seg)
            c = coverage(out, seg)
            if c:
                margin = c.get('custom-full', (0, 0))[0] - c.get('false-rotation', (0, 0))[0]
                rows.append(f"seg{seg} coverageMargin={margin:.1f} count={c.get('custom-full', (0,0))[1]}")
    elif sid == "22-53-36Z":
        for seg in range(2):
            x = exacts(out, seg); l = loops(out, seg)
            if x:
                c = coverage(out, seg)
                cm = c.get('nasir-full', (0,0))[0] - c.get('hasbunallah', (0,0))[0]
                rows.append(f"seg{seg} coverageNasirHasbuna={cm:.1f} count={c.get('nasir-full',(0,0))[1]}")
    elif sid == "22-44-48Z":
        pairs = []
        for seg in range(7):
            x = exacts(out, seg); l = loops(out, seg)
            if x:
                c = coverage(out, seg)
                cm = c.get('subhan',(0,0))[0] - c.get('bukhari',(0,0))[0]
                pairs.append(f"seg{seg} coverageSub-Bukh={cm:.1f}")
        rows = pairs
    elif sid == "06-45-11Z":
        x = exacts(out, 5); l = loops(out, 5)
        rows.append(f"tahlilCount={l.get('tahlil',(0,0))[1]} tahlil7-istig7={x.get('tahlil-x7',0)-x.get('istighfar-negative-x7',0):.1f}")
    return " ".join(rows)

def one(job):
    sid, seed, path = job
    env = dict(os.environ, PIPELINE_USER_LIBRARY="1", PIPELINE_ACOUSTIC_CASES=CASES, LC_ALL="en_US.UTF-8")
    proc = subprocess.run([BIN, path, "freeform"], capture_output=True, text=True, env=env)
    return sid, seed, proc.stdout

tmp = tempfile.mkdtemp(prefix="acoustic-noise-")
try:
    jobs = []
    for sid in SIDS:
        wav = os.path.join(ROOT, f"session-2026-11-28T{sid}.wav")
        jobs.append((sid, 0, wav))
        for seed in range(1, SEEDS + 1): jobs.append((sid, seed, dithered_copy(wav, seed, tmp)))
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(one, jobs))
finally:
    shutil.rmtree(tmp, ignore_errors=True)

by = {}
for sid, seed, out in results: by.setdefault(sid, {})[seed] = out
for sid in SIDS:
    print(f"## {sid}")
    for seed in sorted(by.get(sid, {})):
        print(f"seed{seed}: {summarize(sid, by[sid][seed])}")
