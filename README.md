# Framer

An iPhone camera with optional on-device composition coaching. Stage 2.5 adds stable subject selection, zoom, exposure, flash, a self-timer and a portrait 3:4 viewfinder. See the [implementation guide](docs/IMPLEMENTATION_GUIDE.md) for the pipeline, decisions and limitations.

## Run

1. Open `Framer.xcodeproj` in Xcode with Swift 6 and an iOS SDK. Select **Framer**. The deployment target is iOS 17. The project uses Xcode 16-style synchronized folders.
2. On a configured iPhone, select the phone and press **⌘R**. Keep your existing signing settings. For a fresh checkout without signing, choose your team and a unique bundle identifier under **Signing & Capabilities**.
3. Allow camera access, hold the phone upright and take a photo. **Retake** discards the shot. **Save** requests add-only Photos access and writes the original file.

## Using the camera

**PHOTO** keeps camera controls available and stops live Vision analysis. **COACH** is the initial mode and adds a single primary subject, one suggestion at a time and a level reading when supported.

| Action | Control |
| --- | --- |
| Focus and meter | Tap the subject. A yellow square marks the tap. |
| Choose a coaching subject | In Coach, hold for about 0.4 seconds. Lift inside a dashed candidate. Green corners indicate a composition lock. Tap **Release** to return to automatic selection. Focus and exposure stay independent. |
| Zoom | Pinch or tap a device-specific preset. Pinch values between presets appear separately. Available focal lengths vary. AVFoundation can use digital crop or change the physical lens according to scene conditions. |
| Adjust brightness | Tap **±**, drag the exposure compensation slider, tap the EV value to reset, then tap the checkmark. |
| Flash and timer | Use the top-left controls. Flash choices depend on hardware. Set the timer to off, 3 or 10 seconds. Tap the shutter during a countdown to cancel. |
| Grid and diagnostics | The grid is independent of coaching. Under **…**, enable **Diagnostics**, then **Compare raw boxes** to see orange Vision rectangles beside the stabilized corners. |
| Revisit a photo | The lower-left thumbnail opens the most recent saved preview from this app session. Retaken photos are discarded. No library browsing permission is needed. |

The app uses only native Apple frameworks. It keeps live buffers on the serial frame queue and never saves or uploads them. It uses an in-memory preview for the thumbnail. No credentials, dependencies, custom models or backend are required.

## Data flow

```text
Rear camera → AVCaptureSession                         CameraService actor
                 ├─ preview layer ───────────────────→ 3:4 viewfinder
                 ├─ photo output → original + preview → review → Save → Photos
                 └─ video data output                 serial frame queue
                        ↓ Coach only, sampled at up to 4 Hz
                 VisionAnalyzer + scene change sample
                        ↓ newest observation only
                 CameraViewModel                       main actor
                        ↓
                 CoordinateConverter → CompositionAnalyzer
                        ↓
                 SubjectTracker → stabilized geometry → overlay
                        ↓
                 GuidanceFilter + RecommendationEngine → advice
```

## Static images

Debug builds provide **… → Open test image…**, **Sample scene** and **Return to camera**. The simulator starts with a generated image. Files are oriented, displayed in full and analyzed once. A still has no live frequency or temporal history. The two-mode control switches coaching visibility for the sample. Debug samples are separate from the photo capture flow.

For an independent local check on a Mac with Xcode and macOS 14 or later, run the same Vision and composition code from Terminal or VS Code.

```sh
Tools/analyze
Tools/analyze "/path/to/test-image.jpg"
```

On the tested iOS 27.2 simulator, Vision completed the requests but could return no subject on the sample. The Mac command found the boat. There are no baked-in detections. Use the Mac command or a device to investigate empty simulator results.

## Automated checks

Use **Product → Test** or choose an installed simulator by name.

```sh
xcrun simctl list devices available
xcodebuild -project Framer.xcodeproj -scheme Framer -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO build test
xcodebuild -project Framer.xcodeproj -scheme Framer -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Stage 2.5 passed 33 tests on an iPhone 18 Pro simulator with Xcode 27.3, including all 18 earlier tests. An unsigned iPhone Release build succeeded. Tests cover deterministic geometry, subject association, jitter, switching, motion, lock loss, reacquisition, scene differences, zoom scales, late results, scoring, advice, sampling and EXIF loading. A simulator cannot validate the physical optics, flash or capture timing.

## Manual iPhone checklist

Record the device model, OS, lighting, active lens and any differences between the preview and full saved photo. Use subjects you have permission to photograph.

### Camera and capture

- [ ] Deny camera access, follow the Settings link, grant access and return. Confirm a single upright preview. Repeat after locking the phone, backgrounding, a camera interruption and review.
- [ ] Tap near, distant, bright and dark objects. Check the yellow marker, focus and metering. Drag EV both ways, reset to zero and compare preview and saved brightness.
- [ ] In both modes, pinch slowly and quickly across the range. Tap every offered preset, reverse a ramp and return to 1×. Compare the hardware factor, displayed value and active camera in Diagnostics. Try a single-wide phone and a multi-camera phone when available.
- [ ] Repeat lens transitions in daylight, low light and close focus. Confirm old boxes and advice clear and do not reappear at stale positions. Check that a new detection follows the same subject location on the preview.
- [ ] Position text or a grid near all four edges. Compare framing, orientation and zoom with the saved original at each preset. Inspect delivered pixel dimensions in Photos. Check a portrait scene for geometric distortion near the edges.
- [ ] Try available flash modes, including Auto in both bright and dark scenes. Verify flash behavior at capture and disabled controls on unsupported hardware.
- [ ] Take immediate, 3-second and 10-second shots. Cancel by tapping the shutter again and by backgrounding during countdown. Check rapid taps, review, Retake, Save, denied Photos access and a retry after granting permission.
- [ ] Open the thumbnail after saving. Verify Retake leaves the previous saved thumbnail intact and starting a new session clears it.

### Coaching and stability

- [ ] Compare raw boxes and stabilized corners on a stationary subject. Revisit a scene and record which subject is selected. Move a subject steadily, then pan quickly to a different scene.
- [ ] Frame two similar subjects. Vary their apparent sizes briefly, then persistently. Confirm switches require sustained evidence. Check a face within a larger salient region.
- [ ] Hold and lift on the secondary subject, confirm green corners, tap elsewhere to focus and verify the lock stays. Tap Release. Repeat with brief occlusion, prolonged disappearance and a new scene. A new subject must never inherit the lock after loss.
- [ ] Check centered, thirds and edge placements. Roll both ways near a visible horizon. Confirm a single appropriate tip and silence when evidence disappears.
- [ ] Switch to Photo during inference and back to Coach. Confirm boxes and advice clear immediately, grid and camera controls continue working, and Diagnostics reports Vision off in Photo.
- [ ] Measure Hz and Vision latency during sustained use with both modes. Compare responsiveness, heat, CPU, memory and dropped frames in Instruments. Record real device results separately from synthetic timings.
