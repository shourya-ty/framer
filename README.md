# Framer

Framer is an iPhone camera. **Guide** finds one shot in the scene and helps you line it up. **Coach** gives feedback on a picture you are already composing. **Photo** leaves the camera entirely to you. Choose whether to save immediately or open **Review** for suggestions and editing. Camera and editing analysis run on the device.

## Run

1. Open `Framer.xcodeproj` in Xcode with Swift 6 and the iOS 27 SDK or later. Select **Framer**. The deployment target is iOS 17. The project uses Xcode 16-style synchronized folders.
2. On a configured iPhone, select the phone and press **⌘R**. Keep your existing signing settings. For a fresh checkout without signing, choose your team and a unique bundle identifier under **Signing & Capabilities**.
3. Allow camera access and take a photo in portrait or either landscape direction. **Retake** discards the unsaved shot. **Save Original** requests add-only Photos access and writes the original file immediately, even while Review is checking the picture.

## Using the camera

### Set up the camera

Tap a mode name or swipe horizontally across the names. The shutter stays in place. The first tip changes with the mode. Tap it to learn about all three modes, dismiss it with **×**, or start shooting. Revisit **… → Camera settings → How to use Framer** at any time.

Open **… → Camera settings**. Choose **Default mode**, **After capture** and **Aspect ratio**. The defaults are Coach, Review and 4:3. Grid, level, light and focus suggestions, haptics and front-camera mirroring also persist on this iPhone. **Reset Preferences** returns to the defaults. Switching modes while shooting leaves the next launch preference alone. Zoom, exposure, focus and timer choices are temporary. **About Framer** shows the installed version, build and privacy details.

- Tap the ratio at the edge of the viewfinder for **4:3**, **3:2**, **16:9** or **1:1**. The long side follows the interface. Black space outside the viewfinder is excluded from the intended picture. A frame never cuts pixels out of the original camera file.
- Turn the phone with iOS rotation lock off. Landscape moves the shutter to the side and places editing controls beside the photograph. With rotation lock on, the camera follows the locked interface. Turning, switching cameras or changing the frame releases the subject lock and restarts live Guide search.
- Use the camera flip button when available. **Mirror front camera** defaults to on for both the selfie preview and the photo. Try the timer for a group. Focus, metering, flash and zoom depend on the active camera. Face boxes help with placement, margins and lighting. Framer performs no identity recognition or beauty processing.
- The optional level uses motion while the viewfinder is open. The center line turns green near level and disappears when the phone is nearly flat or too tilted. It works in Photo with Vision off.
- On iOS 17.2 or later, release a supported volume or Camera Control shutter button while the viewfinder is active. The timer and current save choice apply. On compatible devices with iOS 18 or later, Camera Control also offers system zoom. Screen controls remain available.

### Optional personalization

Open **… → Camera settings → Personalization** and turn on **Personalize Guide and Looks**. It starts off. **Learned preferences** shows consistent choices once you have saved enough different pictures. You can keep using the camera with an empty profile.

- Guide can give a wider or closer frame a small advantage when two valid ideas are nearly tied. Learning requires a ready Guide shot with both framings available, followed by an explicit save in Review. A manual crop, a skipped idea or losing the target gives no framing vote.
- Looks can move a treatment earlier in the strip. Original or As framed stays selected. Repeatedly saving a look at a similar reduced strength can reveal **Use 65%** or another value beside that look’s ruler. Tap to use it or keep adjusting yourself. The normal starting strength stays at 100%.
- Framer learns from the edits in successfully saved copies. Save Both counts once. Previewing, resetting an edit, retaking, automatic saves and failed writes do not teach it. Live camera settings and Coach stay independent.
- Turning the switch off stops learning and ranking. Turning it back on restores the profile. **Reset Preferences** pauses personalization along with restoring camera defaults. **Reset learned preferences → Erase and turn off** deletes the profile.

