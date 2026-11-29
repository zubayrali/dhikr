"""Exact TDT log-likelihood of arbitrary texts under Nawah (ONNX fp32 reference).

Phase 1 oracle for the acoustic verifier (spec:
docs/superpowers/specs/2026-11-28-acoustic-verification-design.md). Sums over all
alignments, so it answers "how well does this audio support this text" for any
candidate, unlike greedy decoding which keeps one token per step.

Usage (from eval/nawah-coreml):
  .venv/bin/python -I scripts/tdt_score.py scripts/tdt_score_cases_2026-11-28.py
The cases file is exec'd with this module's helpers in scope (rep, loglik, ...).

Caveats: fp32 ONNX, not the bundled fp16 CoreML; static gain to RMS 0.07 stands in
for streaming AGC; loop hypotheses have no partial-phrase entry/exit, which hurts
forced-cap segments that start or end mid-phrase.
"""
import difflib, json, os, sys
import numpy as np, onnxruntime as ort, soundfile as sf, torch, torchaudio
from tokenizers import Tokenizer

M = os.path.join(os.path.dirname(__file__), "..", "models", "onnx-repo") + "/"
REC = os.path.expanduser("~/Library/Application Support/Dhikr/eval-set/session-2026-11-28T")
so = ort.SessionOptions(); so.log_severity_level = 3
enc_s = ort.InferenceSession(M + "encoder.onnx", so, providers=["CPUExecutionProvider"])
dec_s = ort.InferenceSession(M + "decoder.onnx", so, providers=["CPUExecutionProvider"])
joi_s = ort.InferenceSession(M + "joiner.onnx", so, providers=["CPUExecutionProvider"])
tok = Tokenizer.from_file(M + "tokenizer_bpe1024.json")
cfg = json.load(open(M + "config.json")); I2T = cfg["id_to_token"]; D = cfg["durations"]
dec_tok_type = np.int64 if "int64" in dec_s.get_inputs()[0].type else np.int32

def load(sess):  # int16 (pre-2026-11-28) or float32 recordings
    return sf.read(REC + sess + ".wav", dtype="float32")[0]

def gain(seg):
    rms = np.sqrt((seg ** 2).mean()) + 1e-9
    return seg * min(0.07 / rms, 15.85)  # static stand-in for streaming AGC

def encode(seg):
    f = torchaudio.compliance.kaldi.fbank(torch.from_numpy(seg).unsqueeze(0) * 32768, num_mel_bins=128,
        frame_length=25, frame_shift=10, window_type="povey", preemphasis_coefficient=0.97,
        remove_dc_offset=True, snip_edges=False, dither=0.0)
    return enc_s.run(None, {"features": f.T.unsqueeze(0).numpy().astype(np.float32)})[0][0]

def dec_step(token, h, c):
    p, h, c = dec_s.run(None, {"token": np.array([[token]], dtype=dec_tok_type), "h": h, "c": c})
    return p, h, c

def joint(e, p):  # joiner = Linear(tanh(enc + pred)) -> 1024 token + 5 duration logits
    l = joi_s.run(None, {"enc": e[None].astype(np.float32), "pred": p})[0][0]
    t, d = l[:1024], l[1024:]
    return t - np.logaddexp.reduce(t), d - np.logaddexp.reduce(d)

def greedy(E):  # mirrors NawahCoreMLTranscriber's greedy TDT loop
    h = c = np.zeros((2, 1, 320), np.float32); p, h1, c1 = dec_step(0, h, c); out = []; t = 0; sym = 0
    while t < len(E):
        lt, ld = joint(E[t], p); k = int(lt.argmax()); d = D[int(ld.argmax())]
        if k == 0: t += max(d, 1); sym = 0
        else:
            out.append(k); p, h, c = dec_step(k, h1, c1); h1, c1 = h, c; sym += 1; t += d
            if d == 0 and sym >= 10: t += 1; sym = 0
    return "".join(I2T[i] for i in out).replace("▁", " ").strip()

def loglik(E, text):
    """log P(text | audio), summed over all TDT alignments. Blank must advance time;
    the path must end on a blank landing at or beyond the last frame."""
    ids = tok.encode(text).ids; U = len(ids); T = len(E)
    preds = []; h = c = np.zeros((2, 1, 320), np.float32); p, h, c = dec_step(0, h, c); preds.append(p)
    for y in ids: p, h, c = dec_step(y, h, c); preds.append(p)
    A = np.full((T + 1, U + 1), -np.inf); A[0, 0] = 0.0; final = -np.inf
    for t in range(T):
        for u in range(U + 1):
            a = A[t, u]
            if a == -np.inf: continue
            lt, ld = joint(E[t], preds[u])
            for di, d in enumerate(D):
                if d > 0:
                    nt = t + d
                    if nt < T: A[nt, u] = np.logaddexp(A[nt, u], a + lt[0] + ld[di])
                    elif u == U: final = np.logaddexp(final, a + lt[0] + ld[di])
                if u < U and t + d < T:
                    A[t + d, u + 1] = np.logaddexp(A[t + d, u + 1], a + lt[ids[u]] + ld[di])
    return final, U

def segment_E(sess, t):
    """Encoder output for the segment logged at time t. Uses the logged
    range=START-END when present (recordings from 2026-11-28 on); older logs lag
    the audio by up to ~3s, so search the offset that best reproduces the logged
    transcript."""
    rows = [json.loads(l) for l in open(REC + sess + ".jsonl")]
    i = next(i for i, r in enumerate(rows) if r["kind"] == "segment" and abs(r["t"] - t) < 0.02)
    ref = next(x["detail"] for x in rows[i:] if x["kind"] == "transcript")
    a = load(sess)
    if "range=" in rows[i]["detail"]:
        s, e = map(int, rows[i]["detail"].split("range=")[1].split("-"))
        E = encode(gain(a[s:e])); g = greedy(E)
        return difflib.SequenceMatcher(None, g, ref).ratio(), 0.0, E, g
    n = int(rows[i]["detail"].split()[0]); best = None
    for k in range(-20, 3):
        end = int((t + k * 0.25) * 16000)
        E = encode(gain(a[max(0, end - n):end])); g = greedy(E)
        r = difflib.SequenceMatcher(None, g, ref).ratio()
        if best is None or r > best[0]: best = (r, k * 0.25, E, g)
    return best

def rep(sess, t, hyps, loop=None):
    """Print LL of each (name, text) hypothesis relative to the greedy transcript;
    with loop=(phrase, lo, hi) also the best repetition count of phrase."""
    r, d, E, g = segment_E(sess, t); lg, _ = loglik(E, g)
    print(f"\n### {sess} seg@{t}s offset {d:+.2f}s match={r:.2f} T={len(E)}\n    greedy: {g}")
    for name, text in [("greedy (1-best text)", g)] + hyps:
        ll, U = loglik(E, text); print(f"  {name:26s} LL={ll:8.2f}  Δ={ll - lg:7.2f}  ({U} tok)")
    if loop:
        phrase, lo, hi = loop
        rows = [(k, loglik(E, " ".join([phrase] * k))[0]) for k in range(lo, hi + 1)]
        b = max(rows, key=lambda x: x[1])
        print(f"  loop '{phrase}': best n={b[0]} Δ={b[1] - lg:.2f} | " + " ".join(f"{k}:{v - lg:.0f}" for k, v in rows))

if __name__ == "__main__":
    exec(open(sys.argv[1]).read())
