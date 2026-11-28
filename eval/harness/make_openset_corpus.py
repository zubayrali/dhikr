#!/usr/bin/env python3
"""Open-set repetition-mining corpus (spec §4.1).

Deterministic concatenation of trimmed single TTS repetitions with exact gaps —
same technique as the detection and latency corpora. All output lives under
.build/evalharness/openset so git stays clean. These WAVs are scaffolding for
transcript inspection in Phase 1 and become permanent gates in Phase 3.
"""
import array
import subprocess
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".build" / "evalharness" / "openset"
OUT.mkdir(parents=True, exist_ok=True)
RATE = 16000


def tts(text, name, rate=170):
    aiff = OUT / f"{name}.aiff"
    wav = OUT / f"{name}.wav"
    subprocess.run(["say", "-v", "Majed", "-r", str(rate), "-o", str(aiff), text],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return wav


def load(wav):
    with wave.open(str(wav), "rb") as r:
        if r.getframerate() != RATE or r.getnchannels() != 1 or r.getsampwidth() != 2:
            raise SystemExit(f"{wav}: unexpected format")
        samples = array.array("h")
        samples.frombytes(r.readframes(r.getnframes()))
    return samples


def trim(samples, threshold=120):
    first = next((i for i, x in enumerate(samples) if abs(x) > threshold), 0)
    last = next((i for i in range(len(samples) - 1, -1, -1) if abs(samples[i]) > threshold), len(samples) - 1)
    pad = int(0.024 * RATE)
    return samples[max(0, first - pad): min(len(samples) - 1, last + pad) + 1]


def silence(ms):
    return array.array("h", bytes(int(ms / 1000 * RATE) * 2))


def attenuate(samples, scale):
    return array.array("h", (max(-32768, min(32767, round(x * scale))) for x in samples))


def write(name, samples):
    dst = OUT / f"{name}.wav"
    with wave.open(str(dst), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(samples.tobytes())
    print(f"{name}: {len(samples)/RATE:.1f}s")


def chain(phrases_reps, gap_ms=150):
    """phrases_reps: list of (reference samples, count), joined with exact gaps."""
    gap = silence(gap_ms)
    out = array.array("h")
    for rep, count in phrases_reps:
        for _ in range(count):
            out.extend(rep)
            out.extend(gap)
    return out


# Single trimmed reference reps, one per phrase. rabbi zidni and dhun-nun are
# deliberately absent from the closed-set library; superphrase contains the
# library prefix subhanallah but is a genuinely longer form.
refs = {}
for key, text in {
    "rabbi-zidni": "رب زدني علما",
    "dhun-nun": "لا إله إلا أنت سبحانك إني كنت من الظالمين",
    "subhanallah": "سبحان الله",
    "alhamdulillah": "الحمد لله",
    "superphrase": "سبحان الله عدد ما خلق في السماء",
    "istighfar-ghafur": "استغفر الله العظيم ان الله غفور رحيم",
    "istighfar-ghafur-waw": "واستغفر الله العظيم ان الله غفور رحيم",
    "istighfar-ghafur-short": "استغفر الله العظيم ان الله غفور",
    "refrain": "في ذلك اليوم",
}.items():
    refs[key] = trim(load(tts(text, f"ref-{key}")))

rabbi_x10 = chain([(refs["rabbi-zidni"], 10)])
write("rabbi-zidni-x10", rabbi_x10)
write("rabbi-zidni-x10-minus46db", attenuate(rabbi_x10, 0.005))

dhun_x10 = chain([(refs["dhun-nun"], 10)])
write("dhun-nun-x10", dhun_x10)
write("dhun-nun-x10-minus46db", attenuate(dhun_x10, 0.005))

# 1.5s silence gaps are longer than the segmenter hangover, forcing each rep
# into its own VAD segment. This is the cross-segment continuity case.
write("paused-unknown-x6", chain([(refs["rabbi-zidni"], 6)], gap_ms=1500))

write(
    "straddle-lib-to-unknown",
    chain([
        (refs["subhanallah"], 6),
        (refs["rabbi-zidni"], 8),
        (refs["alhamdulillah"], 6),
    ]),
)

write("superphrase-collision-x8", chain([(refs["superphrase"], 8)]))

# Discovery-quality regressions: gapless fundamental-period enforcement,
# conjunction rotation, and blurred-at-birth self-correction.
write("runon-clean-x10", chain([(refs["istighfar-ghafur"], 10)], gap_ms=100))
rotation_pairs = array.array("h")
for _ in range(4):
    rotation_pairs.extend(refs["istighfar-ghafur-waw"])
    rotation_pairs.extend(silence(100))
    rotation_pairs.extend(refs["istighfar-ghafur"])
    rotation_pairs.extend(silence(100))
write("rotation-waw-x8", rotation_pairs)
blurred_birth = array.array("h")
for _ in range(2):
    blurred_birth.extend(refs["istighfar-ghafur-short"])
    blurred_birth.extend(silence(100))
for _ in range(8):
    blurred_birth.extend(refs["istighfar-ghafur"])
    blurred_birth.extend(silence(100))
write("blurred-first-reps-x10", blurred_birth)

# Casual multi-sentence Arabic containing natural repeated fillers. The fillers
# recur at most twice and inside non-repetitive prose; repetition mining must
# not mistake conversation for a litany.
conversation = (
    "يعني أنا كنت أفكر نروح اليوم للسوق بعد العصر. "
    "والله إذا عندك وقت نطلع مع بعض ونرجع قبل المغرب. "
    "يعني ما فيه شيء مهم، بس نشتري خبز ونرجع. "
    "إن شاء الله يكون الطريق سالك، وبعدها نتصل بأم علي. "
    "والله إذا زحمة نرجع بكرة الصبح إن شاء الله."
)
write("arabic-conversation-negative", load(tts(conversation, "arabic-conversation-raw", rate=150)))

# A three-word conversational phrase recurs, but with more than ten seconds of
# intervening prose. This isolates the distant-refrain guard from the adjacent
# repetition structure the miner is supposed to detect.
filler_sentences = [
    "خرجنا من البيت في الصباح، وكان الجو هادئا والطريق طويلا.",
    "تكلمنا عن الدراسة والعمل، وعن الأصدقاء الذين لم نرهم منذ سنوات.",
    "بعد ذلك توقفنا عند مقهى صغير، وشربنا الشاي قبل أن نكمل الطريق.",
    "ثم مررنا على المكتبة لأن أخي كان يريد كتابا عن تاريخ المدينة.",
]
fillers = [trim(load(tts(text, f"refrain-filler-{i}", rate=150))) for i, text in enumerate(filler_sentences)]
prose_gap = silence(350)
refrain_out = array.array("h")
refrain_out.extend(refs["refrain"])
first_refrain_end = len(refrain_out) / RATE
refrain_out.extend(prose_gap)
for filler in fillers:
    refrain_out.extend(filler)
    refrain_out.extend(prose_gap)
second_refrain_start = len(refrain_out) / RATE
refrain_out.extend(refs["refrain"])
refrain_out.extend(silence(500))
separation = second_refrain_start - first_refrain_end
if separation < 10.0:
    raise SystemExit(f"refrain separation too short: {separation:.2f}s")
write("arabic-refrain-negative", refrain_out)
print(f"arabic-refrain-negative separation: {separation:.1f}s")
