# Framer

Framer is an iPhone camera. **Guide** finds one shot in the scene and helps you line it up. **Coach** gives feedback on a picture you are already composing. **Photo** leaves the camera entirely to you. Everything runs on the device. See the [Stage 4 implementation and evaluation](docs/IMPLEMENTATION_GUIDE.md#stage-4--guided-photography).

## Run

1. Open `Framer.xcodeproj` in Xcode with Swift 6 and an iOS SDK. Select **Framer**. The deployment target is iOS 17. The project uses Xcode 16-style synchronized folders.
2. On a configured iPhone, select the phone and press **⌘R**. Keep your existing signing settings. For a fresh checkout without signing, choose your team and a unique bundle identifier under **Signing & Capabilities**.
3. Allow camera access, hold the phone upright and take a photo. **Retake** discards the shot. **Save** requests add-only Photos access and writes the original file.

## Using the camera

### Take a shot with Guide

1. Switch to **Guide** and pause. If there is no clear shot, slowly scan your surroundings and pause again. Framer only knows what has been in view.
2. Look at the small reference beside the direction. The corners show where that photograph sits in your current view. Follow one arrow at a time. Tap the circular arrows to skip the idea and look for another.
3. Center the view first. If a zoom button appears, tap it to apply the suggestion, or pinch manually. The camera checks the actual view after a zoom or lens change. **Find this view again** means the reference is still pinned. Return to the scene in the thumbnail or skip it.
4. When the frame and shutter ring turn green, **Ready to capture** and a light tap signal that the view matches. You can shoot at any time. Check focus and edges yourself. The shutter takes the complete high-resolution photo. Guide never applies a crop to the file.

### Other modes

- **Photo** turns off analysis. Focus, exposure, zoom, timer, flash and the optional grid stay available.
- **Coach** remains the startup mode. It acknowledges a strong photograph and may offer one suggestion about light, room around the subject, a distracting background or a clear tilt. Tap the information icon for **Why this works**. Weak evidence can leave the advice area blank.

| Action | Control |
| --- | --- |
| Focus and meter | Tap the subject. A yellow square marks the tap. |
| Choose a coaching subject | In Coach, hold for about 0.4 seconds. Lift inside a dashed candidate. Green corners indicate a composition lock. Tap **Release** to return to automatic selection. Focus and exposure stay independent. |
| Zoom | Pinch or tap a device-specific preset. Pinch values between presets appear separately. Available focal lengths vary. AVFoundation can use digital crop or change the physical lens according to scene conditions. |
| Adjust brightness | Tap **±**, drag the exposure compensation slider, tap the EV value to reset, then tap the checkmark. |
| Flash and timer | Use the top-left controls. Flash choices depend on hardware. Set the timer to off, 3 or 10 seconds. Tap the shutter during a countdown to cancel. |
| Grid and diagnostics | The optional thirds grid hides while a guide is pinned. Under **…**, enable **Diagnostics** for roll, technique evidence, crop decisions and timing. **Compare raw boxes** shows orange Vision rectangles beside stabilized corners. |
| Revisit a photo | The lower-left thumbnail opens the most recent saved preview from this app session. Retaken photos are discarded. No library browsing permission is needed. |

The app uses only native Apple frameworks. It keeps live buffers on the serial frame queue and never saves or uploads them. It uses an in-memory preview for the thumbnail. No credentials, dependencies, custom models or backend are required.

## Data flow

```text
Rear camera → AVCaptureSession                         CameraService actor
                 ├─ preview layer ───────────────────→ 3:4 viewfinder
                 ├─ photo output → original + preview → review → Save → Photos
                 └─ video data output                 serial frame queue
                        ↓ Coach / Guide, sampled at up to 4 Hz
                 VisionAnalyzer + scene change sample
                        ↓ newest observation only
                 CameraViewModel                       main actor
                        ↓
                 CoordinateConverter → CompositionAnalyzer
                        ↓
                 SubjectTracker → stabilized geometry → overlay
                        ↓
                 ├─ GuidanceFilter → stable roll → contextual Coach advice
                 └─ visible snapshot + observations, about 1 Hz
                        ↓ PhotoEvaluator actor
                    shared color, tone and edges → techniques + optional Vision aesthetics → verdict
                        ↓ Guide only
                    find a relationship → check real reachable views → confirm one idea
                    pinned reference → register current pixels → direction or readiness
```

On iOS 18 and later Framer tries Apple's Vision aesthetics request. iOS 17 and unavailable requests use the same scene measurements without the learned signal. Light, contrast, edges, symmetry, repetition, quiet areas and subject placement can support a verdict. Exposure and fine detail stay separate from appeal. A dark scene, a utility flag or soft background alone never triggers a correction.

Guide looks for relationships such as light above a detailed foreground, two contrasting colors, a face in its setting or repeating windows. It can work without a detected subject. It considers up to 36 plans and evaluates at most four real crops in addition to the full view. Each reference keeps the viewfinder’s aspect ratio. While a shot is pinned the search pauses and a lighter check compares the current image with that reference.

Only visible content can become a target. Names such as **A pool of light** describe brightness differences. Framer cannot identify a particular object, guarantee a reflection, infer depth or promise a better photo. Repeated textures, changing light, movement within the scene and lens transitions can break alignment. The [implementation guide](docs/IMPLEMENTATION_GUIDE.md#stage-4--guided-photography) describes the safeguards and the separate on-device model experiment.

## Static images

Debug builds provide **… → Open test image…**, **Sample scene** and **Return to camera**. The simulator starts with a generated scene. A still uses the whole upright image and gets one analysis. In Guide, choose **… → Compare frames…** to see the input, proposed view and a simulated attempt to follow the directions. A still never triggers live capture readiness. The comparison can also import a matching Stage 3 JSON report.

For an independent local check on a Mac with Xcode and macOS 14 or later, run the same Vision and composition code from Terminal or VS Code.

```sh
Tools/analyze
Tools/analyze --guide "/path/to/room.jpg" "/path/to/facade.jpg"
Tools/analyze --portrait-guide "/path/to/room.jpg"
Tools/analyze --pairs "/path/to/street.jpg" "/path/to/portrait.heic"
Tools/analyze --compare "/path/to/room.jpg" "/path/to/facade.jpg"
```

**--guide** writes numbered sheets under `.build/comparisons/<run>/` for the local samples you supply. Read left to right as the unguided image, the idea and the simulated result. A single image means Guide kept searching. **--portrait-guide** begins each trial with a centered 3:4 view and runs Vision again. Inspect the edges and choose which photograph you prefer before opening the log. The log includes directions, tracking failures, overlap and timings. These replays cannot establish usability on a phone.

**--pairs** runs the older Explore search with a tight center control. **--compare** also compiles Stage 3 from local Git commit `c5f7383`. It leaves the checkout alone. The JPEG order is original, Stage 3, legacy Explore and tight control. The numbered JSON contains the Stage 3 measurements. Open that JSON via **Load Stage 3 report…** with the same full image in the Debug comparison. Current Coach calculations can differ from historical results. Keep test images and reports private.

Simulator Vision returned the same strongly negative aesthetic score on two unrelated fixtures. The simulator uses rules by default. Use the launch argument `-FramerSimulatorAesthetics` to inspect its Vision scores, `-FramerGuide` to start in Guide and `-FramerDiagnostics` for diagnostics. Simulated subject detections can be empty. Use a device to evaluate camera behavior.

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

Stage 4 passed 90 simulator tests, the signed iPhone Debug build and the unsigned iPhone Release build with Xcode 27.3. On 44 local inputs Guide suggested eight reframes, kept eleven views and passed on 25. The [comparison notes](docs/IMPLEMENTATION_GUIDE.md#photographic-review) cover the shots that worked, the ones that lost context and the limits of that exercise.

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

### Stage 4 photographic field check

- [ ] Take a quick unguided photo first. Switch to Guide from the same place. Record the idea, then try to take that picture using only the directions. Compare the two full files before opening Diagnostics. Which one would you keep? Did you notice something new? Record skipped or missed shots too.
- [ ] Try an ordinary room, a sunlit wall with a shadow, objects of contrasting colors, a facade, an open landscape and a person in their surroundings. Look for cut hands, lost context, false patterns and unnecessary movement. Check a blank wall and a deliberately sparse view.
- [ ] Follow a diagonal reframe. Overshoot, cover part of the scene, change zoom manually, cross a lens switch, leave the scene and come back. The old target must persist until skip, capture or mode change. Look for false readiness, reversed arrows or a reference that cannot be recovered.
- [ ] Tap the suggested zoom. Verify the displayed factor, actual framing and fresh confirmation. Take a shot before readiness, a ready shot and a timed shot. Check the saved dimensions, edges and lens quality. A reference never changes the saved file.
- [ ] In Coach, check a strong portrait, backlighting, low light, clutter and intentional negative space. Verify one justified action at most and an optional explanation. Compare heat, frame rate and shutter response across all modes after several minutes.
