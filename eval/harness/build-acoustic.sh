#!/bin/bash
# Build the eval-only acoustic fixture checker: DhikrCore + DhikrAppleML as one module.
cd "$(dirname "$0")/../.."
mkdir -p .build/acousticeval
rm -f .build/acousticeval/*.swift .build/acousticeval/acoustic_fixture_eval
for f in Sources/DhikrCore/*.swift Sources/DhikrAppleML/*.swift eval/harness/acoustic_fixture_eval.swift; do
  sed 's/^import DhikrCore$//' "$f" > ".build/acousticeval/$(basename $f)"
done
cd .build/acousticeval && swiftc -O -o acoustic_fixture_eval *.swift -framework CoreML -framework Accelerate -framework AVFoundation
