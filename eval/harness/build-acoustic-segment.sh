#!/bin/bash
# Build the eval-only end-to-end acoustic segment scorer.
cd "$(dirname "$0")/../.."
mkdir -p .build/acousticsegment
rm -f .build/acousticsegment/*.swift .build/acousticsegment/acoustic_segment_eval
for f in Sources/DhikrCore/*.swift Sources/DhikrAppleML/*.swift eval/harness/acoustic_segment_eval.swift; do
  sed 's/^import DhikrCore$//' "$f" > ".build/acousticsegment/$(basename $f)"
done
cd .build/acousticsegment && swiftc -O -o acoustic_segment_eval *.swift -framework CoreML -framework Accelerate -framework AVFoundation
