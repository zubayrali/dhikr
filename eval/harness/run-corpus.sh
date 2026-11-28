#!/bin/bash
# Full-corpus validation: every case in the manifest through the real pipeline.
cd "$(dirname "$0")/../.."
# Label-length gates use ${#var}; under a C/unset locale bash counts UTF-8 BYTES,
# doubling Arabic lengths (36-char label measured 66 → false FAIL). Pin UTF-8.
export LC_ALL=en_US.UTF-8
BIN=.build/evalharness/pipeline_eval
pass=0; fail=0
for case in "subhanallah-x10 subhanallah 10" "alhamdulillah-x10 alhamdulillah 10" "allahuakbar-x10 allahuakbar 10" "subhanallah-fast-x15 subhanallah 15" "negative-news subhanallah 0" "istighfar-x10 istighfar 10" "salawat-x10 salawat 10"; do
  set -- $case
  result=$($BIN "eval/corpus/out/$1.wav" "$2" "$3" 2>/dev/null | grep -oE "(PASS|FAIL)$")
  echo "$1: $result"
  [ "$result" = "PASS" ] && pass=$((pass+1)) || fail=$((fail+1))
done
# Permanent low-volume regression: the original istighfar corpus attenuated to
# -54dB (RMS ~0.00025). Energy VAD cannot segment it at all; Silero+AGC must
# still recover all 10. Generated under .build so the source corpus stays clean.
quiet=.build/evalharness/istighfar-x10-minus54db.wav
python3 - <<'PYGEN'
import array
import wave
from pathlib import Path

src = Path('eval/corpus/out/istighfar-x10.wav')
dst = Path('.build/evalharness/istighfar-x10-minus54db.wav')
dst.parent.mkdir(parents=True, exist_ok=True)
with wave.open(str(src), 'rb') as r:
    params = r.getparams()
    samples = array.array('h')
    samples.frombytes(r.readframes(r.getnframes()))
scaled = array.array('h', (max(-32768, min(32767, round(x * 0.002))) for x in samples))
with wave.open(str(dst), 'wb') as w:
    w.setparams(params)
    w.writeframes(scaled.tobytes())
PYGEN
result=$($BIN "$quiet" istighfar 10 2>/dev/null | grep -oE "(PASS|FAIL)$")
echo "istighfar-x10-minus54db: $result"
[ "$result" = "PASS" ] && pass=$((pass+1)) || fail=$((fail+1))

# Deterministic live-count latency case: one trimmed TTS repetition concatenated
# with exact boundary timestamps. Count accuracy still gates PASS/FAIL; latency
# distribution is printed as the mission's compass for real-time feedback.
python3 eval/harness/make_latency_corpus.py >/dev/null
latwav=.build/evalharness/latency/subhanallah-latency-x10.wav
latjson=.build/evalharness/latency/subhanallah-latency-x10.json
latout=$($BIN "$latwav" subhanallah 10 "$latjson" 2>/dev/null)
countresult=$(echo "$latout" | grep '^COUNT:' | grep -oE "(PASS|FAIL)$" | tail -1)
latcheck=$(echo "$latout" | grep -oE 'LATENCY_CHECK: (PASS|FAIL)' | awk '{print $2}')
if [ "$countresult" = "PASS" ] && [ "$latcheck" = "PASS" ]; then result=PASS; else result=FAIL; fi
echo "subhanallah-latency-x10: $result"
echo "$latout" | grep '^LATENCY ' | sed 's/^/  /'
[ "$result" = "PASS" ] && pass=$((pass+1)) || fail=$((fail+1))
# Free-form detection suites (spec section 8): deterministic concatenated corpora.
python3 eval/harness/make_detection_corpus.py >/dev/null
python3 eval/harness/make_openset_corpus.py >/dev/null
DET=.build/evalharness/detection
OPEN=.build/evalharness/openset
OPENSET_MODE=1
if [ "${PIPELINE_OPENSET:-1}" = "0" ]; then OPENSET_MODE=0; fi

# helper: run freeform mode, check a TOTALS expectation exactly
check_freeform() { # name, expected-blocks, expected-totals-substring
  local out=$($BIN "$DET/$1.wav" freeform 2>/dev/null)
  local blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  local totals=$(echo "$out" | grep '^TOTALS:')
  if [ "$blocks" = "$2" ] && echo "$totals" | grep -q "$3"; then
    echo "$1: PASS"; pass=$((pass+1))
  else
    echo "$1: FAIL (blocks=$blocks totals="$totals")"; fail=$((fail+1))
  fi
}

