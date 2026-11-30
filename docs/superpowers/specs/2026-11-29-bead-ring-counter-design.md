# Bead Ring Counter — design

2026-11-29 · status: approved direction, pre-plan

## Intent and why

The count ring is the emotional center of a session — the thing a user glances at
between repetitions. Today it is a plain stroked circle with a trim arc. This
feature replaces it with **tasbih beads**: N dots arranged on the ring that ignite
one per counted repetition. A misbaha is literally 33/99 beads on a string, so the
visual vocabulary is native to the subject matter rather than borrowed gamification.

The register is micro-interaction, deliberately *not* VFX: the user explicitly
deferred full animated backgrounds (nūr accumulation scenes etc.) because a
voice-first app must never pull the user's eyes to the screen. Design law:
**nothing moves unless the user just counted.** The beads are progress
*information* first and delight second.

Reference register (user-supplied): ThinkingOrbsSwiftUI (pure SwiftUI
`Canvas`+`TimelineView` dotted micro-animations, zero dependencies),
swiftui-animation-recipes, interactionkit-swift.

## Goals

- Bead ring replaces the circle stroke in both session modes in the popover:
  - **guided**: bead count = current target; lit beads replace the trim arc,
    unlit beads replace the track circle.
  - **freeform**: 33-bead cyclic lap ring (open-ended counting; laps of 33).
- **Ignition**: when the count increases, the newly lit bead(s) flare briefly
  (~400ms scale+glow envelope) then settle to a steady lit state.
- **Bloom**: at milestone crossings the whole ring pulses once (scale+glow, ~700ms).
- **Settings toggle** to turn the bead ring off entirely; Reduce Motion support.
- Zero continuous rendering when settled (battery — the Nawah/Silero ML pipeline
  already owns the CPU/GPU during sessions).
- Zero dependencies, zero binary assets — pure SwiftUI `Canvas` + `TimelineView`.

## Non-goals (fast-follows, not v1)

- Per-dhikr accent colors (salawāt gold, istighfār blue)
- Mic-reactive shimmer / listening proof-of-life ring behavior
- Guided-set nested rings (completed steps becoming inner bands)
- Session-completion sweep celebration
- Freeform discovery "birth" animation
- Animated backgrounds / themed scenes (explicitly deferred by user)
- Main-window (AdhkarView/History) bead integration — popover sessions only

## Anti-goals (failure even if it works)

- Anything that animates continuously independent of user counting — distraction
  during recitation is the anti-goal of the whole product surface.
- Fireworks on session resume/restore or on dhikr-block switches (count jumps).
- Continuous GPU/CPU rendering while idle or settled.
- Dependencies, binary assets, or anything breaking the universal arm64+x86_64
  build, `swift test`, or the iOS compile guards for DhikrCore.

## Constraints

- macOS 14+ deployment target, SwiftUI, universal binary; the popover ring frame
  is 108×108pt inside a 332pt panel (both sessions already use this frame — the
  bead ring is a substitution, not additive layout cost).
- DhikrCore must stay pure Foundation (no CoreGraphics/SwiftUI) — engine math
  uses plain `Double` geometry.
- The displayed count includes volatile live-overlay increments (mid-segment
  partial counting) and can step backward on finalization; tap reps land singly.
  Voice and tap flow through the same published count state.
- The popover closes/opens frequently; rendering must not assume continuous visibility.

## Approaches considered

1. **Procedural engine, one Canvas + TimelineView (CHOSEN).** A stateless frame
   function maps `(time, ring state, recent events) → [bead primitives]`; a single
   Canvas draws them. Full control of flare/glow envelopes, cheapest rendering,
   testable pure math — the ThinkingOrbs architecture, proven in this exact register.
2. Compositional SwiftUI (beads as individual views, springs/matched geometry) —
   rejected: 33+ individually animated views can't express per-bead glow envelopes
   without render-cost blowup, and springs are the wrong primitive for timed envelopes.
3. SpriteKit/Lottie/Rive/video — rejected: solve problems we don't have (game
   physics, designer-authored assets) at the price of dependencies and binary blobs
   in a repo that deliberately has none. Metal shaders belong to the deferred
   background-scene vision.

Iteration workflow (process call): a hidden **debug harness window** inside the app —
fake rep generator (adjustable tempo), event buttons (burst ×5, jump +10, milestone
crossing), and sliders for every tuning constant, iterating in the real rendering
environment. No browser detour.