The profile contains local numerical summaries and two time limits for bursts. It is excluded from backup. No photos, location, faces, library identifiers or individual choices are stored in the profile. See [how confidence and ranking work](docs/IMPLEMENTATION_GUIDE.md#stage-9--personalized-photography-intelligence).

### Precision zoom

Tap a preset for a smooth move to that value. To frame more precisely, hold any preset briefly or start dragging across the row. The curved ruler opens at your current zoom. Slide left to zoom in and right to zoom out. Stop anywhere in the supported range. Tap outside to close it immediately or lift and wait about 1.35 seconds. Closing keeps your framing. Pinch and Camera Control still work.

- Read the current value at the lime line. Dots mark lens positions. Other marks can include crop presets. The camera may keep the same lens in low light or at close range. The range and presets depend on the active camera.
- Crossing a lens position while dragging can give a light tap. Turn it off under **… → Camera settings → Haptic feedback**. With VoiceOver, swipe up or down on a preset or the dial to move to the next tenth. Use **Open zoom dial** for a persistent ruler and double-tap it to close.
- Shoot while adjusting. A direct drag uses your latest request. A preset move stops at the zoom the camera has reached. Guide keeps its reference and checks the new view before confirming alignment.

### Decide what happens after a shot

| After capture | What happens |
| --- | --- |
| **Review** | Inspect the shot before saving. Retake discards it. Save Original keeps the entire camera file. |
| **Quick Capture** | Automatically saves **only the full original**, including content outside a square or wide frame. The preview stays live. Once the camera delivers the file and is ready again, you can shoot while the previous write finishes. Tap the last shot to export the frame separately. |
| **Save and Review** | Opens Review while saving the full original. **Close** lets the write finish while you return to shooting. After **Original saved**, **Save Framed** or **Save Edited** creates a separate copy. |

The viewfinder briefly darkens when a shot is accepted. Haptic feedback follows the existing preference. Framer allows up to two outstanding automatic shots, fewer under memory or thermal pressure. While a write is pending, look for the saving count. The shutter waits when the queue is full. The thumbnail, camera switch and settings menu return when saving finishes. A check on the thumbnail and a VoiceOver announcement confirm a successful write.

A failed automatic save opens or stays in Review, even if you already closed that shot. Finish the current review first if necessary. Grant add-only access in Settings or free storage and tap **Retry Original** or **Save… → Save Original** if there’s a frame or edit. Resolve each failed photo individually. The previous thumbnail stays until a write succeeds. **Keep Framer open until saving or recovery finishes.** Pending files live in memory and can be lost if the process exits.

Review starts with a smaller upright decode of the captured file on large photos. Detail improves as the editing image becomes available. You can retake or save the original during preparation. For a quick retake the camera can remain active for up to three seconds in Review. Live analysis pauses immediately. Leaving the app stops the camera.

### Open an existing picture

Tap the empty photo button or **… → Choose photo…** to use the system Photos picker. Once you have saved a photo, the thumbnail opens that session’s last saved file in Review. The picker is still available under **…**. Framer does not request library browsing access. An iCloud download may require a connection. Cancel during loading to return to the camera.

JPEG, HEIF/HEIC and PNG stills open upright at their existing aspect ratio. The picker provides the selected representation. Make an adjustment or choose a style, then tap **Save Edited**. This saves a separate SDR JPEG. The source stays untouched. RAW, animated media and Live Photo motion editing are outside this workflow.

### Take a shot with Guide

1. Switch to **Guide** and pause. If there is no clear shot, slowly scan your surroundings and pause again. Framer only knows what has been in view.
2. Look at the small reference beside the direction. The corners show where that photograph sits in your current view. Follow one arrow at a time. Tap the thumbnail to enlarge the suggested photograph. **Done** returns to the same target. **Skip** releases the idea and looks for another.
3. Center the view first. If a zoom button appears, tap it to apply the suggestion, or pinch manually. The camera checks the actual view after a zoom or lens change. **Find this view again** means the reference is still pinned. Return to the scene in the thumbnail or skip it.
4. Pause when the framing lines up. If a setting could help, tap the suggestion for an explanation. Tap **Apply** or **Focus** to see the change in the live preview. Tap **Undo** at the top to restore the previous setting. Tap **×** to keep your current settings. Framer checks the result against the same reference.
5. When the corners and shutter ring turn lime, **Ready to capture** and a single light tap (if enabled) signal that the view matches. You can shoot at any time. Check focus and edges yourself. The shutter takes the complete high-resolution photo. Guide never applies a crop to the file.

### Capture suggestions

Guide and Coach can suggest protecting bright detail, lifting a backlit face or focusing on a face away from the current focus point. A brightness change affects the entire photo. Check both the subject and background in the preview. Framer leaves ISO, shutter speed and white balance under camera control. Automatic processing can produce a different result from the preview.

You can always press the shutter without accepting an adjustment. Applied settings can persist across shots. **Undo** is available while the camera still matches the applied setting. Use **±** and tap the EV number to reset exposure compensation to zero. A manual focus tap takes precedence over focus suggestions.

In **Review**, open **… → Photo details** for the camera reading just before the shot and any available original file details. Missing tags stay unknown. See the [capture implementation and evaluation](docs/IMPLEMENTATION_GUIDE.md#stage-5--intelligent-capture).

### Other modes

- **Photo** turns off live analysis. Focus, exposure, zoom, timer, flash and the optional grid stay available. All three modes share Review.
- **Coach** is the default startup mode. It acknowledges a strong photograph and may offer one suggestion about light, room around the subject, a distracting background or a clear tilt. Tap the information icon for **Why this works**. Weak evidence can leave the advice area blank.

| Action | Control |
| --- | --- |
| Focus and meter | Tap the subject. Yellow corners briefly mark the tap. VoiceOver also offers center focus and, in Coach, a separate lock action for a visible subject. |
| Choose a coaching subject | In Coach, hold for about 0.4 seconds. Lift inside a dashed candidate. Green corners indicate a composition lock. Tap **Release** to return to automatic selection. Focus and exposure stay independent. |
| Zoom | Pinch or tap a preset. Hold or slide across the row for [precision zoom](#precision-zoom). |
| Adjust brightness | Tap **±**, drag the exposure compensation slider, tap the EV value to reset, then tap the checkmark. |
| Flash and timer | Flash stays on the top or left edge where supported. Choose **… → Self-timer** for 3 or 10 seconds. The active timer appears beside flash. Tap it to change or turn it off. Press the shutter during a countdown to cancel. |
| Grid and diagnostics | Toggle **… → Thirds grid**. The grid hides while a Guide target is pinned. Under **…**, enable **Diagnostics** for roll, technique evidence and crop decisions. Timing is available in Debug. **Compare raw boxes** shows orange Vision rectangles beside stabilized corners. |
| Revisit a photo | The thumbnail opens this session’s last saved image for editing. Retaken photos are discarded. No library browsing permission is needed. |

The app uses only native Apple frameworks. It keeps live buffers on the serial frame queue and never saves or uploads them. It keeps one recent encoded photo and a small thumbnail alongside any current review and bounded pending saves. No credentials, dependencies, custom models or backend are required.

## Review and edit

Review opens on your chosen frame. **Retake** discards an unsaved shot and **Save Original** keeps the full camera file. Both work during preparation. Tap the photo to hide the controls, then tap again to bring them back.

1. **Try a recommendation.** When a starred preview appears, tap it for a temporary comparison. **Cancel** restores your previous edit. **Apply** keeps the change. Open **… → Photo details** for the reasoning, Guide intent and camera readings.
2. **Looks** opens a strip of previews made from your photo. Swipe to browse and tap to select. The star marks the recommendation. The intensity ruler appears after selection. Each new look starts at 100%. **… → All looks** groups corrections and creative options. Natural, Cinematic, Film, Moody, Vibrant and Monochrome appear when applicable. Suggested edits respect a pinned Guide shot’s framing and color.
3. **Edit** opens **Light**, **Color** and **Crop**. Choose a group for its ruler, then tap another icon to switch adjustments. Dots mark changed values. Crop offers straightening and four edges measured in percentages. The back arrow returns to the groups, then to Review. Manual changes, including zero, stay fixed when switching looks.
4. Drag the ruler left to increase or right to decrease. Tap **−** or **+** for one step. VoiceOver supports adjustable actions. Double-tap the ruler to reset, or tap a manual adjustment’s value. **Original** or **As framed** stays beside the looks. Selecting it or **… → Reset all** clears the look and manual changes. Undo and Redo appear when available. Each drag uses one of 40 undo steps.
5. Hold the photo to see the full original and release to resume. You can also use **Compare** in Review or **… → Compare original** in a tool, then **Show edit**.
6. **Save…** offers **Save Both**, **Save Edited** (or **Save Framed** for an unedited crop from the camera) and **Save Original** when the source is unsaved. **Save Both** creates two assets and shows the copy in the recent thumbnail. For an imported or already saved original, tap **Save Edited** or **Save Framed** to save the copy directly. **Close** returns to shooting. Discarding edits or a failed write asks for confirmation.

**Save Both to keep the source alongside the edit.** Only the original preserves the exact camera file, HDR data and full metadata. Save Edited alone keeps only the rendered copy. The copy is a high-quality SDR JPEG made from the full source with your crop, selected camera tags and an sRGB or Display P3 profile. The review display is SDR. Recipes and undo history live only in the current review. See [editing decisions and limitations](docs/IMPLEMENTATION_GUIDE.md#stage-6--intelligent-photo-review-and-editing).

## Data flow

```text
Front or rear → AVCaptureSession                         CameraService actor
                 ├─ preview layer ───────────────────→ selected frame
                 ├─ photo output → original bytes → auto-save and/or Review → Photos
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
                    pinned reference → register current pixels → direction or aligned view
                    Coach / aligned Guide → check light, subject and camera state → optional action
```

On iOS 18 and later Framer tries Apple's Vision aesthetics request. iOS 17 and unavailable requests use the same scene measurements without the learned signal. Light, contrast, edges, symmetry, repetition, quiet areas and subject placement can support a verdict. Exposure and fine detail stay separate from appeal. A dark scene, a utility flag or soft background alone never triggers a correction.

Guide looks for relationships such as light above a detailed foreground, two contrasting colors, a face in its setting or repeating windows. It can work without a detected subject. It considers up to 36 plans and evaluates at most four real crops in addition to the full view. Each reference keeps the viewfinder’s aspect ratio. While a shot is pinned the search pauses and a lighter check compares the current image with that reference.

Only visible content can become a target. Names such as **A pool of light** describe brightness differences. Framer cannot identify a particular object, guarantee a reflection, infer depth or promise a better photo. Repeated textures, changing light, movement within the scene and lens transitions can break alignment. The [implementation guide](docs/IMPLEMENTATION_GUIDE.md#stage-4--guided-photography) describes the safeguards and the separate on-device model experiment.

## Static images

Debug builds provide **… → Open test image…**, **Sample scene** and **Return to camera**. The simulator starts with a generated scene. A still uses the whole upright image and gets one analysis. In Guide, choose **… → Compare frames…** to see the input, proposed view and a simulated attempt to follow the directions. A still never triggers live capture readiness. The comparison can also import a matching Stage 3 JSON report.

Use **… → Review test photo…** in Debug to exercise editing with a local file. Use `-FramerLeft`, `-FramerRight` or `-FramerPortrait` to request a simulator interface orientation. The simulator argument `-FramerReview` opens the sample in Review. Add `-FramerAdjust` to open Light, or `-FramerFixture` to use `Documents/FramerReview.jpg` in the simulator app container.

To inspect camera layouts in the Debug simulator, use `-FramerScene` followed by one of `photo`, `coach`, `strong`, `search`, `guide`, `align`, `ready`, `target`, `exposure`, `welcome`, `settings` or `about`. Add `-FramerFormat 16:9` in the Photo fixture to inspect a ratio. Try `-FramerScene align -FramerDial -FramerZoom 1.7` with `-FramerPortrait`, `-FramerLeft` or `-FramerRight`. The zoom argument uses displayed units. The fixture changes the controls over a static picture and simulates guidance. It cannot show actual lens changes or capture timing. For editing, combine `-FramerReview` with `-FramerScene looks`, `gallery`, `preview`, `strength`, `edited`, `compare`, `immersive`, `tools`, `light`, `color`, `crop` or `save`. Available treatments still depend on the image.

For an independent local check on a Mac with Xcode and macOS 14 or later, run the same Vision and composition code from Terminal or VS Code.

```sh
Tools/analyze
Tools/analyze --guide "/path/to/room.jpg" "/path/to/facade.jpg"
Tools/analyze --portrait-guide "/path/to/room.jpg"
Tools/analyze --capture "/path/to/test.jpg"
Tools/analyze --capture-pair "/path/to/automatic.heic" "/path/to/adjusted.heic"
Tools/analyze --edits "/path/to/portrait.heic" "/path/to/street.jpg"
Tools/analyze --personalize "/path/to/portrait.heic" "/path/to/street.jpg"
Tools/analyze --pairs "/path/to/street.jpg" "/path/to/portrait.heic"
Tools/analyze --compare "/path/to/room.jpg" "/path/to/facade.jpg"
```

**--guide** writes numbered sheets under `.build/comparisons/<run>/` for the local samples you supply. Read left to right as the unguided image, the idea and the simulated result. A single image means Guide kept searching. **--portrait-guide** begins each trial with a centered 3:4 view and runs Vision again. Inspect the edges and choose which photograph you prefer before opening the log. The log includes directions, tracking failures, overlap and timings. These replays cannot establish usability on a phone.

**--capture** prints original metadata and an isolated assessment with assumed automatic settings. **--capture-pair** also writes a side-by-side `pair.jpg` for two files you supply, automatic on the left. Use the full originals to judge fine detail. These commands never change the originals or simulate camera processing.

**--personalize** compares neutral, sparse, conflicting and two consistent synthetic profiles on identical candidate sets. It writes private comparison sheets under `.build/comparisons/` and prints counts and timing. Use the same files in the same order with `--baseline-cost` and `--profile-cost` for runs without sheets. These commands have no access to your iPhone profile.

**--edits** uses explicit local files and available file exposure bias. It has no live Guide history. Read the numbered sheet as original, primary recommendation and decoded full-size export. A single picture means keep the original. Inspect `N-1.jpg` at full size when present. The log lists optional styles and rejected renders.

**--compare-edits** takes a saved Stage 6 `--edits` log followed by the same files in order. Keep the previous comparison folder in place. The private `N-review.jpg` sheets show the original, previous and new recommendations, alternatives and rejected renders with their settings and reasons. See the [Stage 6.5 evaluation](docs/IMPLEMENTATION_GUIDE.md#stage-65--creative-intelligence-and-editing-refinement).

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

Stage 9 passed all 218 tests on each of the iPhone 18 Pro and iPhone 17e simulators. See the [personalization evaluation](docs/IMPLEMENTATION_GUIDE.md#stage-9--personalized-photography-intelligence). See [zoom, app icon and verification](docs/IMPLEMENTATION_GUIDE.md#stage-85--precision-zoom-and-product-identity) for the scope of the tests and visual checks. See [Stage 7.5 measurements and limitations](docs/IMPLEMENTATION_GUIDE.md#stage-75--camera-performance-and-responsiveness) for matched simulator and Mac results.

## App icon

Edit [Framer.svg](Framer/Assets.xcassets/FramerMark.imageset/Framer.svg) for the mark in About Framer. Run `xcrun swift Tools/RenderIcon.swift` from the project root on macOS to rebuild the default, dark and tinted AppIcon images. The script sets the palette for each appearance.

## Manual iPhone checklist

Record the device model, OS, lighting, active lens and any differences between the preview and full saved photo. Use subjects you have permission to photograph.

### Stage 9 field check

1. Start in Release with Personalization off and **After capture → Review**. Write down the Looks order and star for several test photographs. Enable personalization and check for a neutral summary. Take a few Quick Capture shots, try Save and Review, cancel a preview and retake. Check that these do not establish a preference.
2. Across two or more sessions, use at least seven **different** photographs with several available Looks. Leave at least 90 seconds between successful saves. Pick the same look when it fits, deliberately set about 65% and save an edited copy. Include Save Both and one denial followed by a retry. Reopen the app and check the summary, optional strength and undo. Original should still be selected at the start of each review.
3. Try consistent manual warmth or contrast adjustments of at least four points on separate photos without a look. Repeat in the opposite direction over several sessions. Check that earlier conclusions weaken. Reopen the original test set with personalization on and off. Record unchanged and questionable choices as well as useful changes.
4. With Review selected, try Guide in scenes with room for a closer and wider shot. Follow the cue, wait for readiness and explicitly save. Repeat across scenes and sessions. Compare a skip, an early shutter, a manually cropped copy and a lens change. A framing summary can take longer because many scenes have only one valid choice. Confirm that the reference holds and that readiness requires fresh alignment.
5. Pause, relaunch, re-enable and check that the summary returns. **Reset learned preferences** permanently erases it. Confirm that re-enabling after reset is neutral. Repeat the [zoom checks](#stage-85-field-check) and [camera benchmark](#stage-75-iphone-benchmark) with the switch on and off. Check first preview, shutter, delivery, retake, temperature and memory on the same phone.

### Stage 8.5 field check

- [ ] Use Release on a real phone. Frame lettering near the edges in daylight and indoors. Tap each preset, hold a different preset without moving, then drag directly. Try 1.2×, 1.7×, 2.4× and 3.8× where supported. Check for jumps on opening, immediate reversal at both limits, and the same framing after timeout or an outside tap.
- [ ] Scrub rapidly across several lens positions, alternating with pinch, presets and Camera Control. Check the readout against the preview after each move. Flip front and back during motion. Watch for stale values, stalls, jumps and temporary loss of preview. Repeat in portrait and both landscape directions.
- [ ] Cross a dotted mark slowly, hover and reverse slightly. Expect one light tap, then another only after moving clear and crossing again. Check a crop-only preset and repeat with haptics off. Test focus, Coach subject lock, EV and mode changes. With VoiceOver, check the value, adjustable steps and dismissal. Repeat with Reduce Motion.
- [ ] Pin a Guide shot. Zoom past the target, cross a lens position, cover the scene and come back. Check that the same reference, movement cue and shutter remain accessible, and that readiness only returns after the camera sees the target again.
- [ ] Take ten shots at rest, ten during scrubs and ten partway through preset moves in matched light. Try both screen and hardware shutters. Compare request and delivery times with the [Stage 7.5 benchmark](#stage-75-iphone-benchmark), record missed inputs and inspect framing, orientation, lens metadata and original dimensions in Photos. Repeat with Quick Capture and after a timer.
- [ ] Check the Home Screen icon with light, dark and tinted appearances where supported. Check the transition into the camera and compare **About Framer** with the installed version and build.

### Stage 8.1 field check

- [ ] Save an original immediately and retake another during preparation. Try each frame. Confirm that a copy-only save warns about the unsaved original, and check both assets after Save Both.
- [ ] Try a recommendation, cancel, pick a different look and adjust its strength. Open Edit and change exposure, color and one crop edge. Hold to compare, release, then tap twice slowly to hide and restore the same tool. Check Undo, Redo and Reset all.
- [ ] Find timer and grid, focus in Coach and follow a Guide cue through capture. Check that the shutter stays responsive. Repeat in landscape, with VoiceOver, Reduce Motion and the largest text size. Check the save warning and all choices.

### Stage 8 field check

Compare with the previous Stage 7.5 Release on the same phone. See the [interface decisions and verification](docs/IMPLEMENTATION_GUIDE.md#stage-8--camera-and-editing-interface).

- [ ] Dismiss the introduction and reopen help. Tap and swipe modes one-handed. Check stable framing and shutter position on both cameras, all four ratios and both landscape directions. Pinch, tap to focus, change EV and lock a Coach subject.
- [ ] Check one useful tip and **Why this works** against the scene. In Guide, enlarge, return, skip, pan, tilt, apply zoom, obscure the target and reacquire. Check for one haptic per confirmed alignment. Shoot during search and alignment.
- [ ] Compare cold launch, shutter feedback, immediate retake, delayed retake and 20 Quick shots. Test low light, heat and a maximum-resolution capture. Use the [benchmark](#stage-75-iphone-benchmark) for timings.
- [ ] Try all capture behaviors and save choices. Test denial, retry and closing during a write. Count assets and verify the most recent thumbnail, HDR original and SDR copy. Reopen a recent shot and import another.
- [ ] Switch looks while rendering. Preview, cancel, adjust intensity, override a value to zero, crop, undo a drag and compare. Repeat with VoiceOver, larger text, Increase Contrast, Reduce Motion and haptics off.

### Stage 7.5 iPhone benchmark

Use one phone, the same iOS version, signing and build configuration, lens, frame, flash setting, subject distance and lighting for both versions. Use Stage 7 at `27a00a0` as the control. Record free storage, power mode, temperature and battery state. Separate permission prompts and test with the timer off. Let the phone cool between runs.

In Debug, open **… → Camera settings → Performance** after each series. Record the latest samples, median, p95, sample count and active hardware capabilities. Clear timings between scenarios. History resets at process exit. Use a signed Release build without the debugger for conclusions. In Instruments use App Launch for total process startup, Points of Interest for Framer intervals, Time Profiler and Animation Hitches for responsiveness, and Allocations and Energy Log for sustained work. Compare both builds with the same external recording method for visible events. Film the screen and tapping finger at high frame rate using a second device and a non-sensitive test chart. Count frames and divide by the recording rate. Framer's display markers estimate the next refresh.

- [ ] **Cold and warm launch.** Set each starting mode in turn. Terminate the app and launch from the Home Screen ten times per mode. Record tap to first UI, moving preview and enabled shutter. Try shooting immediately. Record each launch separately. Repeat after ten background/foreground cycles without terminating. Confirm the camera indicator clears in background and a single preview returns.
- [ ] **Photo, Coach and Guide.** For each mode take 20 daylight shots in Review. Include Guide search, following a pin and readiness. Record acceptance to feedback, request, photo delivery, original bytes and initial visible review. Note the first usable frame, alignment, tracking gaps and missed taps. Repeat in low light with flash off and Auto separately. Compare skin, shadows, text, edges, exposure, dimensions and EXIF against the control.
- [ ] **Retake and save.** Alternate immediate retakes with 5-second reviews and time return to an enabled shutter. Save Original during preparation. Switch styles rapidly, undo, export a full-size copy and Save Both. Repeat with Save and Review, closing before and after confirmation. Check for stale images, changed framing, mirroring or duplicate assets.
- [ ] **Quick Capture.** Take 20 numbered shots as soon as the shutter enables. Record every acceptance, time to next shutter, queue saturation, actual save duration and Photos asset count. Turn between shots and check each file's orientation and order. Repeat during low light, denial, interrupted writes and retry. Verify any pending originals remain recoverable while the process lives.
- [ ] **Sustained load.** Repeat for five minutes per mode, including front/rear switches and large exports. Inspect CPU, memory peaks and settled footprint, dropped frames, camera indicator, thermal state and shutdown. Compare Photo with Coach and Guide for preview stutter.

The iPhone goals are under 1.5 s to a usable cold viewfinder, 50 ms to visible shutter feedback, 500 ms to a daylight captured preview and 500 ms to the next Quick shot where hardware permits. Check smoothness separately. No physical-device target has been verified.

### Stage 7 field check

- [ ] Record model, OS, free space, light and thermal state. Cold-launch into each preferred mode, time the first usable shutter and repeat from the background. Change all preferences, relaunch, reset and verify the defaults. Check that EV, subject lock, timer and zoom do not return after backgrounding.
- [ ] On each camera and in Photo, Coach and Guide, try portrait and both landscape directions with every ratio. Place readable text, a face and a straight edge near each corner. Check preview, raw boxes, grid, level, tap location and the full original. Compare every edge with Save Framed and an edited export in Photos. Inspect pixel dimensions, orientation and mirror direction.
- [ ] Turn 90° and 180° while searching, following an arrow, locked, adjusting EV, pinching and during timer and shutter processing. Confirm fresh guidance in the new frame and a fixed orientation for the shot already taken. Try rotation lock, face-up, small tilts and repeated turns. Check pan and tilt directions against the visible target.
- [ ] Switch front and rear repeatedly. Try both mirror settings, a single face, people near opposite edges and a group against clutter or backlight. Check headroom, tap metering, focus, supported zoom, flash availability and no inherited boxes or settings. Include a fixed-focus camera and a portrait-mounted front sensor if available.
- [ ] Run all three capture behaviors. Count assets after original, framed, edited and both. Quick Capture with 16:9 must retain the full source. Reopen its thumbnail and export the frame. Save and Review should add one original even with rapid taps, then one copy only on export.
- [ ] Deny Photos on the first automatic save, grant permission and retry. Test low storage, interruption, lock and background during capture and saving. Check that no success or new thumbnail appears on failure. Retry, then open and verify the actual asset. Test a denied camera with the picker still available.
- [ ] Try volume up and down and Camera Control where supported. Check one shot per release, hold and cancel, timer cancellation, rapid input, busy state, zoom slider and lens handoff. Check system volume in Review, Settings and outside Framer. Repeat with haptics off.
- [ ] Import a rotated JPEG, HEIF, Display P3 and HDR originals, a very large image, an unsupported file and an iCloud-only image. Cancel the picker and an active download. Try offline failure followed by retry. Verify style strength, undo, crop, straighten, compare and exported SDR color. Confirm unchanged source and no added asset on Close.
- [ ] Check safe areas, VoiceOver, large text, one-handed reach and shutter access on small and large phones. Stress 20 sequential Quick shots, rapid retakes and repeated full-resolution imports and exports. Record request, shot, review, save, analysis Hz, thermal state, peak and settled memory, dropped frames and return-to-shutter time with Diagnostics and Instruments. Check the signed Release configuration on a phone before drawing performance conclusions.

### Camera and capture

- [ ] Deny camera access, follow the Settings link, grant access and return. Confirm a single upright preview. Repeat after locking the phone, backgrounding, a camera interruption and review.
- [ ] Tap near, distant, bright and dark objects. Check the yellow marker, focus and metering. Drag EV both ways, reset to zero and compare preview and saved brightness.
- [ ] In all three modes, pinch slowly and quickly across the range. Tap every offered preset, reverse a ramp and return to 1×. Compare the hardware factor, displayed value and active camera in Diagnostics. Try a single-wide phone and a multi-camera phone when available.
- [ ] Repeat lens transitions in daylight, low light and close focus. Confirm old boxes and advice clear and do not reappear at stale positions. Check that a new detection follows the same subject location on the preview.
- [ ] Position text or a grid near all four edges. Compare framing, orientation and zoom with the saved original at each preset. Inspect delivered pixel dimensions in Photos. Check a portrait scene for geometric distortion near the edges.
- [ ] Try available flash modes, including Auto in both bright and dark scenes. Verify flash behavior at capture and absence of unsupported choices.
- [ ] Take immediate, 3-second and 10-second shots. Cancel by tapping the shutter again and by backgrounding during countdown. Check rapid taps, review, Retake, Save, denied Photos access and a retry after granting permission.
- [ ] Open the thumbnail after saving. Verify Retake leaves the previous saved thumbnail intact and starting a new session clears it.

### Coaching and stability

- [ ] Compare raw boxes and stabilized corners on a stationary subject. Revisit a scene and record which subject is selected. Move a subject steadily, then pan quickly to a different scene.
- [ ] Frame two similar subjects. Vary their apparent sizes briefly, then persistently. Confirm switches require sustained evidence. Check a face within a larger salient region.
- [ ] Hold and lift on the secondary subject, confirm green corners, tap elsewhere to focus and verify the lock stays. Tap Release. Repeat with brief occlusion, prolonged disappearance and a new scene. A new subject must never inherit the lock after loss.
- [ ] Check centered, thirds and edge placements. Roll both ways near a visible horizon. Confirm a single appropriate tip and silence when evidence disappears.
- [ ] Switch to Photo during inference and back to Coach. Confirm boxes and advice clear immediately, grid and camera controls continue working, and Diagnostics reports Vision off in Photo.
- [ ] Measure Hz and Vision latency during sustained use in all three modes. Compare responsiveness, heat, CPU, memory and dropped frames in Instruments. Record real device results separately from synthetic timings.

### Stage 6.5 creative field check

- [ ] Compare the original and suggested look before reading the explanation. Try portraits across skin tones, mixed indoor light, a car against bright pavement, geometric facades, sunset, an intentional silhouette and a quiet night street. Record when a different style or the original wins.
- [ ] Try 0%, halfway and 100%. Switch styles rapidly, set a manual control to zero, crop, switch styles again, undo, redo and reset. Check that overrides survive until Original or Reset all. Compare the selected version with the saved JPEG at full size.
- [ ] Retake during style generation, then shoot a different subject. Check for stale thumbnails, heat, memory pressure, ruler lag and shutter delay. Repeat at maximum still resolution on an older phone when available.
- [ ] Compare moderate backlight, isolated glare and a broad bright patch. Try a moving subject, manual negative EV, tap focus and a lens handoff. Check that advice stays quiet when unsafe and Guide never loses its intended view because of review.

### Stage 6 review field check

- [ ] In each mode, take a shot and immediately retake while analysis runs. Aim at a different subject. Check that the camera resumes promptly and that no previous idea or edit appears. Repeat with immediate Save Original, backgrounding, a timer and denied add-only access followed by retry.
- [ ] Try a backlit face and varied skin tones, flat indoor light, a bright street, strong shadows, a sunset, a night scene, a silhouette and an already strong minimalist view. Look for preserved color, highlight detail, skin texture and shadow noise. Record missed suggestions and unnecessary ones.
- [ ] Capture a guided facade, a portrait in its setting and a shadow study. Check that the reference, exposure decision and context survive. Try Preview, the alternate when present, hold to compare, Cancel, Apply, dismiss, manual controls, undo, redo and reset. Try VoiceOver and larger text.
- [ ] Try a tilted horizon and trim different edges. Save each of the three ways on separate shots. Check the asset count, thumbnail, dimensions, orientation and available EXIF in Photos. Compare the full export against the preview at the edges and on fine detail. Confirm that Save Both retains the HDR original alongside the SDR copy on a capable device.
- [ ] Repeat at maximum resolution. Measure shutter-to-review time, ruler response, peak memory, export time, heat and the next shutter response. Compare the original and edit before reading the explanation. Record which one you would keep and why.

### Stage 5 capture field check

- [ ] Start at zero EV with flash off. Take an automatic shot first. Without moving, take a second after accepting a suggestion and waiting for the camera to settle. Keep the same zoom, subject and lighting. Save both, and record any missed suggestion or case where automatic was preferable.
- [ ] Try sky over a street, sunset, a backlit portrait, a deliberate silhouette and an already well-exposed view. Check bright detail, face visibility, shadow noise and warmth. Try mixed indoor light, a night street and handheld low light. Watch for unhelpful corrections.
- [ ] Try a moving person, passing vehicle and static architecture. Compare sharpness and motion blur at full size. Tap to focus before a suggestion, then test the separate Coach subject lock. Try a repeated pattern and cross a lens handoff while guided.
- [ ] Check **Apply**, **Focus**, **×**, **Undo**, the EV slider and zero reset. Confirm the reference survives. Try firing immediately, switching modes, enabling flash, setting a timer, backgrounding and returning. Check for stale prompts, oscillation, heat and shutter delay.
- [ ] Compare **Review → … → Photo details** with the saved file metadata. Check dimensions, ISO, duration, exposure bias, flash and focal length when present. Compare the two photos before looking at the numbers. Record the device and OS.

### Stage 4 photographic field check

- [ ] Take a quick unguided photo first. Switch to Guide from the same place. Record the idea, then try to take that picture using only the directions. Compare the two full files before opening Diagnostics. Which one would you keep? Did you notice something new? Record skipped or missed shots too.
- [ ] Try an ordinary room, a sunlit wall with a shadow, objects of contrasting colors, a facade, an open landscape and a person in their surroundings. Look for cut hands, lost context, false patterns and unnecessary movement. Check a blank wall and a deliberately sparse view.
- [ ] Follow a diagonal reframe. Overshoot, cover part of the scene, change zoom manually, cross a lens switch, leave the scene and come back. The old target must persist until skip, capture or mode change. Look for false readiness, reversed arrows or a reference that cannot be recovered.
- [ ] Tap the suggested zoom. Verify the displayed factor, actual framing and fresh confirmation. Take a shot before readiness, a ready shot and a timed shot. Check the saved dimensions, edges and lens quality. A reference never changes the saved file.
- [ ] In Coach, check a strong portrait, backlighting, low light, clutter and intentional negative space. Verify one justified action at most and an optional explanation. Compare heat, frame rate and shutter response across all modes after several minutes.
