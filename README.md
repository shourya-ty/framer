# Framer

A portrait iPhone camera with live, on-device composition coaching. Stage 1 covers capture and review. Stage 2 adds Vision observations, visible-frame geometry, and one suggestion at a time. The [implementation guide](docs/IMPLEMENTATION_GUIDE.md) walks through the algorithms and their tradeoffs.

## Run

1. Open `Framer.xcodeproj` in Xcode with Swift 6 and an iOS SDK. The deployment target is iOS 17. The project uses Xcode 16-style synchronized folders.
2. Choose the **Framer** scheme. A Debug simulator run opens the built-in test scene.
3. For a physical iPhone, select your signing team in **Signing & Capabilities** and replace `com.example.Framer` in `App.xcconfig` with a unique bundle identifier. Select the phone, run, and grant camera access.
4. Hold the phone upright. Tap the preview to focus and meter. Tap the shutter to review, then **Retake** to discard or **Save** to add the original to Photos. Save requests add-only access.

The top grid button switches the thirds guide. The bulb toggles coaching and inference, and the dashed rectangle toggles boxes. A small dot marks the provisional primary subject. The top bar shows a roll correction only when a horizon is supported. Open **… → Diagnostics** for measured completion frequency, Vision request time, region counts, primary coordinates, thirds alignment, horizon evidence, and the reason for the selected advice.

All processing is local. Live frames are neither written to disk nor transmitted. A captured photo stays in memory through review. There are no API keys, packages, custom models, network services, or analytics.

## Data flow

```text
Rear camera → AVCaptureSession                         CameraService actor
                 ├─ preview layer ───────────────────→ SwiftUI viewfinder
                 ├─ photo output → original + preview → review → Save → Photos
                 └─ video data output                 serial frame queue
                         ↓
                   FrameSampler → VisionAnalyzer
                         ↓ newest observation only
              CameraViewModel                         main actor
                         ↓
              CoordinateConverter → CompositionAnalyzer
                         ↓
              GuidanceFilter + RecommendationEngine → overlays and advice

Debug still → ImageIO → same Vision and composition code, single observation
```

## Static images

A Debug build provides **… → Open test image…**, **Sample scene**, and **Return to camera**. Choose an image from Files. The image is oriented with ImageIO, displayed in full, and analyzed once. It bypasses live temporal filtering and has no Hz value. Debug images cannot be saved through the capture flow.

For a second local path, run the same analyzer on a Mac with Xcode and macOS 14 or later. The first command uses the generated sample. The second takes a local image.

```sh
Tools/analyze
Tools/analyze "/path/to/test-image.jpg"
```

Vision can produce different results across OS versions and compute devices. On the iOS 27.2 simulator used here the requests completed but found no subject in the sample. Running the Mac command on that scene detected a region around the boat. No sample boxes or horizon estimates are hard-coded. Use the Mac command or a physical phone to cross-check an empty simulator result.

## Automated checks

Use **Product → Test** or choose an installed simulator by name in the command below.

```sh
xcrun simctl list devices available
xcodebuild -project Framer.xcodeproj -scheme Framer -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO build test
xcodebuild -project Framer.xcodeproj -scheme Framer -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

| Stage | Implemented | Verified here | Needs an iPhone |
| --- | --- | --- | --- |
| 1 | Session, access, rear preview, tap controls, grid, still capture, review, save and recovery | Simulator build, two initial sampler tests, then EXIF review orientation and preservation of original bytes | Camera permissions, focus, metering, session recovery, output resolution, add-only Photos |
| 2 | Vision, region selection, scoring, horizon gating, prioritized and stabilized advice, overlays and diagnostics | 18 tests total passed in Debug on an iPhone 18 Pro simulator running iOS 27.2 with Xcode 27.3. The unsigned iPhone Release build succeeded. The simulator UI and Mac sample command were also exercised. | Real-world localization and direction, horizon reliability, cadence, heat and preview smoothness |

The tests cover exact intersections, custom thresholds, centering, cropped regions, mirroring, competing subjects, advice priority, missing evidence, switching and expiration of tips, sampling discontinuities, real Vision request execution on synthetic inputs, and EXIF loading. Vision smoke tests check request execution and a blank frame. Detection accuracy on photos remains a separate validation task.

## Physical iPhone checklist

Record device, OS, lighting and scene for each run. Use only test subjects and images you have permission to photograph.

### Stage 1

- [ ] On a fresh install deny the camera prompt. Verify the Settings link, grant access, return, and confirm a single live preview. Check the restricted or unavailable path where possible.
- [ ] Tap a near subject, then a distant bright subject. Confirm the focus marker lands under the tap and observe focus and exposure changes where supported.
- [ ] Check the upright rear view, grid and saved orientation on an asymmetric scene with text. Review should show the full still, which can extend beyond the aspect-fill preview.
- [ ] Take several shots. Check that rapid taps cannot start duplicate captures, Retake leaves Photos unchanged, and Save adds one full-size image. Compare the saved pixel dimensions with the selected format’s maximum and record differences.
- [ ] Deny Photos access, verify the review survives the error, grant add-only access in Settings and retry.
- [ ] Lock, unlock, background and foreground repeatedly, including during review. Interrupt the camera with a call or another camera user. Confirm stop, resume or recovery messaging and no frozen shutter.

### Stage 2

- [ ] Move a face or distinct object between grid intersections, the center and the visible edges. Check that the marker, margin advice and directions follow the subject. Test multiple faces, partial crops and completely hidden objects.
- [ ] Check an outdoor distant horizon. Roll both ways and verify the indicated phone rotation reduces the tilt. Try a blank wall, an obscured horizon and rapid movement. Missing or unstable evidence should suppress leveling.
- [ ] Move just across a threshold for one sample, then hold the new placement. Verify only one tip is shown and stale advice clears after evidence disappears.
- [ ] Toggle the grid, boxes, coaching and diagnostics independently. With coaching off, keep capturing and confirm that Vision work stops.
- [ ] Observe Hz and latency during a sustained run and with busy scenes. Compare preview responsiveness with coaching on and off. Use Instruments to inspect CPU, memory, thermal behavior and dropped frames. Record observed results separately for each device.
