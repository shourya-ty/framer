# How Framer works

Follow one tap through the capture path, then follow one frame through the coaching path. They share a camera but have different latency, quality and ownership requirements. The [README](../README.md) covers setup, commands and the device checklist.

## Stage 1 — Capture

### A session is a graph

[CameraService](../Framer/Camera/CameraService.swift) owns the input and outputs. An `AVCaptureDevice` represents a rear virtual multi-camera device or the standalone wide camera. An `AVCaptureDeviceInput` connects it to an `AVCaptureSession`. The session negotiates a format and moves media through connections to the preview and outputs.

`configure()` discovers compatible rear cameras. For each candidate, `install(_:on:)` selects the photo preset, checks that each component can be added, and installs it between `beginConfiguration()` and `commitConfiguration()`. The deferred cleanup removes partial inputs and outputs on failure. The service configures once and reuses the session across stops.

Each consumer has a separate job.

| Consumer | What it receives | Reason |
| --- | --- | --- |
| `AVCaptureVideoPreviewLayer` | Live feed, sized to fill the viewfinder | AVFoundation handles display without converting frames into SwiftUI images. |
| `AVCapturePhotoOutput` | One still per explicit shutter request | Allows the camera’s processed still pipeline and full-size capture. |
| `AVCaptureVideoDataOutput` | Sample buffers with timestamps and pixel storage | Vision can read selected frames directly. Preview-sized buffers are sufficient for coaching. |

The photo output and each shot request use the largest pixel area in `activeFormat.supportedMaxPhotoDimensions` when available. For example, between 4032 × 3024 and 8064 × 6048 the latter wins. This is an upper bound for the current format. The system can return a smaller image depending on hardware and processing mode. Framer does not use deferred delivery. The review thumbnail has no bearing on saved resolution.

### Who owns what

- The SwiftUI [view model](../Framer/ViewModels/CameraViewModel.swift) is main-actor isolated. It owns UI state and the preview layer. [CameraPreviewView](../Framer/Camera/CameraPreviewView.swift) installs that layer in a UIKit host and updates its bounds without implicit animations.
- The service actor uses a dedicated serial Dispatch executor. All graph edits, device locks, starts, stops and capture submissions occur there. Starting a session can block. Keeping it off the main actor lets the interface continue responding.
- A preview layer must be bound to the exact session used by the actor. The service privately stores this non-Sendable Objective-C object in an `OSAllocatedUnfairLock`. The main actor binds the layer once during initialization, before activation. The service then accesses the session in synchronous lock scopes on its executor. The lock’s `uncheckedState` and `withLockUnchecked` APIs support the non-Sendable state and isolated closures. Their safety depends on that ownership rule. Never return the session from a lock scope, access it through the preview, suspend inside a lock, or rebind during capture. No conformance has been added to Apple types.
- AVFoundation invokes the video delegate on a second serial queue. Only that delegate changes the sampler and frequency history. A small locked settings value carries the enabled flag, viewport and generation. No video buffer is sent into a task or to the main actor.

### From opening the app to returning from Settings

`CameraViewModel.update(active:)` computes whether live capture is wanted. It increments a revision before requesting the change. For example, revision 7 can be waiting for camera authorization when revision 8 stops the app. The service checks the revision again after awaiting permission, so revision 7 cannot restart an inactive camera.

`setActive` checks hardware availability, requests access only when undetermined and starts only with authorization. Session notifications are scoped to this session. Interruption shows a waiting state, interruption end retries while active, and a media-services reset triggers a restart attempt. Other runtime failures expose a retry. Deactivation stops the session and removes observers. Review and Debug still mode also stop it. The camera is rechecked on return to the foreground.

Portrait is deliberate. The preview and still connections use 90° rotation on the supported rear configuration. The video output uses 0° to keep the sensor buffer unrotated. Vision receives the corresponding orientation separately. Supporting landscape would require updating all three together and resetting stale measurements after a rotation.

### Focus, exposure and saving

