# Sportify Video Assignment

Native iOS app (Swift / SwiftUI) that analyses sports video entirely
on-device and detects key movement moments:

1. **Takeoff & landing** — every takeoff (last foot-contact frame before
   becoming airborne) and landing (first foot-contact frame after
   being airborne) in a skipping video.
2. **Racket–ball contact** — the first frame the racket touches the
   ball after the bounce.

Each detected moment is shown as a saved frame labelled with its type,
frame number, and timestamp in seconds with millisecond precision
(e.g. `2.345 s`).

## Setup

Requirements:

- Xcode 15 or newer (the project is created with an older Xcode and
  kept compatible with newer versions; CI builds on two newer Xcodes)
- iOS 16.0 or newer (deployment target)

Steps:

1. Clone this repository.
2. Open `SportifyVideoAssignment.xcodeproj` in Xcode.
3. Select the `SportifyVideoAssignment` scheme and run on a simulator
   or a physical iPhone.
4. Import a video from Photos or Files and choose the analysis task.

> The assignment videos are confidential and are **not** included in
> this repository. The app imports videos at runtime, so it can be
> tested with any suitable footage.

## Approach

<!-- Fill in as the implementation lands. -->

### Shared video pipeline

<!-- Frame extraction (AVFoundation), frame number / timestamp model,
     saving detected frames. -->

### Task 1 — Takeoff & landing

<!-- Signal used (e.g. Vision body pose ankle positions), thresholds,
     how takeoff/landing frames are defined from the signal. -->

### Task 2 — Racket–ball contact

<!-- Ball tracking approach, bounce detection, contact decision. -->

## Framework choices

<!-- One short justification per framework/library/model. -->

- **AVFoundation** — frame-accurate video reading on-device.
- **Vision** — <!-- body pose / object tracking, no custom model needed -->
- **SwiftUI** — results UI.

## Assumptions

<!-- e.g. single athlete in frame, fixed camera, frame rate handling. -->

## Known limitations

<!-- e.g. occlusion, motion blur, threshold sensitivity. -->

## Results

<!-- Detected frames and timestamps for both videos are delivered
     separately (they contain the confidential footage). -->

| Task | Event | Frame | Timestamp |
|------|-------|-------|-----------|
| 1 | Takeoff | | |
| 1 | Landing | | |
| 2 | Racket–ball contact | | |

## Use of AI tools

<!-- Which tools, and for what. Be specific and honest. -->

AI coding assistants were used during development, as encouraged by
the assignment brief. All code was reviewed, tested on device, and is
understood and explainable by the author.
