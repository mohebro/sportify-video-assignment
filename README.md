# Sportify Video Assignment

Native iOS app (Swift / SwiftUI) that analyses sports video entirely
on-device and detects key movement moments:

1. **Takeoff & landing** — every takeoff (last foot-contact frame before
   becoming airborne) and landing (first foot-contact frame after
   being airborne) in a skipping video.
2. **Racket–ball contact** — the first frame the racket touches the
   ball after the bounce.

Each detected moment is shown as a frame image labelled with its type,
frame number, and timestamp in seconds with millisecond precision
(e.g. `Frame 70 · 2.333 s`), and can be saved or shared from the
results list.

## Setup

Requirements:

- Xcode 15 or newer. The project is kept compatible with an older
  Xcode (15.2) and with newer versions; CI builds and tests on two
  newer Xcodes (macos-15 and macos-26 runners).
- iOS 16.0 or newer (deployment target).
- **A physical iPhone for Task 1 analysis.** Vision's body-pose model
  is not available in the iOS Simulator, so in the simulator the app
  builds, imports video and shows metadata, but pose detection returns
  no samples. Unit tests run in the simulator because the detector is
  tested with synthetic signals.

Steps:

1. Clone this repository.
2. Open `SportifyVideoAssignment.xcodeproj` in Xcode.
3. Select the `SportifyVideoAssignment` scheme and run on a physical
   iPhone.
4. Import a video from Photos or Files. The takeoff/landing analysis
   runs automatically and lists every detected event with its frame.

> The assignment videos are confidential and are **not** included in
> this repository. The app imports videos at runtime, so it can be
> tested with any suitable footage. Imported copies are deleted from
> the app sandbox when processing finishes.

## Approach

### Shared video pipeline

`VideoFrameExtractor` streams the video frame by frame with
AVFoundation (`AVAssetReader`), so memory stays flat regardless of
video length: decoded frames are never all retained. Each frame is
identified by a `FrameMoment` — a 0-based frame index plus the frame's
real presentation timestamp in seconds — so variable-frame-rate video
stays correct and timestamps are reported with millisecond precision.
Orientation comes from the track's `preferredTransform`, so portrait
video is analysed upright. Event frame previews are kept as JPEG data
under a hard 24 MB cap.

### Task 1 — Takeoff & landing

The signal is Vision body pose (`VNDetectHumanBodyPoseRequest`) run on
every frame: normalised ankle and hip positions for the most
confidently seen person. The detection logic itself
(`TakeoffLandingDetector`) is pure Swift with no Vision or
AVFoundation dependency, which keeps it unit-testable with synthetic
signals and independent of any particular video.

Skipping is a step-hop gait: the feet are phase-offset, with
double-support and flight phases. The detector therefore models each
foot separately and combines them as a global contact state — a flight
phase is the **overlap** of both feet's airborne intervals, so takeoff
is the last foot to leave and landing the first foot to touch, exactly
the assignment's definitions.

Per foot:

1. **Identity continuity.** Vision's left/right labels are not
   identities and swap when the feet cross in side view, so the two
   ankles are reassigned frame by frame by nearest X position, and
   ankle samples below a generic 0.3 joint-confidence floor are
   dropped.
2. **Per-video calibration.** The contact baseline and swing range are
   estimated from percentiles (10th/95th) of ankle height over
   *active* frames only, so long standing segments do not skew the
   calibration. Thresholds are fractions of that range — no absolute
   heights, so camera distance and resolution do not matter.
3. **Airborne intervals.** A run must peak above a high threshold
   (35% of range, a real swing) but its extent expands to the
   low-threshold (8%) crossings. Defining the extent by the high
   threshold would shrink each interval from both ends and destroy
   the small overlap that is the flight phase. Short pose gaps
   (≤ 0.1 s) are interpolated; longer gaps are treated as unknown,
   never carried forward, so airborne time is not fabricated across
   occlusions.