A tap arrives in viewfinder points. `captureDevicePointConverted(fromLayerPoint:)` asks the live layer to account for crop and orientation. For example, a centered tap maps near the device center. `focus(at:)` locks the device, checks point and mode support, selects autofocus and continuous autoexposure where available, and unlocks even if the operation exits early.

`capture()` rejects overlapping shots. It retains a [PhotoCapture](../Framer/Camera/PhotoCapture.swift) delegate while awaiting AVFoundation. The processing callback obtains the file bytes. The terminal callback resumes the continuation exactly once, including a failure before processing. ImageIO creates an upright review image capped at 2048 pixels on its long edge, off the main thread.

`ReviewPhoto.save()` asks Photos for add-only access, then hands the original encoded bytes to a creation request. A successful save retains just the preview for the recent-photo button. Retake releases the current in-memory review. A failed save keeps it available. The coaching pipeline never analyzes that capture.

### Sampling and backpressure

[FrameSampler](../Framer/Camera/FrameSampler.swift) accepts the first finite presentation timestamp, then requires a gap of at least `1 / framesPerSecond` seconds. A backward timestamp starts a new sequence. At the default 4 Hz, the timestamps `[0, 0.10, 0.25, 0.26, 0.50]` produce `[accept, skip, accept, skip, accept]`. Adjust the rate in the processor initializer for experiments.

The sampler limits *starts*. The serial delegate and synchronous Vision calls limit *concurrency*. If a request takes longer than the interval, `alwaysDiscardsLateVideoFrames` lets old frames fall away. A slow pass can reduce throughput. No task is queued per frame. The viewfinder keeps its independent preview path. A newest-only `AsyncStream` also bounds completed results waiting for SwiftUI.

A generation number changes with viewport, camera status, coaching, lens or zoom changes. An old result cannot overwrite the new view. Results more than a second old on delivery are ignored. A subject expires after 0.75 seconds without a match. Without a subject, 1.25 seconds of silence clears other readings.

### Verification boundary

Stage 1 built and passed two sampler tests before Vision was added. Later tests exercised ImageIO orientation and original-byte preservation. The session graph, permissions, device focus and exposure, delivered still resolution, Photos changes and interruption recovery need a physical iPhone.

## Stage 2 — Measurements and coaching

### From pixels to observations

[VisionAnalyzer](../Framer/Vision/VisionAnalyzer.swift) uses one `VNImageRequestHandler` per sample. For example, a 1920 × 1440 rear buffer becomes a 1440 × 1920 upright coordinate space through `.right`. This is orientation metadata for Vision. The tracking requests read the original buffer. Stage 3 separately renders a small upright copy when assessment is due. Static input is already upright after ImageIO applies EXIF, so it uses `.up`.

The analyzer performs three independent requests on the handler. Separate calls allow a partial result if a request is unsupported. All three failing clears guidance. The handler and request objects stay on the frame queue.

1. `VNGenerateObjectnessBasedSaliencyImageRequest` estimates a heat map of object-like content. Its salient rectangles can suggest multiple foreground candidates. A rectangle carries no category, depth, identity or guarantee that the photographer intended it as the subject.
2. `VNDetectFaceRectanglesRequest` supplies face boxes without recognizing identities. Faces and salient regions retain their source and confidence.
3. `VNDetectHorizonRequest` receives the visible image rectangle as its region of interest. It can return an angle or no estimate. A horizon may be absent even in a level image.

[SceneObservation](../Framer/Models/SceneObservation.swift) contains upright dimensions, value-type subject records, an optional horizon, elapsed request time, and failed request names. The observation carries no heat map or image. The optional Stage 3 snapshot travels alongside it.

The simulator explicitly chooses CPU devices where supported because its default inference path failed in testing. Physical devices use Vision defaults. The Debug test picker reads a scoped file and uses a thumbnail capped at 1600 pixels to limit memory. It shares the serial frame queue, so a test image cannot run alongside a live inference. The [Mac command](../Tools/Analyze.swift) compiles the same Vision and composition files for an independent local comparison.

### Coordinates and visible composition

Vision uses normalized lower-left coordinates. The SwiftUI overlay uses upper-left coordinates. Simply flipping y would still be wrong whenever the image extends behind an aspect-fill viewport.

