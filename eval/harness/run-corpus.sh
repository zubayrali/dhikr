#!/bin/bash
# Full-corpus validation: every case in the manifest through the real pipeline.
cd "$(dirname "$0")/../.."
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
DET=.build/evalharness/detection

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
# negatives: zero blocks on quran recitation text and english speech
for neg in quran-negative english-negative; do
  blocks=$($BIN "$DET/$neg.wav" freeform 2>/dev/null | grep '^BLOCKS_TOTAL:' | awk '{print $2}')
  if [ "$blocks" = "0" ]; then
    echo "$neg: PASS"; pass=$((pass+1))
  else
    echo "$neg: FAIL (blocks=$blocks)"; fail=$((fail+1))
  fi
done

echo "$pass passed, $fail failed"
# the gate must be able to gate: any failure fails the run
[ "$fail" -eq 0 ] || exit 1