## Design

### Architecture

- **`BeadRingEngine` in DhikrCore** — pure Swift, no imports beyond Foundation.
  Stateless geometry/animation math:
  - `beadPositions(count:ringRadius:)` → evenly spaced centers, first bead at top
    (−90°), proceeding clockwise (matches the existing trim-arc direction).
  - Envelope functions: `ignitionScale(age)`, `ignitionGlow(age)`, `bloomScale(age)`,
    `bloomGlow(age)` — piecewise ease curves over elapsed time.
  - `litBeads(displayCount:lapLength:)target-mode logic` — guided: `min(count, target)`
    lit of `target` beads; freeform: `count mod 33` lit of 33, with lap-completion
    hold-and-release (below).
  - `BeadRingDriver` — a small state machine that ingests count observations
    (`observe(count:at:)`) and derives events: ignitions (with stagger), lap
    completions, milestone blooms; handles decreases/jumps/block-switches by
    settling silently. Fully unit-testable against scripted count sequences.
- **`BeadRingView` in DhikrApp** — SwiftUI view owning a `BeadRingDriver` state
  object. Renders one `Canvas` inside the existing 108×108 ring frame in place of
  the `Circle().stroke` / trim-arc `ZStack` elements, driven by `TimelineView(.animation)`
  **only while any envelope is active**; when settled it renders a single static
  Canvas frame (no timeline) — zero continuous rendering. TimelineView already
  stops when the popover closes.
- **No behavioral changes to counting or recognition logic.** Passive observation
  hooks in SessionController are explicitly allowed: the bead driver needs a
  structured event stream (counted / merged / restored / step-advanced / block
  switched) because several required distinctions are not recoverable by diffing
  counts alone (a merge adding 2–5 counts is indistinguishable from a genuine
  voice burst, yet merges must be silent). The hooks are additive `@Published`
  state or callbacks — they must not perturb the counting pipeline they observe.
  Haptics/sounds stay exactly as they are.

### Volatile vs committed counts (hybrid rule)

`displayedCount` includes the volatile live-overlay (mid-segment partial counting,
not yet validated by a final transcript). Two coherence rules follow:

- **Ignitions follow the displayed count.** The big number the user reads is the
  volatile-inclusive one; beads must never contradict the number. A volatile rep
  later corrected simply settles — same as the digit itself does.
- **Blooms follow committed counts only.** Celebrations must never be speculative.
  The driver tracks committed counts (guided: engine counts — the existing
  `onMilestone`/`onTargetReached` events already fire at exactly the right committed
  moments and may be reused; freeform: committed block totals) and fires blooms
  on committed crossings only.

### Geometry

- Beads evenly spaced on a circle inscribed in the existing 108pt ring frame
  (same visual circle as today's 5pt stroke — ring center radius ≈ 51pt, tuned in
  harness). First bead at top, clockwise.
- Guided: N = `min(engine.currentTarget, 100)` — see density rule. Freeform: N = 33.
- **Density / fractional-fill model.** Every bead carries a fill fraction 0…1,
  not a boolean. Targets ≤ 100: one bead per rep, fills are binary in practice —
  literal tasbih arithmetic (a real misbaha is 99/100 beads, so the metaphor holds
  exactly where it matters). Targets > 100 (custom routines allow up to 1000):
  bead count caps at 100, each bead covers `target/100` reps and fills
  fractionally (`fill = clamp(count × N/target − index, 0, 1)`); the ignition
  flare fires when a bead *completes*. This keeps large targets legible — at 100
  beads the diameter is ~1.7pt but never subpixel — and unifies the two cases in
  one formula.
- Bead diameter adapts to density: `min(5pt, pitch × 0.55)` where pitch = 2πr/N —
  33 beads ≈ 4.9pt.