[CoordinateConverter](../Framer/Composition/CoordinateConverter.swift) works with the upright image size `W × H` and viewfinder size `w × h`. All lengths on a given side of the transform use the same units.

```text
scale = max(w/W, h/H)
visibleWidth  = w / (scale × W)
visibleHeight = h / (scale × H)
left   = (1 − visibleWidth) / 2
bottom = (1 − visibleHeight) / 2
top    = bottom + visibleHeight

B = intersection(Vision box, visible rectangle)
x = (B.minX − left) / visibleWidth
y = (top − B.maxY) / visibleHeight
width  = B.width / visibleWidth
height = B.height / visibleHeight
```

For a 600 × 300 image filling a 300 × 300 square, the visible x range is 0.25 through 0.75. The Vision box `(0.125, 0.25, 0.25, 0.25)` clips to the left edge and maps to `(0, 0.50, 0.25, 0.25)`. Its visible center is `(0.125, 0.625)`. A wholly hidden box disappears. For a mirrored preview the formula uses `visible.maxX − B.maxX` in the x numerator. The rear feed is unmirrored.

[CompositionOverlay](../Framer/Views/CompositionOverlay.swift) multiplies those normalized coordinates by the same view’s width and height. The still-image overlay is attached directly to the fitted image so letterboxing stays outside the measurement area. The live preview is constrained to 3:4 to reduce the difference from a portrait still. Aspect-fill can still crop video buffers of a different shape. Review shows the full photo.

### Selecting a subject and scoring thirds

[CompositionAnalyzer](../Framer/Composition/CompositionAnalyzer.swift) filters out weak faces below 0.55 confidence and salient regions below 0.35. Visible area must cover 0.2% through 85% of the preview. At least 35% of the original box must remain visible. These are initial heuristics. The remaining candidates are sorted with faces first, then by visible area times confidence within a kind. A deterministic position tie-breaker favors the leftmost then uppermost box. This ranking seeds the tracker and supplies challengers. The tracker decides which region reaches the overlay and guidance.

`CompositionScorer.measure` chooses the nearest of ⅓ and ⅔ independently on each axis. Ties go toward the top or left. It measures normalized Euclidean distance from the visible box center to that intersection. Each axis represents a fraction of the corresponding frame dimension.

```text
distance = hypot(center.x − target.x, center.y − target.y)
alignment = clamp((0.24 − distance) / (0.24 − 0.04), 0, 1)
margin = min(left gap, top gap, right gap, bottom gap)
```

An exact intersection scores 1. A distance of 0.14 scores 0.5. Distances of 0.24 and above score 0. Only thirds alignment is measured. A center within 0.065 of `(0.5, 0.5)` is evaluated as an intentional alternative. A minimum edge gap below 0.035 takes precedence. Adjust these values in the scorer. The engine has separate display thresholds so every change in distance need not trigger advice.

### Horizon and rotation direction