# no-pause straddle: 3 blocks, each exactly 10 at TTS quality (spec allows ±1;
# synthetic concatenation is cleaner than real recitation so exact is the bar)
check_freeform straddle-x30 3 "subhanallah=10"
# prefix collision: one wabihamdih block, zero atomic fragmentation
out=$($BIN "$DET/wabihamdih-x10.wav" freeform 2>/dev/null)
wtotals=$(echo "$out" | grep '^TOTALS:')
if echo "$wtotals" | grep -q "subhanallah-wabihamdih=10" && ! echo "$wtotals" | grep -qE "subhanallah=[1-9]"; then
  echo "wabihamdih-x10: PASS"; pass=$((pass+1))
else
  echo "wabihamdih-x10: FAIL ($wtotals)"; fail=$((fail+1))
fi
# family-variant collision: plain al-azim reps must attribute entirely to
# istighfar-alazim, zero leakage into the perfect-prefix istighfar
out=$($BIN "$DET/alazim-x5.wav" freeform 2>/dev/null)
atotals=$(echo "$out" | grep '^TOTALS:')
if echo "$atotals" | grep -q "istighfar-alazim-plain=5" && ! echo "$atotals" | grep -qE "istighfar=[1-9]"; then
  echo "alazim-x5: PASS"; pass=$((pass+1))
else
  echo "alazim-x5: FAIL ($atotals)"; fail=$((fail+1))
fi
out=$($BIN "$DET/alazim-full-x5.wav" freeform 2>/dev/null)
ftotals=$(echo "$out" | grep '^TOTALS:')
if echo "$ftotals" | grep -qE "istighfar-alazim=[4-5]" && ! echo "$ftotals" | grep -q "istighfar-alazim-plain"; then
  echo "alazim-full-x5: PASS"; pass=$((pass+1))
else
  echo "alazim-full-x5: FAIL ($ftotals)"; fail=$((fail+1))
fi
# compounds: count as units, never per atomic piece — bukhari within ±1 of 10,
# baqiyat exact, and crucially no atomic subhanallah counts anywhere
for compound in "bukhari-x10 bukhari-compound" "baqiyat-x10 baqiyat"; do
  set -- $compound
  out=$($BIN "$DET/$1.wav" freeform 2>/dev/null)
  totals=$(echo "$out" | grep '^TOTALS:')
  count=$(echo "$totals" | grep -oE "$2=[0-9]+" | cut -d= -f2)
  atomic=$(echo "$totals" | grep -oE "(^| )subhanallah=[0-9]+" | grep -v wabihamdih | head -1)
  if [ -n "$count" ] && [ "$count" -ge 9 ] && [ "$count" -le 10 ] && [ -z "$atomic" ]; then
    echo "$1: PASS"; pass=$((pass+1))
  else
    echo "$1: FAIL ($totals)"; fail=$((fail+1))
  fi
done
# real tajwid recitation negative — the strongest never-hallucinate evidence.
# Alafasy mp3s live in eval/corpus/quran-real (2MB, eval-only, never redistributed
# in the app); conversion+concatenation caches in .build.
qr=.build/evalharness/quran-real-recitation.wav
if [ ! -f "$qr" ]; then
  mkdir -p .build/evalharness/quran-real-work
  for v in 001001 001002 001003 001004 001005 001006 001007 002255 021087; do
    afconvert -f WAVE -d LEI16@16000 -c 1 "eval/corpus/quran-real/$v.mp3" ".build/evalharness/quran-real-work/$v.wav" 2>/dev/null
  done
  python3 - <<'PYQ'
import array, wave
out = array.array("h")
gap = array.array("h", bytes(int(0.2 * 16000) * 2))
for v in ["001001","001002","001003","001004","001005","001006","001007","002255","021087"]:
    with wave.open(f".build/evalharness/quran-real-work/{v}.wav", "rb") as r:
        a = array.array("h"); a.frombytes(r.readframes(r.getnframes()))
    out.extend(a); out.extend(gap)