4. **Contact-frame refinement.** Height alone is biased because the
   ankle is not the toe: the heel rises before takeoff and the toe
   touches before the ankle settles. The exact contact frame is
   refined with central-difference velocity (vertical, combined with
   horizontal motion when X is available — a stance foot is fixed on
   the ground, a swing foot moves fast), searched on both sides of
   the height crossing.

Two recovery paths handle imperfect pose data, both at reduced
confidence: a per-foot run with no overlapping counterpart still
emits events when the other foot was occluded during it, and when
ankle overlap just misses but a clear ballistic hip-height arc exists,
the flight is recovered from the per-foot runs around the hip peak
(the hip validates; event frames still come from the feet).

Every constant is a fraction of a per-video calibrated range, a
physical duration in seconds, or a generic confidence floor. The
defaults are fixed and identical for every video; nothing is tuned to
the provided footage, which is used only for validation. A
debug-only tuning panel and numeric pose-sample export exist for
sensitivity exploration and offline signal analysis; neither is in
release builds.

### Task 2 — Racket–ball contact

Not part of the Task 1 change; this section is completed with the
Task 2 implementation.

## Framework choices

- **AVFoundation** — frame-accurate, streaming video reading
  on-device with real presentation timestamps.
- **Vision** — on-device body pose with no custom model to train,
  bundle or explain; the detector consumes normalised joints, so the
  pose source could later be swapped (e.g. a Core ML model) without
  touching the algorithm.
- **SwiftUI** — results UI, Photos/Files import and share sheet.
- **XCTest + GitHub Actions** — synthetic-signal unit tests, built
  and run on two Xcode versions on every pull request.

## Assumptions

- One athlete is the prominent subject; with several people in frame,
  the one whose ankles are seen most confidently is followed.
- The camera is fixed or moves slowly, and the movement is viewed
  from the side or a side-ish angle, so ankle height and horizontal
  swing motion are meaningful signals.
- Feet are visible in most frames; brief occlusions are handled,
  long ones degrade confidence or miss events rather than inventing
  them.
- The movement is regular skipping (step-hop) with a real flight
  phase; a flight shorter than one frame interval cannot be
  observed as both-feet-airborne.

## Known limitations

- The ankle is a proxy for the foot: Vision has no toe joint, so
  contact frames are inferred from ankle height and velocity rather
  than observed directly. This is the main source of ±1-frame error.
- Long occlusions, heavy motion blur or poor pose quality can miss
  or shift events; recovered events are marked by lower confidence.
- A front-on view or a fast camera pan weakens the horizontal-motion
  signal and the left/right identity correction.
- Calibration assumes each foot spends a substantial share of the
  cycle in stance; very unusual gaits can bias the baseline.
- Event previews are downscaled JPEGs under a memory cap, so on very
  long videos later events may show without an image.
- Validation on the provided video is by on-device inspection and
  numeric signal analysis; there is no frame-level ground truth, so
  no accuracy percentage is claimed.

## Validation

- 16 synthetic-signal unit tests for the detector: exact event frames
  at 30 fps, the same events at 60/240 fps, joint noise, different
  baseline/camera distance, heel raise, single visible foot,
  occlusion, phase-offset step-hop overlap, left/right label swaps,
  hip-arc recovery, long standing segments, horizontal-motion
  refinement, and short/long pose gaps. No athlete footage is used
  in tests.
- Frame-number/timestamp conversion tests.
- On-device runs on the provided skipping video with the shipped
  defaults, checking event count and contact frames against the
  video, plus offline analysis of the exported numeric pose samples.

## Results

Detected frames and timestamps for the assignment videos are
delivered separately with screenshots/screen recording, because they
contain the confidential footage. They are intentionally not
committed to this repository.

## Use of AI tools

AI coding assistants were used during development, as encouraged by
the assignment brief: for implementation, code review, synthetic test
design and documentation drafting. All code was reviewed by the
author, tested on a physical device, and is understood and
explainable by the author. The algorithm's defaults were not tuned
to the provided videos; design decisions and their physical
justifications are documented in the code and above.