Apple describes the [horizon angle](https://developer.apple.com/documentation/vision/vnhorizonobservation/angle) as the correction used to level the image. `Horizon.init` converts radians to degrees and rejects nonfinite angles, confidence below 0.65 and magnitudes above 30°. Positive correction in the upright image is counterclockwise. Rolling the phone clockwise produces that image correction. A synthetic macOS check using opposite scene rotations of 0.12 radians returned opposite-signed corrections. Validate this convention again with the physical rear camera.

Three consecutive accepted angles must span at most 1.5°. The filter averages them. For instance, 3.1°, 3.4° and 3.1° give a 3.2° clockwise correction. A missing or unstable angle hides the indicator. Confidence is a heuristic and may be uninformative for some requests. The toolbar reports direction and magnitude, or level within 1°. There is no assumed horizon position, accelerometer reading or Core Motion fallback.

### One suggestion at a time

[RecommendationEngine](../Framer/Composition/RecommendationEngine.swift) returns a type, priority, sentence and measured reason. It selects the highest applicable priority.

| Priority | Condition | Action |
| --- | --- | --- |
| 100 | Primary subject close to a boundary | Leave more room |
| 90 | Absolute horizon correction at least 2.5° | Roll the phone in the indicated direction |
| 60 | Off-center subject at least 0.10 from the nearest third | Move the subject in the frame along the larger offset |
| 30 | Centered or within 0.04 of a third | Acknowledge the composition |
| 10 | Absolute correction at most 1° | Acknowledge level |

Between thresholds the relevant rule stays quiet. A subject centered at `(0.20, 0.33)` with ample margins produces a rightward suggestion. With a reliable +5° correction, rotation wins. If both signals disappear, no suggestion remains.

`GuidanceFilter.update` requires three matching candidate types before switching. One contrary observation keeps the previous tip. Three disagreements clear stale advice even if the alternatives keep changing. Losing the required evidence clears that tip immediately. A change in subject kind or a center jump over 0.18 resets advice. This checks continuity without claiming to track identities. Horizon stability is checked before recommendation agreement, so the first live rotation message can require five accepted frames. A static image has no history and is evaluated once.

### Verification, performance and limits

The original 18 Stage 1 and 2 tests passed on the simulator. Tests include a flat pixel buffer, a real Vision pass on the generated sailboat, EXIF orientation, crop geometry, threshold boundaries, priorities and temporal behavior. During development an attention-based fallback returned the same region for blank and unrelated inputs on this simulator. It was removed. The retained objectness request found the boat on macOS and returned no region on this simulator. Empty observations are valid and produce no invented overlay.

Diagnostics use monotonic uptime around the synchronous Vision requests and elapsed time across up to nine successful completion timestamps. For example, five completions spanning one second imply four intervals per second. Static input shows a single latency. These measurements exclude display latency and are not a camera frame-rate benchmark.

The unsigned Release build checks device compilation only. Validate real detections, overlay registration, rotation direction, throughput, battery and thermal costs using the README checklist. The coordinate model assumes matching optics and a centered aspect-fill crop. Hardware-specific stabilization or field-of-view differences deserve calibration. Future refinements within these stages include tuning evidence thresholds on diverse local images, improving primary-subject continuity in groups and measuring how sampling cadence affects heat on older phones.

## Stage 2.5 — Camera experience and subject stability

### Why the box moved

Tracing a frame through the previous code exposed two independent effects. Vision redetects regions in each sample, so the coordinates can vary even with a still camera. Sorting by source, area and confidence then choosing index zero every time also lets two similar candidates exchange places. The overlay displayed every raw location. The scorer is deterministic and the existing temporal filter stabilizes only the recommendation. A stable sentence could therefore accompany a moving rectangle.

The new path adds [SubjectTracker](../Framer/Composition/SubjectTracker.swift) between the existing analyzer and the view model. It uses value-type geometry from the current and previous observations. Matching adds no Vision requests and stores no camera frames. The [overlay](../Framer/Views/CompositionOverlay.swift) and advice both use the resulting placement. The optional dashed orange diagnostics show mapped detections before filtering, including low-confidence regions. Switch and miss counters describe the current tracking run.

### From candidates to a stable primary

1. **Remove duplicates.** Prefer the face when a salient box covers at least 70% of that face or their intersection over union reaches 0.45. Keep the other faces and distinct regions. A foreground body containing several faces can therefore yield multiple selectable faces.
2. **Find a match.** Compare each eligible candidate with the last raw primary. Intersection over union is the area shared by the two boxes divided by the area of their union. Reject very different sizes, large jumps, and candidates with both poor overlap and excessive center distance. Changing detection source requires strong overlap and similar size.
3. **Choose deliberately.** Rank possible matches by 45% overlap, 30% center proximity, 15% area similarity and a 10% same-source bonus. For automatic selection a challenger needs three consecutive observations and either a face advantage over saliency or over 1.4 times the incumbent’s area-weighted confidence. Changing challengers resets the streak. These defaults live in `SubjectTracker.Tuning`.
4. **Smooth and remeasure.** Blend each coordinate and extent using `old + weight × (new − old)`. The new sample contributes 26% for motion up to 0.009 normalized units, rising to 88% by 0.064. A center moving from 0.300 to 0.306 displays near 0.302. A jump from 0.300 to 0.380 displays near 0.370. Matching uses the last raw box so a moving subject can keep up. The scorer remeasures the blended box. A short 90 ms presentation transition softens the gaps between sampled frames.
5. **Bound missing evidence.** During at most two missed samples, retain a dimmed box and suspend subject-based tips. Expire the lock and geometry after 0.75 seconds without a match, even if frames stop completely. Reset advice on switches. A reacquired region after expiry starts a fresh automatic selection.

A manual lock prevents stronger challengers from displacing a matched region. [ViewfinderGestures](../Framer/Views/ViewfinderGestures.swift) separates single tap, hold and pinch. During a hold, green dashed regions show the eligible targets. The smallest candidate containing the lift point wins. The release button restores normal competition. No focus mode or exposure mode changes as a result of selecting a coaching subject.

Nearby similar objects can cross, a subject can move beyond the association gates, and a face can cease to be detectable. A lock is a geometric hypothesis with bounded memory. Reopening a scene starts a new selection. Compare results with diagnostics before tuning for specific scenes.

### Scene and geometry changes

The sampled frame delegate reads an 8 × 8 pattern of luminance values from supported bi-planar YUV buffers. The scene check compares the mean absolute difference after subtracting a global brightness shift. A structural change above 46 luma units or a brightness shift above 85 clears history. This coarse heuristic can miss similar-looking cuts or reset during rapid pans. Matching and expiry still work on other pixel formats. The cut detector retains only these small numeric summaries.

The frame settings lock holds a generation number, viewport and enabled flag. A zoom gesture closes the gate and clears association. Presets wait for the device ramp. A 140 ms settling delay avoids using frames from the transition. Observing `activePrimaryConstituent` also catches automatic lens changes during focus or low light. Its callback immediately invalidates the generation, then the main actor resets state and refreshes controls. An old Vision result fails the generation check even if it finishes after the new view appears. Photo mode leaves the preview and shutter live but skips the sampled analysis work.

### Real zoom and still quality

[CameraService](../Framer/Camera/CameraService.swift) tries triple, dual-wide and dual virtual cameras with a wide constituent and reported transition factors, then the rear wide camera. Each candidate must accept the input, photo output, frame output and portrait configuration. A failed setup rolls back before another attempt. The photo preset, highest advertised dimensions for the selected format and quality priority remain in effect. Actual still resolution and lens choice are system decisions.

[ZoomScale](../Framer/Camera/CameraControls.swift) keeps all requests in hardware units. The displayed value equals hardware zoom times the [system display multiplier](https://developer.apple.com/documentation/avfoundation/avcapturedevice/displayvideozoomfactormultiplier) on iOS 18 and later. On iOS 17 the wide camera’s position in the constituent array identifies its reference factor using [virtual-device switch factors](https://developer.apple.com/documentation/avfoundation/avcapturedevice/virtualdeviceswitchovervideozoomfactors). For a virtual camera with factors 1, 2 and 6 and wide index 1, hardware 2 defaults to displayed 1×. The presets display 0.5×, 1× and 3×. A device reporting an additional native sensor crop at hardware 4 can also expose 2×. A single wide camera with no extra factors offers just its 1× reset plus pinch within bounds.

Pinches set `videoZoomFactor` from the gesture’s starting zoom. Presets use the hardware ramp. Both are serialized on the camera actor with a device configuration lock. A newer gesture can supersede a pending ramp. The zoom applies upstream of preview, still capture and video analysis, so applying any extra scale to the overlay would double-count the crop. Presets describe fields of view. They do not guarantee optical magnification or force the phone to use a specific lens in poor light.

### Shutter and exposure

Exposure compensation changes the autoexposure target within the active device’s bias range. The EV slider sends ordered requests to the camera actor and tapping the EV value resets it. Flash choices come from `AVCapturePhotoOutput.supportedFlashModes` and are rechecked per shot. The timer counts down asynchronously and can be cancelled by the shutter, an interruption or leaving the app. At zero the usual single-shot capture path runs. Saving keeps the latest review image in memory for quick inspection without reading the photo library.

### What was measured

The 18 original tests and 15 new tests passed on the iPhone 18 Pro simulator. Deterministic sequences exercise rank churn, switching, jitter, motion, lock and release, occlusion, scene differences and stale results. Zoom tests use synthetic hardware descriptions. Both the Debug simulator and unsigned iPhone Release builds succeeded. Layout checks included the sample image and a temporary synthetic viewfinder fixture.

In one Debug simulator run, the median of ten samples was about 2.0 ms for **1,000** association updates with four candidates per update. This isolates tracking and excludes Vision, rendering and camera I/O. One separate run of `Tools/analyze` measured 201.8 ms for Vision on the synthetic sailboat on the host Mac. Neither measurement predicts live iPhone performance. Use the [physical-device checklist](../README.md#manual-iphone-checklist) to evaluate lens handoffs, stabilization, tap and hold behavior, capture quality and sustained performance.

## Stage 3 — Aesthetic assessment and discovery

### What Vision can tell us

[AestheticModel](../Framer/Vision/AestheticModel.swift) uses [VNCalculateImageAestheticsScoresRequest](https://developer.apple.com/documentation/vision/vncalculateimageaestheticsscoresrequest), the counterpart of [CalculateImageAestheticsScoresRequest](https://developer.apple.com/documentation/vision/calculateimageaestheticsscoresrequest) for the existing Vision handler. The Apple documentation and the installed SDK's `VNCalculateImageAestheticsScoresRequest.h` and `VNObservation.h` place the request and observation on iOS 18 and macOS 15 or later. The app still deploys to iOS 17.

The request documentation gives no per-iPhone support list. The app checks [supportedComputeStageDevices](https://developer.apple.com/documentation/vision/vnrequest/supportedcomputestagedevices) for usable devices at each stage. It lets Vision choose on a phone and prefers an available CPU in the simulator. Earlier systems, missing devices, errors and absent or nonfinite results yield a missing signal. No crop receives a substitute full-frame score. A missing full-frame score skips further model calls on that pass.

Apple's [Vision presentation](https://developer.apple.com/videos/play/wwdc2024/10163/?time=834) describes how the model considers aesthetics, utility and technical issues. The signed overall result ranges from −1 to 1. Its components cannot be disentangled from that value. Framer retains the utility flag separately and never uses it to reject or downgrade an image. A positive result can support visual evidence. A negative one alone cannot reject a photograph. The normal interface shows words, with numbers reserved for diagnostics and local evaluation.

[Image classification](https://developer.apple.com/documentation/vision/vnclassifyimagerequest) can suggest categories, but a category cannot establish whether a particular crop improves a photograph. Framer skips this additional request. It makes no claims about leading lines, reflections, natural frames, named scenes or depth.

### Reading a frame

[SceneMetrics](../Framer/Composition/SceneMetrics.swift) downsamples the visible image to 64 × 64 grayscale samples. Bilinear sampling around pixel centers creates a 32 × 32 patch for each tested frame. All patch, subject and overlay coordinates use the top-left of the upright visible image.

| Evidence | Calculation and interpretation |
| --- | --- |
| Technical observations | Mean brightness, fractions below 0.025 and above 0.975, standard deviation, mean neighboring differences and mean absolute Laplacian. Low fine detail can come from blur, smooth surfaces or intentional defocus. These values cannot diagnose missed focus or recover clipped sensor data. |
| Balance and space | The gradient-weighted centroid measures where the detail sits. Distance from center estimates balance. The fraction of low-gradient samples estimates quiet space. Neither requires a face. |
| Symmetry and rhythm | Compare opposed pixels across both axes, normalize by contrast and require edges in the relevant direction. Compare row and column gradient profiles at lags 3–8, requiring several peaks before calling a pattern. Repeated textures and aliases can fool both tests. |
| Subject and distractions | Keep visible placements, their weighted center, independent rivals, outer-band edge energy and average edges outside the primary box. A box is an approximate region. Background estimates can include parts of the subject. |

[PhotoAssessment](../Framer/Composition/PhotoAssessment.swift) keeps technical measurements, appeal support and framing risk separately accessible. Strong evidence can come from balanced symmetry, repeated structure, quiet space or a combination of placement and a positive learned signal. A near-edge face carries more weight than a salient patch on a close-up. Crowding requires at least two separated competing regions plus busy borders and background, without strong symmetry or repetition. A single risk can leave the image promising. Both risks together trigger **Needs improvement**. A flat view with no subject stays unrated.

Live verdicts need two consecutive observations, or three to move away from **Strong shot**. A changed explanation for an unchanged verdict needs repetition. Uncertainty clears the verdict. Lost or switched subjects invalidate dependent guidance. [CoachVerdict](../Framer/Views/DiscoveryView.swift) gives strong compositions priority over the older placement rules, then favors a measured risk or one actionable tip. A still bypasses time-based confirmation.

### Finding alternatives

[CandidateSearch](../Framer/Composition/Discovery.swift) measures the full view first. Explore then performs two passes.

1. **Geometry and image evidence.** Generate at most 36 windows around the center, edge centroid, up to three subject centers and thirds placements, high-contrast tiles and displaced symmetry axes. Try native, square, 4:3 and 3:2 proportions. Require in-bounds geometry, 24% of visible area and 220 observed pixels on the shorter side before live downsampling. Excluding a region entirely is allowed. If more than 1.5% of a region remains, require at least 99.5% of a face or 96% of a salient box. These checks estimate available detail from video or the decoded test file. They cannot predict saved still resolution.
2. **Compare the actual content.** Re-express retained subjects in each window and score its strongest supported technique. Center and thirds use placement, Space uses quiet surroundings, Wide needs horizontal structure, and Detail needs local contrast. Symmetry and Rhythm can succeed without any detected object. Balance, contrast and detail contribute to merit. Busy borders, framing risk and discarded area cost merit. Reject weak fits and overlaps above 0.58 intersection over union, or 0.36 for the same technique. Score up to four surviving `CGImage` crops independently when Vision works. Add 0.36 times the difference from the original, capped at ±0.18. A normal change needs a gain of 0.065. A substantially different interpretation can qualify near parity. Detail needs richer content or strong model support. Centering or thirds alone must clear stricter checks when the original is strong.

A strong original competes as **As framed** with a retention preference of 0.10. This ranking constant gives the original a preference in close decisions. The final overlap check includes the original. Zero to three cards survive. [OpportunityFilter](../Framer/Composition/DiscoveryState.swift) associates by technique and overlap, requires two appearances and keeps each thumbnail paired with its geometry during small fluctuations. It refreshes that pair at least every third matching pass. A challenger must lead by over 0.06 twice to take first place. Missing choices drop out.

### Guiding the camera

Selection pins the actual thumbnail, starting hardware zoom and a 12 × 12 luminance reference. Discovery pauses. The guide searches for the same patch under translation and the approximate scale implied by current zoom. It requires texture, similar brightness and normalized correlation above 0.80. A similarly convincing match elsewhere, an excessive zoom or a missing match yields **Find the selected view again**. Two matching aligned observations are required to show readiness.

An offset over 5% prompts a pan or tilt along the larger error first. A centered target can offer a zoom button within the device's bounds. Its factor is starting hardware zoom divided by the larger normalized target dimension, so the entire guide fits. Only tapping the button or using normal zoom controls changes the camera. Changes clear the old match and preserve the pinned reference for verification. A different aspect ratio can leave extra space in the full saved photo. Rolling, parallax, moving subjects, lens changes and repeated patterns can break or confuse this approximate check. The guide makes no distance estimate and has no access to the saved file.

### Scheduling, ownership and cost

- Photo skips live analysis. Coach and Explore retain the existing serial tracking requests at up to 4 Hz. When due, [FrameProcessor](../Framer/Camera/FrameSampler.swift) orients the buffer, uses the converter's lower-left visible rectangle in Core Image and eagerly renders an owned RGBA image up to 640 pixels on its long edge before returning the buffer. A 480 × 640 raster needs about 1.2 MB before overhead. Previews can share their parent's storage. The newest-only stream, one active evaluation, short card history and single pinned target bound retained images. No live images are written or uploaded.
- [PhotoEvaluator](../Framer/Vision/PhotoEvaluator.swift) serializes the slower work off the main actor and reuses subject observations. [CameraViewModel](../Framer/ViewModels/CameraViewModel.swift) closes the snapshot gate during evaluation. Cancellation and generation checks discard obsolete work across mode, viewport, lens, zoom and session changes. Scene cuts clear ranking and advice. Live results taking 2.5 seconds or more are discarded. A pinned guide checks content approximately every 0.45 seconds without running the aesthetic model.
- `AssessmentBudget.baseInterval` starts at one second. Smooth elapsed cost using 35% of the latest sample. The next interval is at least the base and increases to 2.5 times cost, capped at four seconds. Reduce the crop budget from four to two above 280 ms, then to one above 550 ms. Diagnostics report tracking frequency, request latency, assessment time, successfully returned scores, crops and interval. Display latency, rendering and session costs need separate profiling.

### Local comparisons

Use **Open test image…** in Debug to review the full image in Coach and compare cards in Explore. The simulator also accepts `-FramerExplore` and `-FramerFixture` with a JPEG named `FramerTest.jpg` in its app Documents directory. The [Mac command](../Tools/Analyze.swift) accepts multiple files through the same EXIF-aware test loader. Its optional `--pairs` writes local sheets only for offline evaluation, with the full image first, choices in rank order, then the center 34% of each dimension as an intentionally tight control. It reruns Vision on the control. Candidate crops use the original subject observations mapped into crop coordinates.

Review each row before reading model results. Record the strongest picture, which details were lost, whether the explanation fits, and whether you would actually reframe. Include related files with and without a distraction. Keep separate examples for later checks when changing thresholds. A favorable model delta alone cannot establish a better picture.

One development pass used 15 local examples from system wallpapers, user pictures, album art and two MATLAB demo street photos. No source images ship with the app. The 15 individual Mac timings had a **20.5 ms median** for assessment and discovery (0.9–40.4 ms) and **11.1 ms median** for the separate initial Vision requests (9.5–89.1 ms). Assessment excludes decoding, initial observations, control evaluation and JPEG writing. Each file ran once, with variable sizes up to 1600 pixels. These are host measurements on a tuning set.

| Examples | Assessment and visual review |
| --- | --- |
| Sonoma Horizon, street 1 | Kept the strong landscape with its layers of mist. The promising architecture scene had no suggested alternative. The tight controls lost the hillside or skyline. |
| Street 2 | Promising original. The first thirds option reduced empty asphalt while keeping street context. The centered option cut into the buildings and was less helpful. The tight control lost the setting. |
| Owl, Nest, two-face album art | Kept the centered owl, eggs and portrait. Tight controls cut key features or removed context. Album art gives limited evidence for candid portrait performance. |
| Lightning, Zen, Earth | No forced crop for the dark lightning or rippled sand. Tight controls lost branching or spiral structure. The Earth image retained dark surrounding space despite a utility flag. |
| Piano, Mac Blue | Piano offered a tighter mirrored detail alongside the original. Mac Blue found repeated edges without a subject. The tighter pattern is a different interpretation with less surrounding context. |
| Dahlia, Violin | Early results corrected a peripheral petal and cut instrument detail to satisfy thirds. After tuning both strong originals survived without those suggestions. |
| Black, Yin-Yang | Blank black produced no verdict or crop. Both the full symbol and a severely cropped fragment rated strong, even though the fragment lost the recognizable whole. This is a concrete failure of symmetry as a proxy for interest. |

All 51 simulator tests passed, including 18 Stage 3 tests. Debug simulator and unsigned device Release builds succeeded. The simulator displayed real pattern previews and a corresponding guide on a local test image. Live optics, thermal cost, camera responsiveness and the usefulness of suggestions still require the [field check](../README.md#stage-3-field-check). Compare real original and guided captures before tuning further.