with wave.open(".build/evalharness/quran-real-recitation.wav", "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(out.tobytes())
PYQ
fi
blocks=$($BIN "$qr" freeform 2>/dev/null | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
if [ "$blocks" = "0" ]; then
  echo "quran-real-recitation: PASS"; pass=$((pass+1))
else
  echo "quran-real-recitation: FAIL (blocks=$blocks)"; fail=$((fail+1))
fi

# quiet compounds at -46dB: blur must not fragment compounds into atomic pieces
python3 - <<'PYQ2'
import array, wave
for name in ["bukhari-x10", "baqiyat-x10"]:
    src = f".build/evalharness/detection/{name}.wav"
    dst = f".build/evalharness/detection/{name}-minus46db.wav"
    with wave.open(src, "rb") as r:
        params = r.getparams()
        samples = array.array("h"); samples.frombytes(r.readframes(r.getnframes()))
    scaled = array.array("h", (max(-32768, min(32767, round(x * 0.005))) for x in samples))
    with wave.open(dst, "wb") as w:
        w.setparams(params); w.writeframes(scaled.tobytes())
PYQ2
for qc in bukhari-x10-minus46db baqiyat-x10-minus46db; do
  out=$($BIN "$DET/$qc.wav" freeform 2>/dev/null)
  totals=$(echo "$out" | grep '^TOTALS:')
  blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  # one block, no atomic subhanallah fragmentation; count within blur tolerance
  if [ "$blocks" = "1" ] && ! echo "$totals" | grep -qE "(^| )subhanallah=[0-9]"; then
    echo "$qc: PASS"; pass=$((pass+1))
  else
    echo "$qc: FAIL (blocks=$blocks $totals)"; fail=$((fail+1))
  fi
done

# negatives: zero blocks on quran recitation text and english speech
for neg in quran-negative english-negative; do
  blocks=$($BIN "$DET/$neg.wav" freeform 2>/dev/null | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  if [ "$blocks" = "0" ]; then
    echo "$neg: PASS"; pass=$((pass+1))
  else
    echo "$neg: FAIL (blocks=$blocks)"; fail=$((fail+1))
  fi
done

total_for_id() { # totals-line, dhikr-id
  echo "$1" | grep -oE "(^| )$2=[0-9]+" | head -1 | cut -d= -f2
}

discovered_total() { # totals-line
  echo "$1" | grep -oE 'discovered-[a-f0-9]+=[0-9]+' | head -1 | cut -d= -f2
}

check_openset_single() { # name, min-count, max-count
  local out blocks totals discoveries count ok=0
  out=$($BIN "$OPEN/$1.wav" freeform 2>/dev/null)
  blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  totals=$(echo "$out" | grep '^TOTALS:')
  discoveries=$(echo "$out" | grep -c '^DISCOVERED:' || true)
  count=$(discovered_total "$totals")
  if [ "$OPENSET_MODE" = "1" ]; then
    if [[ "$blocks" == "1" && "$discoveries" == "1" && "$count" =~ ^[0-9]+$ && $count -ge $2 && $count -le $3 ]]; then ok=1; fi
  else
    if [[ "$blocks" == "0" && "$discoveries" == "0" ]] && ! echo "$totals" | grep -qE '=[0-9]+'; then ok=1; fi
  fi
  if [ "$ok" = "1" ]; then
    echo "$1: PASS"; pass=$((pass+1))
  else
    echo "$1: FAIL (mode=$OPENSET_MODE blocks=$blocks discoveries=$discoveries totals=$totals)"; fail=$((fail+1))
  fi
}

for ocase in "rabbi-zidni-x10 9 10" "rabbi-zidni-x10-minus46db 8 10" "dhun-nun-x10 9 10" "dhun-nun-x10-minus46db 8 10" "paused-unknown-x6 5 6"; do
  set -- $ocase
  check_openset_single "$1" "$2" "$3"
done

out=$($BIN "$OPEN/straddle-lib-to-unknown.wav" freeform 2>/dev/null)
blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
totals=$(echo "$out" | grep '^TOTALS:')
discoveries=$(echo "$out" | grep -c '^DISCOVERED:' || true)
sub=$(total_for_id "$totals" subhanallah)
alh=$(total_for_id "$totals" alhamdulillah)
disc=$(discovered_total "$totals")
ok=0
if [ "$OPENSET_MODE" = "1" ]; then
  if [[ "$blocks" == "3" && "$discoveries" == "1" && "$sub" =~ ^[0-9]+$ && $sub -ge 5 && $sub -le 6 && "$alh" =~ ^[0-9]+$ && $alh -ge 5 && $alh -le 6 && "$disc" =~ ^[0-9]+$ && $disc -ge 7 && $disc -le 8 ]]; then ok=1; fi
else
  if [[ "$blocks" == "2" && "$discoveries" == "0" && "$sub" == "6" && "$alh" == "6" ]]; then ok=1; fi
fi
if [ "$ok" = "1" ]; then
  echo "straddle-lib-to-unknown: PASS"; pass=$((pass+1))
else
  echo "straddle-lib-to-unknown: FAIL (mode=$OPENSET_MODE blocks=$blocks discoveries=$discoveries totals=$totals)"; fail=$((fail+1))
fi

out=$($BIN "$OPEN/superphrase-collision-x8.wav" freeform 2>/dev/null)
blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
totals=$(echo "$out" | grep '^TOTALS:')
discoveries=$(echo "$out" | grep -c '^DISCOVERED:' || true)
disc=$(discovered_total "$totals")
ok=0
if [ "$OPENSET_MODE" = "1" ]; then
  if [[ "$blocks" == "1" && "$discoveries" == "1" && "$disc" =~ ^[0-9]+$ && $disc -ge 6 && $disc -le 8 ]] && ! echo "$totals" | grep -qE '(^| )subhanallah=[0-9]+'; then ok=1; fi
else
  if [[ "$blocks" == "0" && "$discoveries" == "0" ]] && ! echo "$totals" | grep -qE '=[0-9]+'; then ok=1; fi
fi
if [ "$ok" = "1" ]; then
  echo "superphrase-collision-x8: PASS"; pass=$((pass+1))
else
  echo "superphrase-collision-x8: FAIL (mode=$OPENSET_MODE blocks=$blocks discoveries=$discoveries totals=$totals)"; fail=$((fail+1))
fi

check_zero_freeform_blocks() { # display-name, wav-path
  local out blocks discoveries
  out=$($BIN "$2" freeform 2>/dev/null)
  blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  discoveries=$(echo "$out" | grep -c '^DISCOVERED:' || true)
  if [[ "$blocks" == "0" && "$discoveries" == "0" ]]; then
    echo "$1: PASS"; pass=$((pass+1))
  else
    echo "$1: FAIL (mode=$OPENSET_MODE blocks=$blocks discoveries=$discoveries)"; fail=$((fail+1))
  fi
}


check_discovery_quality_case() { # name, min-count, max-count, max-arabic-chars(0=skip)
  local out blocks totals discoveries count plain label len ok=0
  out=$($BIN "$OPEN/$1.wav" freeform 2>/dev/null)
  blocks=$(echo "$out" | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  totals=$(echo "$out" | grep '^TOTALS:')
  discoveries=$(echo "$out" | grep -c '^DISCOVERED:' || true)
  count=$(discovered_total "$totals")
  plain=$(total_for_id "$totals" istighfar-alazim-plain)
  label=$(echo "$out" | sed -n 's/^DISCOVERED: .*arabic=//p' | head -1)
  len=${#label}
  if [ "$OPENSET_MODE" = "1" ]; then
    if [[ "$blocks" == "1" && "$discoveries" == "1" && "$count" =~ ^[0-9]+$ && $count -ge $2 && $count -le $3 && -z "$plain" ]]; then ok=1; fi
    if [ "$4" != "0" ] && [ "$len" -gt "$4" ]; then ok=0; fi
  else
    # Ablation disables discovery only; the closed-set library may still count
    # the genuinely recited istighfar prefix inside these super-phrases.
    if [[ "$discoveries" == "0" ]]; then ok=1; fi
  fi
  if [ "$ok" = "1" ]; then
    echo "$1: PASS"; pass=$((pass+1))
  else
    echo "$1: FAIL (mode=$OPENSET_MODE blocks=$blocks discoveries=$discoveries count=$count plain=$plain len=$len totals=$totals)"; fail=$((fail+1))
  fi
}

check_discovery_quality_case runon-clean-x10 9 10 42
check_discovery_quality_case rotation-waw-x8 7 8 0
check_discovery_quality_case blurred-first-reps-x10 9 10 0

check_zero_freeform_blocks arabic-conversation-negative "$OPEN/arabic-conversation-negative.wav"
check_zero_freeform_blocks arabic-refrain-negative "$OPEN/arabic-refrain-negative.wav"
check_zero_freeform_blocks negative-news-freeform "eval/corpus/out/negative-news.wav"

echo "$pass passed, $fail failed"
# the gate must be able to gate: any failure fails the run
[ "$fail" -eq 0 ] || exit 1
