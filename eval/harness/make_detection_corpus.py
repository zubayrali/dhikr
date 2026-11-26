#!/usr/bin/env python3
"""Detection corpus for the free-form validation suites (spec section 8).

Deterministic concatenation of trimmed single TTS repetitions with exact gaps —
same technique as the latency corpus. All output under .build so the source
corpus stays clean. Cases:

  straddle-x30:    subhanallah x10 -> alhamdulillah x10 -> allahuakbar x10,
                   150ms gaps THROUGHOUT (no pause at the switch points) —
                   the no-pause straddle suite
  wabihamdih-x10:  subhanallahi wa bihamdih x10 — prefix-collision positive
  bukhari-x10:     the Bukhari compound x10 — must total 10, never 20
  baqiyat-x10:     the baqiyat compound x10 — must total 10, never 40
  quran-negative:  Fatiha + 21:87 + Ayat al-Kursi — must open ZERO blocks
                   (TTS flat reading is the floor; real recitation is stronger
                   evidence gathered later per spec)
  english-negative: English speech — zero blocks
"""
import array
import subprocess
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".build" / "evalharness" / "detection"
OUT.mkdir(parents=True, exist_ok=True)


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
        a = array.array("h")
        a.frombytes(r.readframes(r.getnframes()))
    return a


def trim(samples, threshold=120):
    first = next((i for i, x in enumerate(samples) if abs(x) > threshold), 0)
    last = next((i for i in range(len(samples) - 1, -1, -1) if abs(samples[i]) > threshold), len(samples) - 1)
    pad = int(0.024 * 16000)
    return samples[max(0, first - pad): min(len(samples) - 1, last + pad) + 1]


def write(name, samples):
    dst = OUT / f"{name}.wav"
    with wave.open(str(dst), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(samples.tobytes())
    print(f"{name}: {len(samples)/16000:.1f}s")


GAP = array.array("h", bytes(int(0.150 * 16000) * 2))  # 150ms silence


def chain(phrases_reps):
    """phrases_reps: list of (reference samples, count). Concatenate with 150ms gaps."""
    out = array.array("h")
    for rep, count in phrases_reps:
        for _ in range(count):
            out.extend(rep)
            out.extend(GAP)
    return out


# single trimmed reference reps, one per phrase
refs = {}
for key, text in {
    "subhanallah": "سبحان الله",
    "alhamdulillah": "الحمد لله",
    "allahuakbar": "الله أكبر",
    "wabihamdih": "سبحان الله وبحمده",
    "bukhari": "سبحان الله وبحمده سبحان الله العظيم",
    "baqiyat": "سبحان الله والحمد لله ولا إله إلا الله والله أكبر",
    "alazim": "أستغفر الله العظيم",
    "alazimfull": "أستغفر الله العظيم وأتوب إليه",
}.items():
    refs[key] = trim(load(tts(text, f"ref-{key}")))

write("straddle-x30", chain([(refs["subhanallah"], 10), (refs["alhamdulillah"], 10), (refs["allahuakbar"], 10)]))
write("wabihamdih-x10", chain([(refs["wabihamdih"], 10)]))
write("bukhari-x10", chain([(refs["bukhari"], 10)]))
write("baqiyat-x10", chain([(refs["baqiyat"], 10)]))
# family-variant collision: every rep contains perfect-prefix istighfar, yet all
# attribution must land on istighfar-alazim — suffix verification's live-fire case
write("alazim-x5", chain([(refs["alazim"], 5)]))
# reverse direction: full-form reps must not leak into the plain prefix entry
write("alazim-full-x5", chain([(refs["alazimfull"], 5)]))

# negatives: continuous TTS of quranic recitation text + english
quran = ("بسم الله الرحمن الرحيم الحمد لله رب العالمين الرحمن الرحيم مالك يوم الدين "
         "إياك نعبد وإياك نستعين اهدنا الصراط المستقيم صراط الذين أنعمت عليهم غير المغضوب عليهم ولا الضالين. "
         "لا إله إلا أنت سبحانك إني كنت من الظالمين. "
         "الله لا إله إلا هو الحي القيوم لا تأخذه سنة ولا نوم له ما في السماوات وما في الأرض")
write("quran-negative", load(tts(quran, "quran-raw", rate=150)))
write("english-negative", load(tts("The quick brown fox jumps over the lazy dog. "
                                   "Please remember to pick up groceries on the way home tonight.",
                                   "english-raw")))
