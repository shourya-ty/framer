# Framer

Framer is an iPhone camera that helps you judge the shot in front of you and find other compositions in the same scene. Stage 3 adds photographic verdicts, Explore previews and guided capture. All analysis runs on the device. See the [implementation guide](docs/IMPLEMENTATION_GUIDE.md) for the pipeline, decisions and limitations.

## Run

1. Open `Framer.xcodeproj` in Xcode with Swift 6 and an iOS SDK. Select **Framer**. The deployment target is iOS 17. The project uses Xcode 16-style synchronized folders.
2. On a configured iPhone, select the phone and press **⌘R**. Keep your existing signing settings. For a fresh checkout without signing, choose your team and a unique bundle identifier under **Signing & Capabilities**.
3. Allow camera access, hold the phone upright and take a photo. **Retake** discards the shot. **Save** requests add-only Photos access and writes the original file.

## Using the camera

- **Photo** turns off live analysis. Focus, exposure, zoom, timer, flash and the optional grid stay available.
- **Coach** starts by default. Hold steady for a couple of seconds. Look for **Strong shot**, **Promising shot** or **Needs improvement** and one observation or action. Unclear scenes can stay unrated. A strong shot suppresses suggestions to move a subject onto a third.
- **Explore** looks for another photograph within the view. The outlined frame corresponds to the highlighted thumbnail. Tap any of up to three real previews to pin a guide. **As framed** means keep the current view. Sometimes there are no convincing alternatives.

In guided capture, pan or tilt first. When prompted, pinch or tap the offered zoom button. Framer checks the selected image again after zooming. If you see **Find the selected view again**, return to the previous view or tap **×** to resume discovery. **Aligned** means the observed content approximately fits the guide. A square or wide guide can leave extra space around it in the saved 3:4 photo. Only you operate the zoom and shutter. Framer saves the complete camera file without applying the guide as a crop.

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
                        ↓ Coach / Explore, sampled at up to 4 Hz
                 VisionAnalyzer + scene change sample
                        ↓ newest observation only
                 CameraViewModel                       main actor
                        ↓
                 CoordinateConverter → CompositionAnalyzer
                        ↓
                 SubjectTracker → stabilized geometry → overlay
                        ↓
                 ├─ GuidanceFilter + RecommendationEngine → subject / level advice
                 └─ visible snapshot + observations, about 1 Hz
                        ↓ PhotoEvaluator actor
                    scene metrics + optional Vision aesthetics → Coach verdict
                        ↓ Explore only
                    shortlist → score real crops → stable suggestions
                    pinned guide → verify selected view instead of searching
```

On iOS 18 and later Framer tries Apple's Vision aesthetics request. iOS 17 and unavailable requests use the same scene measurements without the learned signal. Light, contrast, edges, symmetry, repetition, quiet areas and subject placement can support a verdict. Exposure and fine detail stay separate from appeal. A dark scene, a utility flag or soft background alone never triggers a correction.

Explore tests up to 36 windows, checks subject preservation and source resolution, then compares up to four distinct crops with the full view. It favors useful changes and penalizes lost context. Neither Vision nor a rule can tell what you intended. Repeating textures can fool the guide, and an interesting crop can still cut through an undetected object. See the [Stage 3 notes](docs/IMPLEMENTATION_GUIDE.md#stage-3--aesthetic-assessment-and-discovery) for thresholds and limitations.

## Static images

Debug builds provide **… → Open test image…**, **Sample scene** and **Return to camera**. The simulator starts with a generated image. Files are oriented, displayed in full and analyzed once. A still has no live frequency or temporal history. Switch between Coach and Explore to compare the verdict, framing and previews. Selecting a still preview shows its outline without live movement instructions. Debug samples are separate from the photo capture flow.

For an independent local check on a Mac with Xcode and macOS 14 or later, run the same Vision and composition code from Terminal or VS Code.

```sh
Tools/analyze
Tools/analyze "/path/to/test-image.jpg"
Tools/analyze --pairs "/path/to/street.jpg" "/path/to/portrait.heic"
```

The optional `--pairs` flag writes JPEG sheets under `.build/comparisons/<run>/` for these explicit test inputs only. Read each row from left to right as the original, any ranked choices and a deliberately tight center crop. The terminal reports each assessment. Compare the images before reading the numbers. See the [evaluation notes](docs/IMPLEMENTATION_GUIDE.md#local-comparisons) for examples and a repeatable review method.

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

Stage 3 passed all 51 tests on the iPhone 18 Pro simulator with Xcode 27.3, including the 33 earlier tests. The unsigned iPhone Release build also succeeded. New coverage includes missing evidence, fallback, scene structure, crop boundaries, actual crop inference, budgets, ranking stability, modes and guide reacquisition.

Across 15 local stills the median assessment and discovery pass was 20.5 ms on the development Mac, excluding decoding and the initial Vision requests. This small tuning exercise cannot establish photographic quality or predict live phone speed. The camera, thermal behavior and alignment still need a physical iPhone.

## Manual iPhone checklist

Record the device model, OS, lighting, active lens and any differences between the preview and full saved photo. Use subjects you have permission to photograph.

### Camera and capture

- [ ] Deny camera access, follow the Settings link, grant access and return. Confirm a single upright preview. Repeat after locking the phone, backgrounding, a camera interruption and review.
- [ ] Tap near, distant, bright and dark objects. Check the yellow marker, focus and metering. Drag EV both ways, reset to zero and compare preview and saved brightness.
- [ ] In all three modes, pinch slowly and quickly across the range. Tap every offered preset, reverse a ramp and return to 1×. Compare the hardware factor, displayed value and active camera in Diagnostics. Try a single-wide phone and a multi-camera phone when available.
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
- [ ] Measure Hz and Vision latency during sustained use in all three modes. Compare responsiveness, heat, CPU, memory and dropped frames in Instruments. Record real device results separately from synthetic timings.

### Stage 3 field check

- [ ] In **… → Diagnostics**, check for a model result on a supported device and rules-only output on iOS 17 or when unavailable. Test a blank wall, skyline, repeated windows, quiet portrait, backlit silhouette and cluttered street. Note false praise, missing opportunities and unhelpful corrections.
- [ ] Hold the phone steady, then move slightly. Check that cards correspond to real pixels, stay in order and disappear on a scene change. Try a view without a detected subject. In Photo, confirm Vision switches off.
- [ ] Select an off-center card, pan before zooming and verify the zoom changes only after your input. Cover the lens, point elsewhere, return, change lenses and try a repeating pattern. The guide should ask to reacquire ambiguous content. Check that alignment stops the prompts.
- [ ] Take both the original and a guided shot. Inspect full dimensions and edges in Photos, especially for square or wide guides. Decide which picture you prefer and why. Count occasions where Explore found a view you would have missed.
- [ ] Check shutter response, timer, exposure, lock, mode switches and interruptions during analysis. Record assessment time, interval and crop count alongside tracking Hz. Compare heat and memory after several minutes in each mode.