- Unlit bead: `DS.Colors.chartTrack` fill (same visual weight as today's track).
  Lit bead: `DS.Colors.accent` fill — fractional beads draw the accent fill
  proportionally (bottom-up clip or opacity ramp; builder's rendering choice).

### Ignition

- Count increase of k → k ignitions, staggered 40ms (burst legibility); k > 5
  renders settled with no cascade (covers resume-restore, merges, block switches).
- Envelope (starting values, harness-tuned): attack 80ms ease-out scale 1→1.6 with
  glow halo (blur radius ≈ bead radius, alpha to ~0.8), decay 320ms back to scale
  1 / no halo; total ≈ 400ms. Overlapping ignitions compose independently.
- Count decrease or lateral jump (correction, merge, dhikr switch): no animation;
  lit state recomputes silently.

### Laps and milestones

- **Freeform lap arithmetic is cumulative per dhikr**, keyed by `dhikrId` — never
  per-block/episode. `activeDisplayCount` is already the cumulative total across
  blocks, so the ring must match it: leaving a dhikr and returning later resumes
  its lap mid-way (count 45 → 12 of 33 lit), and a dhikr switch is a silent
  re-keying, never a firework. Episode-reset laps would contradict the big number
  and are rejected.
- **Freeform lap completion** (cumulative count hits a multiple of 33): final bead
  ignites, bloom fires, ring holds full ≈ 0.9s, then beads release to unlit over
  ≈ 400ms; reps landing during hold/release recompute correctly (lit = count mod 33
  with full-ring hold only during the release window).
- **Guided milestones**: one-third and two-thirds of target, and target reached —
  same arithmetic as `SessionEngine`'s existing committed milestones, so blooms
  coincide with the existing haptic/sound channel.
- **Guided step completion in multi-step sets**: the engine emits `targetReached`
  and advances atomically, so without intervention SwiftUI would never render the
  completed ring. Default behavior: **hold the completed full ring, blooming, for
  ≈ 700ms before swapping to the next step's empty ring** (the engine has already
  advanced underneath; this is purely a visual hold — counts landing meanwhile
  queue silently into the new ring once shown). Harness-validated: if the hold
  reads as lag, fall back to blooming through the transition. Constant is tunable.
- **Bloom**: whole ring scale 1→1.05 and collective glow rise, ease-in-out ≈ 700ms,
  once per crossing. Blooms never queue-stack: a bloom already in progress is
  retriggered at most by restarting its clock.
- Freeform engine milestones (haptics at totals 33/100) are unchanged; lap blooms
  at 33/66/99 are the visual channel and need not align exactly.

### Render modes and the toggle

Three modes, resolved in this order:
1. **Toggle OFF** → today's plain ring UI exactly as it exists (circle stroke +
   trim arc guided / circle stroke freeform). Nothing else changes.
2. **Toggle ON + system Reduce Motion ON** → static beads: lit/unlit bead ring
   rendered correctly but no ignition, bloom, or any motion (information preserved,
   delight removed).
3. **Toggle ON + Reduce Motion OFF** → full animation.

Toggle: `@AppStorage("beadRingEnabled")` default `true`, labeled e.g. "Bead
counter ring" in Settings near the other session settings. Hmm — copy finalized
by builder; one line, sentence case, help text "Show the counter as tasbih beads
with count animations".

### Debug harness

Hidden window (behind `defaults write … beadHarnessEnabled -bool true`, surfaced
as a menu item or settings affordance — builder's choice, must not appear for
normal users): renders `BeadRingView` at panel size with a fake rep generator
(tempo slider 0.5–3 reps/s), buttons for burst ×5 / jump +10 / force milestone /
switch target size, and sliders for every constant in `BeadRingTuning`. All tuning
constants live in one `BeadRingTuning` struct so the harness binds directly.

### Testing

- DhikrCoreTests: bead positions (spacing, top start, clockwise order), guided
  lit-count clamping, freeform lap arithmetic (incl. 33/66/99 boundaries,
  hold-release windows), driver event derivation across scripted count sequences
  (single reps, bursts, jumps > 5, decreases, target/step identity change),
  envelope values at key ages (t=0, peak, end), bloom non-stacking.
- Manual: harness feel-tuning; real session smoke test both modes; toggle and
  Reduce Motion modes; popover close/open mid-flare.
- Repo guards must stay green: `swift test`, `./build.sh` (universal, minos/sdk),
  both iOS xcodebuild compile guards for DhikrCore and DhikrAppleML.

## What's left to the builder

- Exact envelope constants (tuned in the harness; doc values are starting points).
- Harness presentation details (how the hidden window is surfaced).
- Toggle copy and placement within Settings.
- Whether the freeform center caption gains a subtle lap indicator (e.g. small
  dots per completed lap) — try in harness, cut if noisy.
- Bead exact radius/diameter within the constraints above.
