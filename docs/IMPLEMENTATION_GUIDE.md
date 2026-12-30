# How Framer works

Follow one tap through the capture path, then follow one frame through the coaching path. They share a camera but have different latency, quality and ownership requirements. The [README](../README.md) covers setup, commands and the device checklist.

The sections below follow the development history. Start with [Stage 9](#stage-9--personalized-photography-intelligence) for optional personalization, [Stage 8.5](#stage-85--precision-zoom-and-product-identity) for continuous zoom and identity, [Stage 8.1](#stage-81--interface-simplification) for camera and editing controls, [Stage 8](#stage-8--camera-and-editing-interface) for the visual design, [Stage 7.5](#stage-75--camera-performance-and-responsiveness) for the current camera lifecycle and timings, [Stage 7](#stage-7--everyday-camera) for orientation and workflows, [Stage 6.5](#stage-65--creative-intelligence-and-editing-refinement) for creative review and the matched evaluation, [Stage 6](#stage-6--intelligent-photo-review-and-editing) for review and export, [Stage 5](#stage-5--intelligent-capture) for camera settings or [Stage 4](#stage-4--guided-photography) for framing and the model experiment. Earlier sections describe the behavior of each historical build.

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

Stage 3 compared cards in Explore. Current Debug builds use **Open test image…** and **Guide → Compare frames…**. The simulator accepts `-FramerGuide` and `-FramerFixture` with a JPEG named `FramerTest.jpg` in its app Documents directory. The [Mac command](../Tools/Analyze.swift) accepts multiple files through the same EXIF-aware test loader. Its optional `--pairs` writes local sheets only for offline evaluation, with the full image first, choices in rank order, then the center 34% of each dimension as an intentionally tight control. It reruns Vision on the control. Candidate crops use the original subject observations mapped into crop coordinates.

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

All 51 simulator tests passed, including 18 Stage 3 tests. Debug simulator and unsigned device Release builds succeeded. The simulator displayed real pattern previews and a corresponding guide on a local test image. Live optics, thermal cost, camera responsiveness and the usefulness of suggestions still require the [field check](../README.md#stage-4-photographic-field-check). Compare real original and guided captures before tuning further.

## Stage 3.5 — Composition and discovery

### Audit and baseline

Before changing the algorithms, I ran `Tools/analyze --pairs` at `c5f7383` on 18 system and MATLAB examples, then expanded to 31 with public stills. The original executable also ran on the expanded 38-image tuning set. The final comparison compiled that same Git revision in an ignored directory. It included six additional views held aside from detector tuning.

- **Coach.** CompositionAnalyzer mapped subjects correctly, but CompositionScorer measured placement mainly by distance to a thirds crossing. RecommendationEngine gave a directional adjustment priority 60 and a roll of 2.5° priority 90. GuidanceFilter required agreement, which stabilized an instruction even when its photographic benefit was unknown. The view could show it before assessment or replace the explanation of a promising verdict. A well-centered subject was a special case. Off-center intent had little protection.
- **Scene evidence.** SceneMetrics used grayscale, opposed pixel differences, two periodicity profiles and a global quiet fraction. These missed color, local relationships and repetitions with changing spacing. PhotoAssessment could credit a single box anywhere in quiet surroundings. An Apple aesthetics score supplied useful context but gave no explanation for a preferred crop. A severely clipped symbol could still rate strong.
- **Explore.** Up to eight general windows and eighteen subject windows came before the tile centers and four fixed axis guesses. Area and box thresholds could leave no viable windows. A large saliency rectangle covering almost a whole facade could block a study of the facade itself. Center and thirds fits could approach one regardless of the background. Overlap thresholds allowed different labels around the same object. The shortlist could spend several of four model calls on one idea. OpportunityFilter stabilized that order but could not repair an uninteresting shortlist.
- **Constraints retained.** PhotoEvaluator still owns the slow pass. AestheticModel still runs Vision only where available. The 4 Hz tracking path, owned 640-pixel live snapshot, session and scene invalidation, adaptive scheduling, pinned reference, focus and full-resolution capture are unchanged. The static loader still permits 1600 pixels. No images are written by the camera analysis path.

### Evidence and interpretation

[TechniqueEvidence](../Framer/Composition/Techniques.swift) carries a technique, detection evidence, fit for the assessed view and normalized regions. A missing observation means insufficient support. Evidence and fit are bounded heuristics, not probabilities. Their product sorts interpretations of the same frame. A frame can support several techniques. Only the strongest supported interpretation contributes to the verdict alongside balance, technical structure and optional positive model evidence. Missing techniques have no cost.

[SceneMetrics](../Framer/Composition/SceneMetrics.swift) renders one 64 × 64 RGB grid per assessment. Luminance uses weights 0.2126, 0.7152 and 0.0722. Bilinear 32 × 32 samples supply window measurements and 10 × 10 patches support duplicate checks. [RegionalAnalysis](../Framer/Composition/RegionalAnalysis.swift) summarizes 8 × 8 cells once, with mean color, tone, chroma and edge density. [StructuralAnalysis](../Framer/Composition/StructuralAnalysis.swift) builds signed edge maps from that same raster. Geometry uses the upright visible frame with its origin at top left. Global structures must fit within the candidate before remapping to local coordinates. Color and light use only cells whose centers lie inside the candidate. Partial cells and thin features are a source of error.

| Implemented measurement | What qualifies and what it can miss |
| --- | --- |
| Center, thirds and golden ratio | Centering uses the 0.065 radius, clearance over 0.045 and edge balance above 0.62. Symmetry is independent. When detail balances an offset subject, credit the closer crossing within 0.043 of thirds or the golden divisions (3 − √5)/2 and its complement. Neither grid has priority. |
| Approximate symmetry | Check opposed tones and signed edge reversals in both orientations. Require directional energy and contrast. Explore tests axes at grid positions 17–47 on both axes and uses up to four promising locations to position windows. The new window must still support its own interpretation. This cannot establish a physical reflection. |
| Repetition | Look for several prominent peaks, regular intervals and autocorrelation. Also vote across individual scan lines at lags 3–14. This retains tilted brickwork lost by a summed profile. A further pass looks for four dark seams with light returns and similar spacing across neighboring lines. Perspective, curved arrangements and aliasing can still defeat it. |
| Negative space | Require one separated subject occupying under 32%, over 70% quiet exterior, low background edge density and a difference in tone or detail. Preserve at least 68% of the frame for well-supported open space. Edge-touching detections and missing subjects can make this too conservative. |
| Color and accents | Group sufficiently saturated cells into twelve circular hue bins with adjacent-bin tolerance. Look for two spatially separated, coherent clusters or compact vivid color among muted tones. Small complementary accents can survive a neutral background. A neutral palette carries no penalty. |
| Visual juxtaposition | Compare up to five disjoint detected regions using measured tone, texture and relative size. Separately compare adjacent smooth and detailed half-frames. These tests describe visible differences only. A region can be part of a larger object. |
| Detail and whole scene | Use measured contrast, fine detail, edge distribution, quiet margins, aspect and horizontal structure. A centered crop is never presumed better. The strongest supported original can compete directly. |

**Experimental measurements**

- Convergence tests opposed oblique rays ending near detail, using a small lattice and up to three subject centers. Check at least 24 rows of reach, consistent contrast polarity and at least 81% support on both rays. Skip sparse and very busy edge maps. This bounded search avoids a general Hough accumulator. Broken markings, shallow angles and oblique vanishing points are common misses. Lines supply perspective evidence only.
- An enclosure needs four near-axis-aligned continuous sides, coherent edge polarity, contrast across the boundary and detail well inside. Empty boxes fail. A rectangular picture on a wall can pass. Curved openings and physical foreground ownership remain unresolved.
- A missing beat inside an otherwise regular run can suggest an interruption. A bright or dark accent needs a compact group against a contrasting ring. These do not identify shadows, silhouettes, exposure faults or light sources. Darkness, a utility flag or low fine detail alone cannot trigger correction.
- Golden spirals, semantic juxtaposition, object names, reflection identity, foreground segmentation and depth guidance are deferred. The available RGB evidence does not establish them. No additional classification, custom model, depth stream or service is used.

### From observations to advice

[PhotoAssessment](../Framer/Composition/PhotoAssessment.swift) keeps technical measurements, the learned signal, framing risk, supported strength and one action separate. A strong verdict requires image structure plus corroboration. Rules alone can support a balanced pattern or color relationship. A salient edge patch has less authority than a clipped face. Several regions can form an intentional relationship. A promising view with unusually busy borders can test a single 12.5% trim using actual window pixels. The trim must improve balance by more than 0.10, lower relative border energy by more than 0.09 and preserve contrast, detail and subject margins. It costs one of the 36 measurements and no extra Vision calls.

Raw thirds recommendations remain available to the existing geometry tests. [Coach](../Framer/Views/DiscoveryView.swift) no longer displays them. The contextual gate suppresses corrections for strong or uncertain views. A supported framing action wins. Otherwise leveling requires a stable 4–13° correction, dominant horizontal structure, sufficient contrast and no stronger interpretation. Live angles need three consistent samples. A still has one estimate. The normal toolbar hides numeric roll. Tap the verdict to read the explanation. Live reasons need consecutive agreement. Three disagreements clear stale advice, even if successive reasons alternate.

### From regions to photographs

1. Allocate windows in rounds across the available strategies. Try a measured axis, a repeating strip, a pair of elements, an enclosing boundary, a convergence point with the wide ends, a color or tonal accent, a smooth-to-detailed transition, a quiet surround, a detail pocket, a broad view and eligible subject placements. Deduplicate nearly identical geometry before scoring. Stop at 36 measured alternatives, including any Coach trim.
2. Keep the Stage 3 area and resolution floors and face protection. For abstract studies only, an edge-touching saliency region covering at least 55% can be treated as a scene. Such a crop needs independent structural evidence. A well-supported pair, accent, opening or converging structure gets a preservation check. Context loss, especially below 44% area, costs merit.
3. Rank real window measurements. Give different interpretations a first pass before repeating any type. Reject overlapping frames above 0.58 IoU, or 0.36 for the same type. Also compare retained element indices and the mean absolute difference of actual luma patches. A difference under 0.045 counts as near-duplicate content even at disjoint positions.
4. Evaluate up to four actual crops, reduced to two or one by AssessmentBudget. If the original has no learned score the entire comparison stays rules-only. Retain the bounded Stage 3 model delta and normal 0.065 gain threshold. Placement alone needs model improvement or a meaningful balance gain in a weaker frame. A measured run occupying 9–36% of the original can earn an alternative when it survives intact, exceeds 40% of the new view and the model stays near parity. This offers a pattern study alongside the environmental view. It can lose context, so the original keeps a preference.
5. Return zero to three cards. An original can compete when strong or when a well-supported observation exceeds 0.72 with no correction. Keep the original temporal association, thumbnail pairing and guided reacquisition. Only an active guide hides the optional user grid. No spiral, line bundle or automatically chosen grid obscures the viewfinder.

### Before and after on local stills

The [README](../README.md#static-images) describes `Tools/analyze --compare` and the Debug report importer. Review the images first, then compare the original, recommendations and tight control with the printed scores. The control reruns subject detection. The earlier report recreates Stage 3 static advice, including its high-priority override. An approximate brightness signature checks that imported crop geometry belongs to the open image. It is a mismatch guard, not identity verification.

The tuning set comprised 18 local system and MATLAB examples, 13 [scikit-image](https://github.com/scikit-image/scikit-image/tree/v0.22.0/skimage/data) and [OpenCV](https://github.com/opencv/opencv/tree/4.x/samples/data) samples and seven left views from [Middlebury 2014](https://vision.middlebury.edu/stereo/data/scenes2014/). Six [OpenCV stitching inputs](https://github.com/opencv/opencv_extra/tree/4.x/testdata/stitching) were reserved for a separate check. The 44 inputs include photographs, graphics, two maps and a blank control. They are a convenience sample. No images or generated reports ship with Framer.

| Input | Stage 3 | Stage 3.5 and visual judgment |
| --- | --- | --- |
| MATLAB street 2 | Asked to move the subject down. Offered thirds and centered crops of the same car. | One detail crop keeps about 79%, cuts some asphalt and keeps the buildings. The change is useful but modest. |
| Brick, piano and facade | Missed brick repetition. Offered a mirrored piano detail. No facade idea. | Recognized rhythm in all three. Preserved the keyboard and brick wall. The facade also gets a 49% study of the repeating rows. The full view gives better context at ground level. |
| Adirondack, nest, blue sky and yellow building | Suggested more space around the chair, praised centering on the eggs and gave little explanation for the building. | Color makes the red and turquoise accents, blue eggs against brown twigs and blue against yellow worth noticing. The chair still touches the edge. |
| Classroom, playroom and play table | Focused on edge clearance or thirds. | The classroom crop contrasts the wall and wood detail but cuts chair backs. Coach still overemphasizes the peripheral chart. The playroom and table received generic observations without a compelling alternative. |
| Photograph of a photographer, astronaut | Thirds cut the tripod in the former. The latter kept its context. | Preserved both originals. The explanation about tone is less specific than the relationship between the person and the camera. |
| Launch scene, Yin-Yang and black | Praised open space, rated even the tight symbol fragment strong, stayed quiet on black. | Kept the launch uncropped but missed the value of its open sky. The fragment fell to promising. Black stayed unrated. |
| Six additional views | A thirds crop lost some of a dark interior. Kept mountain, waterfront and aqueduct views. | Kept those four originals and suggested no map crops. The interior retains the high ceiling. Its two-form explanation is debatable. The waterfront color observation misses the stronger mirrored arrangement and the aqueduct arches did not trigger rhythm. |

Stage 3 returned 29 cards, including nine crops. Stage 3.5 returned 30 cards, including **three crops** and 27 originals. The static Coach comparison went from eight directional or edge corrections to two edge corrections. More specific strengths and fewer redundant reframes were the clearest gains. The low number of alternatives, especially in ordinary rooms, is a remaining weakness. These counts do not measure creativity, and the six extra inputs are too few to estimate a success rate.

The 38-image Mac median for assessment plus discovery went from **13.05 ms** to **25.7 ms**. Across all 44 final inputs, the Stage 3.5 median was **25.7 ms** (1.4–45.5 ms), including a median **12.16 ms** for the grid, shared detectors and full-frame measurements. The separate initial Vision median was **10.5 ms**. Each file ran once per pass in the unoptimized Mac tool. Times exclude decoding, drawing sheets, processing the control and launching the app. The extra feature work has a real cost. The camera still needs sustained device profiling.

All **73 tests** passed on the iPhone 18 Pro simulator with Xcode 27.3. The 51 existing tests were preserved. The additional tests cover geometry, detectors and counterexamples, context, model and window limits, ranking, changing explanations and offline report matching. The unsigned iPhone Release build succeeded. Simulator checks showed Coach on the sample and a matching full-frame Rhythm preview on a static pattern. The [iPhone checklist](../README.md#stage-4-photographic-field-check) is outstanding.

## Stage 4 — Guided photography

### Why Explore stalled

Before changing code, the 44 local files above were rerun through `Tools/analyze --pairs`. Explore produced 27 full views and three alternatives, matching the earlier count. It was easy to spend several seconds waiting for permission to keep a view the photographer already had.

- Search started with techniques and rectangles. A salient box could mean one person, part of an object or most of a building. Applying the same clipping rule to all three blocked worthwhile details. Simply ignoring the boxes cut off important parts of the picture.
- A full view had a built-in advantage. An alternative had to pay for lost area, meet a gain threshold and survive several context and similarity checks. A genuinely different photograph could lose on a small change in the model score. The score could not explain whether a tripod or a reflection was essential.
- Ranking found only what was inside the current image. It offered no evidence about the next room, a better physical vantage point or content outside a crop. A square or panoramic preview also asked the user to achieve a shape the portrait camera would not save.
- The carousel transferred the decision back to the photographer. Coach was quieter than earlier builds, but a peripheral region such as the classroom chart could still drive an edge correction. Technique names competed with the next action.

The first increment replaced that interaction and tested it against the existing search. All 73 previous tests and five workflow tests passed before the new planner was introduced. The original search remains available in the Mac comparison tool. Guide reuses its measurements, crop rendering, optional aesthetics, geometry and budget. It does not expose card order or require selection.

### From an observed scene to one shot

1. **Perception** remains on the serial camera output queue. The visible snapshot is upright and owned, with at most 640 pixels on the long side. Camera buffers stay in the delegate. Photo disables the analysis path. The fast stream still handles faces, saliency, roll and scene changes at up to 4 Hz.
2. **Planning** runs through [PhotoEvaluator](../Framer/Vision/PhotoEvaluator.swift) on a separate actor. The [planner](../Framer/Composition/GuidePlanner.swift) starts with a relationship and solves for a view that contains it. It can keep several faces together, leave room below a face, isolate a run of edges, keep a color pair, preserve space or find detail below a change of light. A portrait includes only a geometric allowance for head and shoulder room. There is no body segmentation.
3. **Local evidence** comes from the shared measurements and [scene motifs](../Framer/Composition/SceneMotifs.swift). Four-connected groups on the 8 × 8 grid are compared with their adjacent cells for brightness, darkness, saturation or texture. Two unrelated bright patches need not belong to one shape. A separate test looks for sustained changes across rows. The indoor test looks for a brightness boundary across a relatively smooth area with a darker, detailed foreground. Colors are approximate hue bins. These signals cannot establish the identity of an object, the source of a shadow or a reflection.
4. **Camera feasibility** requires equal normalized width and height. A span of 0.66 means about 1.52 times the starting hardware zoom in either axis. There is no conversion from a panoramic crop into a portrait instruction. Guide checks device bounds, the observed source resolution (at least 220 pixels on the short side for a reframe), a maximum twofold relative increase and at most 1.65 times the preceding available lens or native crop preset. These are quality proxies. Actual lens selection, stabilization, exposure and fusion belong to AVFoundation. When a wider view is warranted, Guide can restore previously observed context after overzoom. It cannot preview unseen content beyond the starting view.
5. **Selection** uses up to 36 plans and at most four actual crop evaluations, shrinking with measured cost. Full-frame and crop candidates need concrete support. Retain face margins and avoid cutting through detected objects. A measured repeated pattern may intentionally fill the picture when a large edge-touching region covers it. Reject a weakened color pair, a lost structural relationship, an ambiguous match or severe damage to apparent quality. The internal priority weights relationship support, balance, contrast, added border clutter, a small preference for a distinct view and a bounded contribution from Vision. The historical `gain` field carries this priority in Guide. A lower-scoring aesthetic alternative can win. Numerical details stay in diagnostics.
6. **Confirmation** requires the same intention, overlapping geometry and similar image samples on two assessments. The live UI offers the first confirmed idea. Skip remembers the latest five proposal signatures without retaining five reference images. Skipping can expose a different viable idea or return to search. Two empty passes invite a slow scan. A static import needs one pass and never displays live readiness.

### Staying with the chosen photograph

[GuideSession](../Framer/Composition/GuideSession.swift) owns searching, found, guiding, refining, ready, lost and captured. Only an explicit skip, mode change, new test source or successful capture releases the intended view. A session interruption, change of lens, zoom, scene cut or viewport change invalidates alignment and pending work. Recovery always uses the pinned image. Capture remains independent of analysis. The normal review, retake and add-only original-file save path is unchanged.

[FramingTarget](../Framer/Composition/FramingTarget.swift) does lightweight image registration. The hardware zoom ratio predicts the scale. A 14 × 14 luminance patch is compared against translated windows of the current 64 × 64 grid with mean-subtracted normalized correlation. The search includes partially visible placements with over 70% overlap. It refines up to four plausible peaks because a thin edge can fall between samples. Separate near-equal matches, low contrast and weak correlation return loss. The search never replaces its reference with a moving estimate. It needs no prominent subject or persistent camera buffer.

A target right of center calls for panning right. A high target calls for tilting up. The filter finishes one axis before changing to the next and confirms a reversal. Centering tolerance scales with the target span. Inside 3.4% of span, a smaller view can offer a zoom button. Overzoom can prompt a wider view first. Only the user's tap or normal manual controls change zoom. The view model reads the returned factor, waits out transition frames and resumes matching. The camera can still shoot while seeking or lost.

Readiness needs two successive aligned observations with scale in 0.96–1.045, correlation above 0.90, sufficient retained detail and contrast, small local residuals and consistent color. A portrait also requires a fresh overlapping face for each intended face. No identity is inferred. The green corners, shutter ring and light haptic signal a match. One miss removes readiness. Substantial movement, missing frames and stale results also invalidate it. A move toward the scene, roll, perspective change, parallax, temporarily obscured content or a physical lens transition can all defeat the translation and zoom model. The recovery action is to find the reference again or skip.

A motion gate compares successive 8 × 8 sensor samples with global brightness changes separated from structural change. A mean absolute structural change over 23 or brightness shift over 44 on the byte scale defers unpinned assessment. The stronger scene-cut thresholds remain 46 and 85. Search normally starts at about 1 Hz, with the existing measured-cost budget and one in-flight evaluation. Pinned matching skips discovery and aesthetic inference. Its minimum interval is 350 ms, typically nearer 500 ms at the input cadence. Results older than 650 ms during tracking or 2.5 seconds during discovery are discarded. None of these timings determine shutter availability.

### Coach

The visible verdict no longer appends a technique label. A strong view receives acknowledgment. A cramped salient region needs corroborating local contrast and edge detail unless there is crowding or a face at risk. A face much darker than a bright scene can get one light suggestion. A face close in brightness to a substantially busier background can get one separation suggestion. Darkness alone is insufficient. Existing evidence for color, context, relationships, distracting edges and sustained roll still feeds the verdict or the optional explanation. The 44-file pass produced one primary correction compared with two in the baseline. Missing corrections remain possible.

### Photographic review

Use `Tools/analyze --guide` with explicit files. Each sheet shows the starting image, the proposed view and the last rendered view after following the cues. A single panel means no proposal. The [replay](../Framer/Vision/GuideSimulation.swift) changes only the axis named in the cue, alternating steps of 4.4% and 3.6% of the current view. It accepts the explicit zoom suggestion and invalidates alignment. Each step redraws from the original, fills unknown surroundings with gray, reruns face detection for portraits and feeds fresh samples to the same matcher and filter. It stops at ready, loss or 22 observations. The endpoint never uses the proposal rectangle to steer. Intersection over union is computed afterward. Debug **Compare frames…** runs the same replay off the main actor for stills only.

| Review subject | Starting picture and idea | Judgment after following the cues |
| --- | --- | --- |
| Classroom | The wall chart draws attention away from the wood and seats. Pan right, tilt down and zoom to isolate the change of light above them. | A cleaner relationship between the bright wall, rails and rows of seats. The foreground still cuts through chairs. This was one of the more useful changes in an ordinary room. |
| Chair, play table and playroom | Keep red against cyan around the chair. Emphasize the bright tabletop. Pass on the cluttered playroom. | The chair gains little beyond acknowledgment. The tighter table loses some surrounding clutter but clips a chair and leaves part of the orange bucket. The playroom still has no clear idea. |
| Building and street | Isolate the repeating facade or remove excess asphalt around the street activity. | The facade reads as a deliberate study and loses the ground floor. The street is a modest improvement. The generic texture description misses the main interest. |
| Astronaut and photographer | Follow a face into a closer portrait. | Expressions become clearer. The astronaut loses much of the shuttle and helmet. The other crop keeps the camera but cuts the tripod. Keep the originals if the setting tells the story. |
| Flower, coffee and motorcycle | Isolate the flower center. Avoid cutting through the cup or bike. | The petal texture makes a distinct alternative. Early trials clipped the cup, wheels and a bird’s beak. Stronger object protection removed those proposals. |
| Mountain, waterfront and aqueduct | Preserve broad layers and the waterfront color relationship. Pass on the arches. | Keeping the water preserves its mirrored subject by chance. The model has no reliable reflection detector. The missed aqueduct repetition and empty launch-scene result remain failures. |
| Lightning, abstract pattern and black | Follow the bright texture or keep the repeating layout. Stay quiet on the blank control. | The lightning reframe changes the emphasis only slightly. A repeated pattern can support several alignments. A tie should lose tracking. |

The same 44 inputs were reused for tuning and review. The six previously separate examples are now seen data. These are mixed local photographs, graphics and controls. The baseline counted cards, while Stage 4 counts a single first decision per input.

| Offline run | Changed view | Kept view | No offer | Median planning | Median registration |
| --- | ---: | ---: | ---: | ---: | ---: |
| Stage 3.5 before changes | 3 cards | 27 cards | — | 26.0 ms | — |
| Guide, original aspect | 8 | 11 | 25 | 16.35 ms | 8.09 ms |
| Guide, centered 3:4 start | 6 | 11 | 27 | 16.3 ms | 6.58 ms |

The Mac was an M5 Pro running macOS 27.2.1. One unoptimized run per set used the same local files. The old still tool analyzed up to 1600 pixels. Guide plans from a redraw capped at 640, so the timing change also reflects input resolution. The original-aspect run had a separate initial Vision median of 10.55 ms. Planning peaked at 53.4 ms and the 80 registration samples peaked at 15.74 ms. Planning includes the original assessment, crop requests and preflight matches. Registration includes the grid and filter, excluding rendering and face detection. These measurements exclude decoding, UI, capture and thermal effects.

All 19 proposals reached simulated readiness, including eleven stationary trials. The eight changed views took 5–11 observations and finished with 0.893–0.959 overlap. A diagonal classroom approach initially alternated pan and tilt. Finishing one axis simplified the sequence. In a separate 3:4 pass, the classroom initially lost a thin edge during tilt. Refining competing peaks recovered it. All 17 final portrait-format proposals reached simulated readiness. These are idealized translations of the same pixels with an exact zoom response. They establish neither photographic improvement nor how a beginner will handle real movement.

### Creative scene understanding

Apple's [on-device image prompts](https://developer.apple.com/videos/play/wwdc2026/241/) make a separate native experiment practical with the 27 SDK. It requires [compatible hardware and Apple Intelligence](https://support.apple.com/en-us/121115) plus runtime availability. Apple's [third-generation model description](https://machinelearning.apple.com/research/introducing-third-generation-of-apple-foundation-models) includes a 3-billion-parameter dense model and a larger sparse variant. The system manages the weights. Framer bundles neither. Check [Apple's framework use requirements](https://developer.apple.com/support/terms/acceptable-use-requirements-for-the-foundation-models-framework) before integrating. The shipping iOS 17 target has no Foundation Models dependency.

[SceneProbe](../Tools/SceneProbe.swift) is a separate macOS 27 experiment. It constructs only `SystemLanguageModel.default`, checks availability and uses a fresh session per explicit image, maximum 512 pixels and 96 generated tokens. It has no cloud fallback, live input or app target membership.

```sh
mkdir -p .build
xcrun swiftc -parse-as-library -swift-version 6 Tools/SceneProbe.swift -o .build/scene-probe
.build/scene-probe "/path/to/room.jpg" "/path/to/blank.png"
```

The nine local samples were the chair, classroom, playroom, building, coffee, photographer, mountains, waterfront and black control. Median session and generation time was 1.98 seconds, range 1.23–3.18. The model related the mug and red fabric to the chair, found the doll opposite the shelves and recognized the tower in the water. It missed the classroom lighting opportunity, described the saucer as beside the cup and invented a white circle on black. Some responses ran out of tokens. These errors would be especially costly as instructions. An on-device model can suggest relationships, but this trial does not justify letting generated text drive motion or readiness.

A smaller alternative is [SmolVLM-256M-Instruct](https://huggingface.co/HuggingFaceTB/SmolVLM-256M-Instruct). Its Apache-2.0 model card describes single-image inference under 1 GB of GPU memory. At four bits per parameter the weights alone would be roughly 128 MB before conversion overhead, vision processing, caches and activations. That estimate says little about iPhone memory pressure, latency or battery. Deployment would need a suitable runtime or conversion, packaging, license review and physical-device benchmarks. No third-party weights were downloaded.

Better semantic reasoning is likely necessary to judge whether a prop or a reflection carries the photograph. A larger model alone cannot guarantee that. A useful next experiment would give a local model a few verified view IDs and a skip option on a stationary scene. Check that its requested elements exist, discard stale results and compare blind keep rates against the planner. Profile battery and thermal cost before any camera integration. Continuous multi-second generation alongside the camera is a poor fit for the current feedback loop.

### Verification boundary

All 90 simulator tests passed with Swift 6 and Xcode 27.3 on the iPhone 18 Pro simulator, including all 73 prior tests with the mode rename. Both a signed iPhone Debug build and an unsigned Release build succeeded. The Debug signature verified locally. The simulator gave the sailboat and blue pattern the same rounded −0.92 aesthetic score. The simulator defaults to the rules-only path and retains the opt-in diagnostic launch argument in the README. Supported physical devices still use Vision aesthetics. Both simulator fixtures showed one reference with the default fallback.

Use the [physical field check](../README.md#stage-4-photographic-field-check) to evaluate real paired captures, lens handoffs, zoom accuracy, heat, focus, shutter lag, false readiness, direction clarity and whether people keep more photographs. The user subsequently tested Stage 4 on an iPhone and found the framing guidance significantly more useful. Detailed field measurements remain open.

## Stage 5 — Intelligent capture

The user found Guide useful in a physical iPhone trial. Its discovery algorithm, reference registration and sequence of framing directions stay in place. This stage adds one optional decision once the intended view lines up. Coach can make the same decision about the view being composed. Photo retains its ordinary camera controls and skips analysis.

### Camera audit and hardware limits

The audit covered the existing camera actor, controls, photo delegate, view model, evaluator, guidance state and views. The APIs below were checked against Apple's documentation and the iPhoneOS 27.3 SDK headers `AVCaptureDevice.h` and `AVCapturePhotoOutput.h`. Deployment remains iOS 17.

| Area | Existing behavior and Stage 5 decisions |
| --- | --- |
| Exposure and metering | The camera starts with system exposure behavior. A tap uses a supported [metering point](https://developer.apple.com/documentation/avfoundation/avcapturedevice/exposurepointofinterest) with continuous AE. The EV slider previously displayed the request immediately. It now separates the pending slider position from confirmed bias. A suggestion uses the active bounds and requires continuous AE. Zero compensation leaves scene metering in charge. |
| Focus and locks | Tapping continues to set one-shot autofocus and metering where supported. A suggested focus action uses [continuous focus at a point](https://developer.apple.com/documentation/avfoundation/avcapturedevice/focuspointofinterest) without changing the metering point. The preview layer converts between visible and device coordinates. A Coach lock tracks a rectangle only. A configuration lock gives the actor permission to write settings. Neither operation locks the image's focus or exposure. |
| Device and format | [DeviceSnapshot](../Framer/Camera/CameraControls.swift) records the active constituent, [ISO limits](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/miniso), [duration limits](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/maxexposureduration), current readings, AE/AF and white-balance capabilities, supported locks and photo dimensions for the active format. The [minimum focus distance](https://developer.apple.com/documentation/avfoundation/avcapturedevice/minimumfocusdistance) is a hardware limit in millimeters when available. Neither it nor normalized lens position measures distance to the subject. |
| Lenses and flash | Continue using the virtual rear device or wide fallback. Recheck reachable zoom against the hardware range and available presets after a constituent change. Manual zoom stays available. The device can select a different lens than expected. The photo output reports flash options and checks the requested mode per shot. Auto or forced flash suppresses EV advice because preview illumination may change. |
| Still output | The photo preset requests the largest supported dimensions of the active format and [quality priority](https://developer.apple.com/documentation/avfoundation/avcapturephotosettings/photoqualityprioritization). Actual delivered dimensions may be smaller. Review now reads selected ImageIO properties from the original file. The delegate, full original bytes, add-only saving and independent shutter path remain intact. |

### Choosing one adjustment

[PhotoEvaluator](../Framer/Vision/PhotoEvaluator.swift) uses the existing upright snapshot on its own actor. It shares the 64 × 64 grid with the existing analysis and reuses Coach's full-view metrics. Guide computes capture evidence only on aligned observations. The camera actor supplies a current device snapshot. There is no new stream or inference model. The 4 Hz input cap, 640-pixel long edge, adaptive planning budget and generation checks remain.

[CaptureAdvice](../Framer/Composition/CaptureAdvice.swift) uses relative brightness, edge energy, contrast, shadow and highlight fractions, channel saturation and a red-minus-blue color summary. These are preview proxies. A white surface can look clipped and a low-texture face can look soft. The engine has no direct sensor saturation measurement or sharpness guarantee. It returns wait, keep with a reason, or an offer with evidence, camera state, expected benefit and tradeoff.

- **Protect bright detail.** In the upper half, 8–54% of samples must be nearly white. Require nearby bright tones or a contiguous white band extending down from the top. Require contrast, a usable lower half, limited deep shadows and no detected face. Try −0.3 EV, or −0.5 EV for larger areas. The wording avoids claiming that this area is sky or that lost detail can be recovered.
- **Brighten the face.** Require one primary face occupying over 1.8% of the image with visible detail, mean tone 0.105–0.30 and a gap of more than 0.23 below the frame mean. Check bright and saturated areas before suggesting +0.4 EV. Global bias also brightens the background. If both ends are at risk, favor the existing exposure.
- **Focus on the face.** If exposure does not take priority, look for one clear, inset face larger than 2.5% of the frame. Its detail must be appreciably lower than a detailed background. Require a continuous AF point outside the face and more than 0.22 normalized units away. A user's focus tap takes precedence. The point is applied once and verified by reading the device. Only the photographer can verify the face looks sharp.
- **Keep the current settings.** Protect strong views, intentional light and shadow ideas, existing manual bias and low-light auto processing. Bias suggestions are clipped to the reported range and dropped below a useful 0.2 EV change. The low-light guard uses mean tone below 0.25, live duration over 40 ms or ISO above 1250 as conservative reasons to refrain from changing EV. These values are heuristics. The optional Coach explanation and diagnostics can show the keep reason. Guide simply shows readiness.

The existing sensor signature gate defers work during substantial changes across the scene. On otherwise steady samples a center shift above 0.055 or overlap below 0.52 suggests possible subject movement or inconsistent detection. Wait for fresh agreement. This cannot distinguish every pan from object motion or identify a sport, speed or intentional motion blur. No motion permission or new sensor stream is needed.

### Reversible controls and stale results

Two compatible assessments are needed to present an adjustment. A changed direction, inconsistent brightness, newly moving subject, missing face, changed lens, unstable camera or unsupported operation can withhold it. A tap on the explanation gives the reason and downside. Apply or Focus is explicit consent to change the live camera. The preview shows what the camera actually does. Undo restores the previous setting if the original lens, value and capability still match. Dismissing keeps the current settings. The user can shoot throughout. Applied settings can persist into later shots.

[CameraService](../Framer/Camera/CameraService.swift) checks session state, request order, generation and hardware limits on its serial executor. It holds [the device configuration lock](https://developer.apple.com/documentation/avfoundation/avcapturedevice/lockforconfiguration%28%29) only for validation and configuration. The [bias completion](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuretargetbias%28_%3Acompletionhandler%3A%29) is awaited outside the lock with a two-second timeout. New requests supersede pending ones. Readback, including the failure path, supplies the displayed state. The slider thumb may track a pending drag. After a change, stale assessment work is cancelled and Guide requires fresh confirmation against the same pixels. It can request reacquisition if the brightness or scene changes too much. There is no periodic hardware correction.

### Why some controls remain automatic

[Apple's manual exposure documentation](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuremodecustom%28duration%3Aiso%3Acompletionhandler%3A%29) explains that still processing can override preview exposure duration and ISO for fusion. Guaranteeing custom or locked values requires speed priority. A shorter exposure could reduce blur in action but raise noise or require more light. A longer exposure might help a stationary scene and make handheld blur worse. The sampled motion evidence does not justify giving up quality-prioritized processing. Framer reads these values and leaves shutter speed, ISO and hardware locks alone.

A warm sunset, cool facade or mixed indoor lighting cannot be reliably separated from an unwanted cast using mean colors. The camera snapshot reads [white-balance gains](https://developer.apple.com/documentation/avfoundation/avcapturedevice/devicewhitebalancegains) and converts them to a diagnostic estimate only when each is finite and within 1 through the device maximum. Color alone never triggers an adjustment. Framer never locks or writes gains, so automatic white balance remains in control.

### Verification and photographic evidence

- Xcode 27.3 built and passed **105 tests** on the iPhone 18 Pro simulator, including all 90 previous tests. The additional tests cover capability bounds, conflicting evidence, light and color intent, focus precedence, movement, stale offers, readback and reversal validation, lens reach, Guide persistence, evaluator gating and encoded metadata. A signed iPhone Debug build passed local signature verification. The unsigned device Release build succeeded. The simulator showed the original sailboat Guide reference.
- On the same 44 Mac files, all 19 Guide proposals, direction sequences and simulated endpoints matched Stage 4. The settings-only diagnostic measured a **2.14 ms median** (2.03–4.06 ms) for evidence including the scene measurement and one decision on an already rendered grid. This unoptimized Mac run excludes initial Vision, planning, device calls, temporal confirmation and UI. Coach reuses a measurement in the app. These timings cannot predict iPhone latency.
- The isolated pass assumes continuous AF/AE, centered focus, zero compensation, ±2 EV and flash off. It produced one possible −0.3 EV adjustment, on the first street image. Inspecting that scene showed a broad white opening between buildings and a midtone road. The second street retained its darker subject. No settings change was suggested on the remaining examples, including snow, the waterfront and the two portraits. The sample lacks representative backlit faces and live motion. The positive face and focus cases use controlled test grids. A low prompt count could mean missed opportunities.
- [StillMetadata](../Framer/Models/StillMetadata.swift) reads dimensions and available EXIF ISO, duration, bias, focal length, flash and white-balance mode. Review compares reported bias with the pre-shot readback within 0.06 EV. Missing tags stay unknown. A matching bias cannot establish how every exposure in a processed image was made. The existing waterfront file reported 3888 × 2592, ISO 100, 4 ms, zero bias and 25 mm. Passing this same file twice verified the pair workflow as a duplicate control only.
- No matched real iPhone auto/adjusted files were supplied. The [Stage 5 field checklist](../README.md#stage-5-capture-field-check) covers the comparison still needed. Run `Tools/analyze --capture-pair automatic.heic adjusted.heic` on explicit local originals. Inspect the sheet and full files for lost face or sky detail, noise, blur and mood before reading metadata. Check whether auto looked better, whether the advice arrived in time and whether focus or exposure remained stable. No live buffers are stored or uploaded.

## Stage 6 — Intelligent photo review and editing

### Ownership and responsiveness

The shutter passes the presence of a pinned Guide shot and its idea into [ReviewPhoto](../Framer/Camera/PhotoCapture.swift). The active camera reading supplies exposure compensation. No video pixels, viewing rectangles or tracking patches enter the editor. Review owns an immutable copy-on-write Data value, a unique identity, the original file tags and an upright ImageIO thumbnail capped at 2048 pixels. Every mode uses the same review path. Photo still skips live analysis.

[PhotoReviewView](../Framer/Views/PhotoReviewView.swift) shows that image immediately and leaves Retake and Save Original independent of the evaluation. The camera stops while review owns the screen. A utility task on a separate actor checks the still. A per-review renderer can respond to sliders without waiting for the suggestion. Its only cached source is an upright preview capped at 1440 pixels. SwiftUI cancels superseded work and ties the view to the shot ID. [PhotoEditor](../Framer/ViewModels/PhotoEditor.swift) checks the ID, recipe and cancellation before publishing a render. A failed render falls back to the original and disables export of that recipe. A framework call already in progress may finish after cancellation. Retake never waits for it. Only a requested save makes the screen busy. A permission denial or export error leaves review available for a retry.

### What merits a suggestion

[EditAdvisor](../Framer/Editing/EditAdvisor.swift) uses up to 640 pixels on the long edge. It runs the existing Vision subject and horizon requests on the upright still, maps the entire image, and reuses the composition assessment with live discovery disabled. A 64 × 64 grid provides luminance percentiles, bright-area coverage, channel saturation, average channel spread and overall color bias. These complement subject brightness and contrast, edge placement, quiet area, framing risk and technique evidence. They are display-referred estimates. A bright white surface can look clipped and a dark face box can include hair, clothing or background.

The engine leaves strong photographs, featureless scenes, utility classifications and large tonal extremes alone. Examples of conservative stops include mean luminance outside 0.25–0.75, standard deviation at least 0.285, a very quiet frame, or dark and bright tails together. A compensation magnitude of at least 0.08 EV protects a deliberate exposure or accepted capture decision. A pinned shot blocks automatic reframing and monochrome. Guide studies of light, shadow, contrast, minimal space or color suppress suggestions completely. Manual edits remain available.

| Idea | Evidence and test on the rendered result |
| --- | --- |
| Soft portrait | A detected, textured face must occupy over 1.8% of the picture and sit at least 0.12 below the overall brightness. Lift shadows according to the gap and optionally ease highlights. The measured face must brighten by 0.016–0.07 with limited change in overall chroma. This is a global curve. There is no skin mask. |
| Balanced light | Broad bright regions and useful remaining tonal range justify a small highlight reduction and shadow lift. Both the fifth and 95th percentiles must move inward, retaining over 84% of the contrast with little change to the color bias. No clipped information can be reconstructed. |
| Natural contrast | A textured, narrow tonal range with limited color bias can support more contrast and occasionally up to +0.20 EV. Both local and overall contrast must increase. Reject a contrast jump of 35% or more. |
| Quieter edge or level horizon | A conservative one-eighth trim must already satisfy the original composition checks, then reduce border energy and improve balance on the rendered crop. A 1.4–3.5° horizon correction needs confidence above 0.87 and dominant horizontal edges. Re-run Vision and require residual tilt under 0.65°. Both routes require margins, successful requests and no loss in subject count. Neither is offered for a detected face or pinned Guide shot. |
| Black and white | Only consider it alongside a tonal idea in a textured scene with moderate chroma and little evidence of a color accent. Start from that image’s tonal recipe. The output must visibly lose color and retain at least 92% of the original contrast. |

At most three proposed recipes are rendered from the same source. Framer remeasures each result, reusing subject locations only when geometry is unchanged. It checks clipping, contrast, average brightness, saturation and framing risk. On supported devices the original and each candidate can also receive a Vision aesthetics score. If the first request is unavailable the remainder use measurements alone. A drop greater than 0.12 can veto an edit. A paired score change contributes at most ±0.005 to a measured gain. No score increase can replace the idea-specific test. The best surviving color or geometry edit can have one distinct monochrome alternative. Zero survivors is a normal result.

### Recipes, pixels and saving

[EditRecipe](../Framer/Editing/EditRecipe.swift) stores finite, bounded deviations from the source. A drag records one history entry. There are up to 40 undo steps. Reset and applying a suggested recipe are undoable, and a new edit clears redo. Previewing an idea only changes the temporary display. Cancel restores the previous recipe. Holding the image or toggling compare displays the original. The history lasts for this review only.

[PhotoRenderer](../Framer/Editing/PhotoRenderer.swift) shares one Core Image context with intermediate caching disabled. For export, ImageIO decodes the original at source resolution once per export. The graph applies the EXIF orientation, rotates about the upright center and fits the largest same-aspect rectangle inside the rotation. For width w, height h, absolute sine s and cosine c the scale is `min(w/(wc + hs), h/(hc + ws))`. The four crop insets use percentages of that rectangle from the top left. The renderer flips the vertical origin for Core Image, rounds to pixel boundaries and translates the result to zero. A crop changes the aspect ratio. Straightening loses some edge pixels. Neither operation stretches the image back to the starting dimensions.

Exposure, temperature and tint, a five-point tone curve, vibrance and saturation are conditional stages. Positive tint goes toward magenta. The curve controls black point, shadows, contrast and highlights. There is no automatic white balance correction, sharpening, vignette, local retouching or generated detail. Manual extremes can still clip color or exaggerate noise.

JPEG, HEIC, HEIF and PNG are eligible for editing. Other decodable previews retain original-only saving. The app requests an SDR representation for review and editing. Wide-gamut RGB sources render into Display P3 and other sources into sRGB. Output is an upright 8-bit JPEG at 0.96 quality. This is a lossy conversion. Apple's [HDR workflow](https://developer.apple.com/videos/play/wwdc2024/10177/) describes the separate SDR and HDR renditions needed to construct a new gain map. An old map may no longer describe the edited tones or crop. Framer leaves gain maps, depth and other auxiliary images with the original. True HDR editing and export are deferred.

The export keeps available capture dates, camera and lens information, exposure, focal length, flash and white balance. Dimensions are rewritten and orientation is upright. Maker notes, location, original thumbnails and arbitrary metadata are excluded. The save dialog explains the tradeoff. Save Original submits the captured bytes directly. Save Both creates two distinct assets in a single add-only Photos change. Save Edited submits only the JPEG and releases the unsaved source on leaving review. Framer never requests library browsing access. The recent preview comes from the saved copy when an edit is included.

### Rendered comparisons and limits

`Tools/analyze --edits` ran on the previous 44 local files and eight additional Mac desktop thumbnails including Catalina Sunset, Catalina Silhouette and Big Sur night scenes. These include graphics, small fixtures and previously seen tuning images. The run used no live Guide or exposure history. Thirty originals rated strong. Five candidates were rendered on four inputs. Three inputs received an idea, one with a second interpretation. The other 49 retained the original, including a grass texture whose candidate failed the checks. A low offer count can also mean useful edits were missed.

| Reviewed image | Visual judgment |
| --- | --- |
| Second street, 640 × 480 | Easing the highlights slightly softened the pavement glare. The distant white sky stayed white. The monochrome alternative made the cars and lines of the buildings easier to read together, at the cost of the small patches of color. I preferred monochrome for the shapes. The color edit alone was a marginal change. |
| Playroom, 2800 × 1908 | Folds in the dark chair were easier to see and the bright blinds stayed restrained. The red shelving, blue chair and warm room light remained recognizable in the full JPEG. The crowded background still competed with the toys. The tonal edit helped a little. |
| Brick, 512 × 512 | Slightly darker brick faces gave the mortar lines more separation. The original already conveyed the rhythm. The change was optional. |
| Portrait, night, silhouettes and open views | The astronaut portrait kept its existing skin color and surrounding context. The red and blue night foliage stayed dark, and the Catalina sunset kept a dark foreground against the warm horizon. No extra contrast or cropping was proposed for the already strong shoreline, mountains and open horizon. These examples do not establish skin-tone accuracy on a backlit person. |

On the M5 Pro, the unoptimized review pass took **27.9 ms median** over 52 inputs (17.8–163.4 ms), starting after thumbnail decoding. The four full JPEG exports took 3.3–72.6 ms excluding Photos. Mean absolute RGB differences between the preview and the decoded export on the small grid were 0.00038–0.00405 on a 0–1 scale. This is a rough consistency check. It cannot establish preservation of fine detail, HDR appearance or photographic preference.

Xcode 27.3 passed **122 simulator tests** including the previous 105, an unsigned device Release build and local signature verification of the signed device Debug build. Tests include all eight EXIF orientations, asymmetric cropping, scaled preview and full export, P3, a generated HDR gain map, invalid and unsupported inputs, resource separation, recipe bounds, history, cancellation, stale results, adaptive rendering and preservation of intentional scenes. The 44-file Guide replay matched Stage 5 decisions, sequences and endpoints. Simulator checks showed the recommendation and adjustment panels. There was no new physical iPhone run. Use the [review checklist](../README.md#stage-6-review-field-check) for real add-only saves, skin tones, HEIC/HDR viewing, large-file memory use, latency and photographic value.

## Stage 6.5 — Creative intelligence and editing refinement

### Baseline and diagnosis

The baseline was a private copy of the working sources, tools, tests and documentation taken before the changes. Git HEAD was still Stage 4. The old tool reproduced all three previous primary recommendations and the single monochrome alternative. The comparison used the same 52 files, in order, with checksums verified before the final run. Thirty strong originals never reached a recipe. In total 48 files produced zero proposals. Only five candidate renders were evaluated across the remaining four files. This put the largest constraint on generation. The aesthetic score could influence a strong verdict, but rejection of rendered candidates could explain only a small part of the low coverage.

Stage 6 required a tonal suggestion before offering black and white. Face detection excluded all other treatments. A trim required a successful prior composition check, margins on every subject and another test on rendered pixels. A level correction required both strong horizontal edges and no leading technique at all. Those are different problems. A bright, already well-lit portrait needs no lift. A visibly tilted edge can also be perspective. Reducing every threshold would create risk without adding a useful artistic choice.

### Two paths through Review

[EditAdvisor](../Framer/Editing/EditAdvisor.swift) still owns corrections. It accepts a second route for a shaded face with confidence above 0.85, local energy above 0.028, scene-to-face brightness gap above 0.20 and measured subject contrast above 0.18. The original rendered face gain and color limits still apply. The common precheck for geometry allows 5.5% margin. Trim still has to retain subjects and measured relationships. A placement-only technique can coexist with a horizon correction that passes the residual angle test. Compensation of magnitude 0.025 EV or greater blocks automatic corrections. No automatic color cast removal is attempted.

[StyleAdvisor](../Framer/Editing/StyleAdvisor.swift) uses the same upright 640-pixel source and original assessment. It measures color coverage and strong channel spread, red versus blue balance, separation of populated hue bins, upper versus lower brightness and the earlier subject and structural evidence. These are proxies. A dominant hue does not reveal the color of the illuminant.

| Direction | How the recipe changes |
| --- | --- |
| Natural | Use the measured shade, upper percentiles and tonal spread to open darker areas gently. Skip for deliberate exposure and silhouette evidence. |
| Cinematic | Use a soft highlight shoulder and contrast scaled to existing depth. Reduce the effect on faces and avoid a shadow lift on silhouettes. |
| Film | Compress highlights and reduce saturation according to existing chroma. Limit warmth shifts on faces and pronounced casts. No added grain. |
| Moody | Lower dark midtones where the dark tail leaves room. Avoid faces, large dark tails and manual exposure decisions. |
| Vibrant | Use vibrance with a smaller saturation change. Reduce strength as intense colors occupy more of the frame. Exclude faces and silhouettes. |
| Monochrome | Require tonal edges or geometry and protect important color relationships. A supported tonal fix can seed the mapping. The style can also stand alone. Pinned Guide shots always retain color. |

The renderer tests up to three corrections and six creative candidates sequentially. Checks cover new near-white channels and clipped shadows, highlight edges, deep-shadow lift, local contrast, subject visibility, face brightness, compensation and color change. The average absolute RGB difference on the 64-square grid must reach 0.009 against the original and 0.014 against preceding comparable treatments. Aesthetic support can shift creative ranking by at most 0.04 for the first two plausible surviving styles. A lower score alone cannot veto them. A correction takes priority. Otherwise a promising photograph with a fit of at least 0.69 can receive one creative suggestion if there is no utility flag or deliberate exposure. Strong originals can have optional styles without a recommendation.

[PhotoReviewView](../Framer/Views/PhotoReviewView.swift) starts on Original. A star marks the one primary suggestion. Up to two additional options appear first. The ellipsis exposes the remaining distinct choices. Thumbnail tasks render only as needed from a shared 168-pixel source for that shot. Their identity includes the recipe and shot ID. Changes to the selection use the existing separate 1440-pixel renderer. Retake cancels work and starts a fresh editor. A running framework call can finish before cancellation takes effect.

[EditRecipe](../Framer/Editing/EditRecipe.swift) stores a treatment, strength and absolute manual overrides, including an explicit zero. Strength interpolates each treatment parameter toward its neutral value, including crop insets and angle. This avoids blending two differently framed images. At 0% with no overrides the renderer returns the original. At 100% the full recipe applies. A manually set parameter wins at every strength. Selecting a different treatment restores full strength and keeps overrides. Original and Reset clear both layers. Undo and redo include selection, intensity and manual changes. Tapping a thumbnail commits one history step. Preview remains temporary until Apply.

### Capture decisions

[CaptureAdvice](../Framer/Composition/CaptureAdvice.swift) counts tones above 0.90 to check headroom and measures the concentration of near-white samples in upper 8 × 8 patches. A moderate face deficit can justify +0.2 EV. The larger +0.4 EV still requires a darker face, larger gap and more headroom. An upper patch covering at least 65% of its cell with neighboring tonal evidence can justify −0.2 EV when the clipped fraction is below the old 8% threshold. Existing foreground and subject checks still apply. A very confident face with substantially less detail than the background can qualify for a focus move from 0.17 frame units away. Dim conditions require stronger focus evidence. User taps take precedence.

The paired 44-file capture evaluation still produced only −0.3 EV on the first street. Only seven inputs had even 2.5% near-white upper samples. The second street had a dark salient region at 0.261, below the 0.28 protection threshold. Lowering global exposure there could hide the car. High-key backgrounds, a strong facade and maps offer poor evidence for new EV prompts. The controlled tests exercise moderate backlighting, an upper patch, manual exposure and off-point focus. No new automatic ISO, shutter, focus or white-balance writes were added. Motion, flash uncertainty, high ISO and slow exposures still favor waiting or leaving exposure alone.

### Matched evaluation

To repeat locally, retain the private Stage 6 source copy and its generated output folder. Pass the exact same inputs in the same order to both commands. The comparison checks names and positions. Verify file contents independently when replacing the dataset.

```sh
.build/stage6-baseline/Tools/analyze --edits first.jpg second.heic > .build/previous-review.log
Tools/analyze --compare-edits .build/previous-review.log first.jpg second.heic
```

Each numbered review sheet shows the input, old primary JPEG or original, new primary preview or original, optional treatments and rejected renders. Labels include settings and reasons. The separate numbered sheet pairs each new primary preview with its decoded export. The CLI uses any recorded bias and has no live Guide history. The old CLI assumed zero bias. The files include graphics and small desktop thumbnails alongside photographs, and were used during tuning.

| Measure | Stage 6 replay | Stage 6.5 |
| --- | ---: | ---: |
| Images with a primary recommendation | 3 | 5 |
| Images with any surviving choice | 3 | 46 |
| Images with more than one choice | 1 | 28 |
| Candidate recipes evaluated | 5 | 186 |
| Median review time after decoding | 27.6 ms | 65.1 ms |
| Range | 14.8–111.0 ms | 15.2–162.0 ms |
| Maximum resident size for the complete Mac command | 459.0 MiB | 608.6 MiB |
| Median capture evidence and decision | 2.14 ms | 2.41 ms |

The same three fixes survived. The two new primary ideas were Cinematic on the warm plant still and the sunset. Twenty-seven of 30 strong pictures had optional treatments, none promoted. Of 186 evaluated candidates, 92 survived. Forty-two were too close to the original and 35 were too close to a higher-ranked option. Other reasons included clipping, excessive color change and deep-shadow lift. There were still no positive face lift, trim or level recommendations on this set. Controlled cases cannot establish how often they will help real photographers.

- On the street with cars, monochrome separated the rooflines and reflections well. The old and new primary color versions were essentially the same. Vibrant exaggerated small patches of color without helping the bright sky. The new checks rejected it.
- The plant still retained the warm room light while softening the yellow cloth and giving the branches more separation. Moody was close enough to omit. In the playroom, the original shadow adjustment remained useful. Monochrome removed some of the distracting color but also lost the relationship between the toys and shelves.
- The sunset kept the dark foreground. The new highlight treatment made a subtle difference around the warm band. I would keep the original as well. Early Vibrant renders overemphasized blue in the sunset and mountain sky. This led to lower vibrance and saturation bounds and a separate silhouette guard.
- The astronaut portrait stayed unchanged. A small contrast change barely differed from the source. The facade kept its original geometry, and the cooler monochrome study of the open rocky horizon was a plausible alternative. The uncluttered blurred clock and very dark colored foliage were left alone. Night launch imagery benefited more from restrained color than the initially rejected intense blue.
- These are visual judgments about local renders. Cars appear in streets, and the set has limited human portraits, skin tones, bright backlighting and real camera motion. The additional choices require field review for usefulness and visual redundancy.

The timings are unoptimized M5 Pro measurements, including Vision and rendered assessment. The capture timing starts with a grid. The memory readings are from `/usr/bin/time -l` on already compiled, separate 52-input `--edits` runs. They include framework caches, file processing, comparison sheets and JPEG exports. The commands produced different numbers of exports. These figures cannot isolate review memory or predict iPhone peaks. Five new full-source exports took 3.4–71.9 ms. Mean absolute RGB differences between preview and decoded export ranged from 0.00038 to 0.00405. This coarse check cannot verify fine detail or color accuracy.

### Export investigation and verification

The installed iOS SDK exposes Core Image HEIF, HEIF10 and paired HDR image output. A native Mac probe encoded the same 512 × 512 P3 sample twice. The SDR HEIF contained no gain map and reported 1.0 headroom. Providing a synthetic two-stop brighter companion produced a mapped HEIF reporting 4.0 headroom on expanded decode. This demonstrates encoding and readback only. Apple's [HDR editing guidance](https://developer.apple.com/videos/play/wwdc2024/10177/) describes the need for consistent edited renditions. Framer's current curves, measurements and previews target SDR. Reusing the original gain map after a crop or tonal edit would be unreliable. The app continues to disclose the SDR JPEG conversion and keeps the original bytes available. Further work requires matched HDR edits, metadata checks, display comparison and device memory testing.

All 136 tests passed on the iPhone 18 Pro simulator, including the previous 122. Signed device Debug verification and unsigned Release succeeded. All 44 Guide decisions, direction sequences and simulated endpoints matched Stage 6. No physical phone measurements were taken. Use the [Stage 6.5 field checklist](../README.md#stage-65-creative-field-check) before judging capture responsiveness, real skin tones, display consistency or keeper rate.

## Stage 7 — Everyday camera

### Baseline and boundaries

The working tree included Stages 5–6.5 beyond the Stage 4 Git revision. The unmodified checkout passed 136 tests. A local source snapshot and checksummed list of 52 inputs allowed matched comparisons. The synchronized Xcode targets, personal signing overrides, bundle identifier, Swift 6 isolation and iOS 17 deployment target stayed intact. The implementation uses the iOS 27 SDK with runtime availability checks.

The audit found five portrait dependencies. App.xcconfig declared only portrait, CameraView forced 3:4, preview and photo connections used fixed 90° rotation, Vision assumed a right turn and swapped dimensions, and the slow snapshot independently applied that same turn. The old viewport reset also left a pinned Guide patch available for matching after a turn.

### Geometry from camera to file

[CameraRotation](../Framer/Camera/CameraRotation.swift) reads this window's interface orientation on layout and transitions, including a turn between landscape directions. UIKit handles physical rotation thresholds and orientation lock. Unknown and unsupported readings leave the last valid direction intact. Face-up readings never force a rotation. Upside-down portrait is excluded on iPhone. A locked portrait interface produces portrait shots even when held sideways.

[CameraGeometry](../Framer/Models/CameraGeometry.swift) combines direction, per-camera sensor angles, mirroring and photographic aspect. Landscape right means the port is on the right in interface coordinates. The device orientation enum names the same hold landscape left. The iOS 27 [rotation coordinator](https://developer.apple.com/documentation/avfoundation/avcapturedevice/rotationcoordinator/videorotationanglerelative%28todeviceorientation%3A%29) supplies static angles relative to each requested orientation. This keeps a single orientation policy through rotation lock. On iOS 17–26 the built-in iPhone fallback uses the following clockwise degrees.

| Mount | Portrait | Landscape left | Landscape right |
| --- | ---: | ---: | ---: |
| Rear | 90 | 180 | 0 |
| Conventional front | 90 | 0 | 180 |
| Portrait-mounted front with sensor compensation support | 0 | 270 | 90 |

Apple describes the [front sensor change and compensation](https://developer.apple.com/videos/play/wwdc2026/341/?time=564). Where supported, Framer disables the optional legacy photo sensor compensation so the camera-specific transform refers to native pixels. Verify the fallback on older iPhones and the new front hardware separately.

- The main actor configures the preview connection. The camera actor applies the frozen shutter geometry to the photo connection immediately before submission. Both check angle and mirroring support. The video data connection is explicitly unmirrored and set to 0° at installation. Apple documents the different [rotation costs and EXIF behavior](https://developer.apple.com/documentation/avfoundation/avcaptureconnection/videorotationangle) of these outputs.
- Vision reads the native buffer with EXIF orientation. The slow Core Image graph uses that same orientation, including any horizontal reflection after rotation. The visible rect comes from [CoordinateConverter](../Framer/Composition/CoordinateConverter.swift). Horizon uses it as an ROI. Faces and saliency are clipped and filtered against it. The change detector samples only the corresponding portion of the Y plane. The delegate still owns every buffer through return, samples at up to 4 Hz and eagerly renders only a due snapshot capped at 640 pixels. All subsequent regions use top-left visible coordinates. Applying another mirror in the overlay would reverse them.
- A tap or suggested focus point is scaled into the actual layer bounds. AVFoundation's layer conversion accounts for angle, crop and mirroring. Reading back the current device focus uses the inverse layer conversion. A delayed write checks the analysis generation. Hardware metering and the geometric composition lock remain independent.
- The fitted viewfinder itself defines the frame. A ratio of 16:9 becomes 9:16 in portrait. Guide still uses equal normalized spans, preserving the selected aspect during a real optical or digital zoom. The same face, group, subject margin, background and light evidence applies to both cameras. The visible image determines pan and tilt. A size-only adjustment, lens handoff or zoom keeps the reference and requires fresh matches. The patch matcher supports translation and scale. A turn, ratio change, mirror change or camera swap clears the patch, skipped proposals, lock and alignment and returns to search. Analysis generations reject old samples even on 180° turns and square frames.
- The encoded file carries its own orientation. ImageIO applies it once to the full review thumbnail. Review assesses the centered frame and all edits start there. Holding the image shows the full original. A full-resolution export applies file orientation once, then the same centered crop, straightening, manual edge trims and tone graph. The JPEG has upright pixels and orientation 1. Rounding may differ by one pixel. Stabilization, processing and differences between video and still field of view require a real edge comparison.

### Hardware, controls and preferences

[CameraService](../Framer/Camera/CameraService.swift) retains the same serial executor, quality priority, largest supported photo dimensions and independent preview. A switch gates analysis, removes the old lens observer and rebuilds the graph in a configuration transaction. It attempts to restore the previous device on failure. The UI discards stale hardware capabilities, selections and undo state. The service resets supported focus, metering, zoom and bias on installation and after backgrounding. Retake within a session keeps deliberate shooting settings.

On iOS 17.2 and later, [AVCaptureEventInteraction](https://developer.apple.com/documentation/avkit/avcaptureeventinteraction) on a UIKit host forwards the ended phase to the ordinary shutter, including timer cancellation. The interaction is enabled only during eligible live use. The photo readiness coordinator, scene phase, single-shot gate, viewfinder geometry and interruption state govern availability. No volume monitoring or audio-session manipulation is used. On iOS 18 and later, sessions reporting [Camera Control support](https://developer.apple.com/documentation/avfoundation/enhancing-your-app-experience-with-the-camera-control) can install a system zoom slider and controls delegate. The system changes zoom. Framer refreshes capabilities and invalidates analysis without issuing another zoom write. Lock Screen launching and custom extensions are outside this build.

[CameraPreferences](../Framer/Camera/CameraPreferences.swift) encodes one versioned UserDefaults value. Missing or unreadable data restores defaults. Mode buttons affect the current session. The settings picker determines the next launch. Haptics gate the shutter and Guide readiness taps. The optional [level](../Framer/Views/CameraLevel.swift) uses a 10 Hz [accelerometer](https://developer.apple.com/documentation/coremotion/getting-raw-accelerometer-events) only while displayed. It suppresses readings far from 1 g, close to face-up or beyond 25° and smooths small changes. Translation can still affect it. Vision's separate horizon evidence continues to govern Coach. Photo skips Vision.

### One outstanding file

[CameraViewModel](../Framer/ViewModels/CameraViewModel.swift) freezes the current intent, frame, flash and behavior when the timer fires or an immediate shutter is accepted. The photo delegate waits for AVFoundation's terminal callback. One request can be outstanding through automatic saving. A second shutter cannot overwrite an unsaved file.

| Path | Work and recovery |
| --- | --- |
| Review | Stop the session and open the shot without committing anything. An original save remains possible even if preview decoding fails. |
| Quick Capture | Keep the live preview running and send the original to Photos. Skip the 2048-pixel review decode and all review inference. On failure retain the file, stop capture and open recovery in Review. |
| Save and Review | Decode and save concurrently. The user can inspect the shot as soon as decoding finishes. Block dismissal and another write until both operations settle. Success makes the original ineligible for another original or both request. |
| Import or recent | Mark the source as existing. Only export a separate edited or framed copy. Dismissing the editor never writes to Photos. |

[PhotoLibraryWriter](../Framer/Camera/PhotoCapture.swift) serializes full-source rendering and add-only transactions off the main actor. Original data goes straight into the creation request. Both resources use a single Photos transaction with two assets. Only success updates the last file and its 128-pixel thumbnail. Thumbnail failure after commit cannot trigger a second write. Denial or write failure leaves the previous thumbnail, original data and retry route intact. Recovery is in memory. Process termination can lose an unsaved capture.

The native [Photos picker](https://developer.apple.com/documentation/photokit/bringing-photos-picker-to-your-swiftui-app) requests one current image representation. No read permission, asset enumeration or custom gallery is needed. A cancellable transfer and request identifier discard outdated iCloud downloads and decode results. ImageIO validates the type and decodes a capped upright preview. An import does not inherit live geometry. JPEG, HEIF/HEIC and PNG stills use the same P3-aware editing workflow. Only the original preserves HDR, original format and all metadata. Saving a rendered copy always produces an SDR JPEG.

### Performance investigation

The earlier 27.6 and 65.1 ms review medians and 459.0 and 608.6 MiB command peaks were historical Mac runs. To isolate the added work, separate unoptimized Mac processes ran the same 52 inputs through thumbnail decoding, corrections and creative assessment. The assessment columns exclude thumbnail decode. Peak RSS covers each whole process.

| Stage 6.5 probe | Median time | Candidate renders evaluated | Aesthetic score calls | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Decode only | 6.14 ms | 0 | 0 | 136.8 MiB |
| Corrections | 41.31 ms | 4 | 55 | 205.6 MiB |
| Corrections and creative choices | 90.58 ms | 186 | 133 | 194.9 MiB |

Creative choices add real renders, color grids, clipping and contrast tests, comparison against other candidates and up to two extra scores per picture. Median time inside aesthetic scoring rose from 4.79 to 13.46 ms per image in the probes. The two assessment-only peaks were close. The earlier large RSS increase could not be attributed to style analysis alone. Full commands additionally render previews, encode full-source JPEGs, decode exports and draw sheets. Input mix, allocator behavior, Vision, graphics resources and system load affect these peaks.

Stage 7 reuses accepted correction grids, compares colors directly by index and scopes temporary render resources to each candidate. It keeps the shared thread-safe editor context, disables intermediate caching, creates the live rendering context on demand and scopes full-source rendering to the explicit export. The editor still uses the 2048/1440/640/168 pixel limits for review, interaction, assessment and thumbnails. A single recent encoded asset replaces the previous one. A very large compressed import plus the full rendering graph can still create memory pressure.

Two interleaved pairs of already compiled, unoptimized `--edits` runs used identical files in identical order. Each entry gives median review time and peak RSS of the whole command, including export.

| Pair | Stage 6.5 snapshot | Stage 7 |
| --- | --- | --- |
| 1 | 64.8 ms · 339.4 MiB | 63.5 ms · 318.0 MiB |
| 2 | 65.0 ms · 443.9 MiB | 62.65 ms · 326.5 MiB |

All 52 primary decisions and ordered options matched. Timing differences are small and memory varied between runs. These observations do not establish an iPhone speedup or a guaranteed memory saving. Reproduce with the same private input list, compile once per version using the sources in Tools/analyze, and run each binary under `/usr/bin/time -l` with `--edits`. Keep output private.

Diagnostics report startup to session availability, request to submission, shot to encoded data, shot to review availability and save time including permissions and thumbnail work. These use monotonic uptime, excluding screen presentation. Live diagnostics also show camera rotation, thermal state raw value, Vision throughput and assessment cost. Debug Review details show the most recent rendered preview latency. Use Instruments for GPU memory, energy, dropped frames and end-to-end latency.

### Verification boundary

Xcode 27.3 passed all 159 tests on the iPhone 18 Pro and iPhone 17e simulators running iOS 27.2. The 23 new tests cover orientation, mirrored pixels, visible subjects and motion, focus scaling, Guide geometry, invalidation, framing and export, settings, imports and capture workflows with an injected writer. Simulator fixtures exercised portrait and both landscape directions, Guide, Coach, Review and adjustments. The signed iPhone Debug build passed codesign verification and the unsigned iPhone Release build succeeded. Original-aspect and portrait Guide replays each matched all 44 earlier decisions, cue sequences and endpoints.

No live device trial was performed. The simulators cannot establish actual EXIF delivery, native focus conversion, button routing, front sensor alignment, flash, Photos authorization and failure behavior, iCloud transfer reliability, older OS behavior or sustained performance. Use the [Stage 7 physical checklist](../README.md#stage-7-field-check) before treating those as verified.

## Stage 7.5 — Camera performance and responsiveness

### What was on the critical path

The clean Stage 7 control at `27a00a0` passed 159 tests. Its SwiftUI state initializer built the session and outputs on the main actor. Startup probed a rear wide camera separately from rear discovery, then looked up front hardware during rear installation. Sampling could begin when the session ran, before the layer showed a usable frame. These are candidates for startup cost. Only an iPhone trace can identify the dominant one.

Two waits are measurable without camera hardware. Quick Capture held the global busy flag and original through authorization, the entire Photos transaction and thumbnail creation. Review waited for an upright 2048-pixel decode even for an immediate retake. Every review requested a session stop, so an immediate retake could queue behind a blocking stop/start. The session graph was already reused. Stage 7 already ran creative assessment off the main actor after the initial decode.

### Startup, shooting and returning

[CameraView](../Framer/Views/CameraView.swift) creates one model per screen with deferred SwiftUI initialization. [CameraService](../Framer/Camera/CameraService.swift) prepares the session and outputs on its serial executor. The main actor attaches the preview once before activation. Revision checks reject old requests across authorization or rapid lifecycle changes. Rear discovery is cached, camera permission is requested only when undetermined, and optional front discovery follows the first preview refresh. Initial readiness is sampled as well as observed. A turn only changes connection properties when needed.

The shutter requires a running, [previewing layer](https://developer.apple.com/documentation/avfoundation/avcapturevideopreviewlayer/ispreviewing), valid frame, output readiness and a free slot. The timer, hardware buttons and touchscreen share this gate. A shot freezes flash, geometry, intent and save behavior. Its counter drives an immediate darkening for about 85 ms and the existing optional light haptic. The generation changes and optional evaluation is cancelled without awaiting Vision. The camera actor verifies readiness, applies the frozen transform, reads current controls and submits one request. [PhotoCapture](../Framer/Camera/PhotoCapture.swift) measures the processed callback and file representation separately. It waits for the terminal callback to catch late errors. Failure leaves the shutter recoverable.

Review suspends analysis immediately. At nominal temperature the running session can stay warm for three seconds for a quick retake. Longer reviews stop it. Inactivity, elevated temperature or a memory warning shortens this grace period. Backgrounding still clears temporary controls. Imports use the stopped-session path.

### Native capability decisions

The Debug Performance screen reports support and enabled state on the installed camera, along with maximum dimensions and prepared settings count. The decisions follow the installed iOS 27.3 SDK headers and Apple's [responsive camera guidance](https://developer.apple.com/videos/play/wwdc2023/10105/). A simulator cannot establish a hardware speed or quality tradeoff.

| Capability | Decision |
| --- | --- |
| Quality | Keep the photo preset, maximum supported dimensions and `.quality` on the output and each shot. Actual delivered dimensions depend on the camera. No lower-quality preference was introduced. |
| Zero shutter lag | Preserve AVFoundation's automatic behavior where supported. Read back the actual state after configuration. This concerns the instant sampled, distinct from the time until encoded bytes arrive. |
| Responsive capture | No opt-in. It enables overlapping hardware captures at additional memory cost. This implementation overlaps a Photos write with one hardware capture. |
| Fast capture prioritization | Leave off. It can lower quality during rapid shooting. |
| Deferred photo delivery | Leave off. Proxy delivery would require a different save and editing contract. Review, retry and add-only saving need the final encoded file. The existing constraints on delivered resolutions still apply. |
| [Prepared settings](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/setpreparedphotosettingsarray(_:completionhandler:)) | No speculative buffer reservation. Framer uses ordinary processed stills. Compare first and subsequent request timings and memory on real hardware before allocating resources in advance. |

### Ownership, recovery and progressive review

[CameraViewModel](../Framer/ViewModels/CameraViewModel.swift) gives each delivered capture a sequence number. Automatic writes run through a single FIFO on the main actor with actual work isolated in PhotoLibraryWriter. The head stays in the queue through the transaction and thumbnail. New hardware requests count against two slots including the current capture. A warning lowers admission to one slot for ten seconds. Serious or critical thermal state also limits admission to one. Existing files always finish or enter recovery. The limit counts photos. Encoded byte sizes vary.

- Quick releases the capture gate after delivery and skips the editor. Save and Review decodes alongside writing and allows Close while the original saves. Settings, switching cameras and opening another source wait for the queue to settle.
- A transaction changes the visible original's state only when its sequence matches. The state blocks duplicate originals and Save Both. Closing a saving review leaves the write owned by the queue. A detached failure stops admission and reopens the correct file after any active capture, outstanding writes and visible review. Failures wait in order. An older original retry cannot replace a newer thumbnail. Permission is requested only when undecided. Thumbnail failure after commit cannot trigger a second creation request. There is no disk spool or background delivery guarantee.
- Large captures use a 768-pixel initial ImageIO decode when the file's long side exceeds 1024 pixels. Smaller files need only one decode. Both the first image and the asynchronous 2048-pixel editing source use the original file's EXIF transform and centered frame. Frame eligibility comes from file dimensions so thumbnail rounding cannot change export choices. A shot keeps its editor and ID across the replacement. A failed upgrade retains the smaller image. A failed initial decode still permits saving the original.
- [PhotoEditor](../Framer/ViewModels/PhotoEditor.swift) runs the upgrade before recommendations to preserve the input used to evaluate creative styles. Manual adjustments wait for source preparation. Retake and original saving are independent. The 1440-pixel interactive source, 640-pixel assessment and 168-pixel thumbnail source remain separate. Requests check cancellation and identity. Only explicit exports render from the full file. A second decode costs additional work on longer reviews.

### Live work and memory

[FrameProcessor](../Framer/Camera/FrameSampler.swift) starts sampling after a visible preview refresh. Photo skips sampling. The dedicated serial frame queue retains user-initiated priority. A trial at utility priority produced a thread-priority warning in the simulator Vision test. Slower live assessment and optional style work use utility priority. The frame queue reuses face, objectness and horizon requests, updates the ROI, checks generation between requests and ignores failed results. Each image handler is local. Camera buffers stay inside the callback. Motion uses the visible luma plane. Only a due assessment gets an owned, upright snapshot capped at 640 pixels. The preview stays native.

The sample interval is at least 250 ms and increases with the smoothed frame cost, up to 500 ms. Fair thermal state uses at most 3 Hz. Saving, recent memory pressure and serious heat limit sampling to 2 Hz. Critical heat pauses it. The slower evaluator starts on demand, retains the measured cost and crop budget and spaces unpinned work by at least two seconds during serious heat or memory pressure. The pinned matcher, geometry, confirmation and thresholds are unchanged. A warning requests live cache release on the next frame and releases cached editor sources. A native request already executing can finish after cancellation.

### Instrumentation and measurement boundaries

[CameraPerformance](../Framer/Camera/CameraPerformance.swift) uses monotonic uptime and OSSignposter under the Framer subsystem, Points of Interest category. It emits named intervals and timing events with labels and milliseconds only. **… → Camera settings → Performance** in Debug shows the newest three timings per metric, median and nearest-rank p95 over the most recent 60. No images, shot IDs, file data or timing history persist in the app. The simulator flag `-FramerPerformance` opens this screen.

- Launch starts at FramerApp initialization. Use Instruments App Launch to include work before Swift app entry. Camera initialization includes preparation and binding. Discovery, permission prompt, configuration and blocking start have separate clocks. A display link after SwiftUI presentation estimates first UI, preview, shutter feedback and review visibility. Preview also requires layer activity. These are presentation proxies. External video is needed to check scan-out.
- Acceptance begins when the timer fires or the shutter action is accepted. Request time includes pre-shot controls. Delivery ends at the processed photo callback. File creation and total time to completed bytes are separate. Callback-to-review and acceptance-to-review end at the first review display tick. File creation, decoding, source upgrade, review recommendations, the nested creative pass, individual tiles and full export have their own timings.
- Photos transaction time excludes authorization, rendering and thumbnail work. Total save time includes them. Automatic writes can overlap a subsequent shot. Quick-to-next ends when the shutter enables again. Other modes include user dwell in review. Leave-review-to-shutter isolates restoration. Deactivation measures through stop. Foreground measures to visible preview and to enabled shutter separately. Permission sheets, interruptions and failures can skew samples. Time series can overlap and should not be added together.

### Matched local measurements

All times below are milliseconds. A slash separates median and p95. The simulator ran Debug on iPhone 18 Pro, iOS 27.2, Xcode 27.3. The Mac ran unoptimized offline binaries on the same ordered private inputs.

| Environment and measurement | Stage 7 | Stage 7.5 |
| --- | ---: | ---: |
| Simulator app entry to first UI refresh, 10 launches | 151.3 / 173.6 | 152.6 / 160.5 |
| Simulator delivered Quick file to release of app busy state, 20 trials | 153.8 / 154.2 | 2.1 / 2.2 |
| Simulator delivered JPEG to first review model, 20 trials | 65.3 / 76.9 | 19.0 / 23.6 |
| Mac large-input ImageIO decode and metadata, 40 samples per size | 72.0 / 80.8 | 60.7 / 67.0 |
| Mac original-aspect Vision, 44 inputs, median | 12.15 | 10.75 |
| Mac original-aspect planning, 44 inputs, median | 18.05 | 17.55 |
| Mac review assessment, three 52-input run medians | 67.5, 63.05, 63.55 | 64.2, 63.75, 63.75 |
| Mac full edit command peak RSS, MiB | 391.5, 608.4, 604.9 | 605.8, 606.7, 604.8 |
| iPhone launch, preview, shutter, callback, saving, recovery and heat | Unmeasured | Unmeasured |

Two isolated simulator builds used the same one-shot display link on root appearance. Launch order was control, current, current, control, with six process launches per block and the first of each block excluded. These launches use the generated scene and warm system caches. The UI medians are effectively unchanged. The capture harness generated a 4032 × 3024 JPEG with EXIF 6, injected a 150 ms suspended writer and polled busy and file state about every millisecond. It awaited the write before starting the separate review trial and excluded one warm-up. This isolates software gating and initial decode. It excludes AVFoundation, real Photos latency, display and the higher-resolution upgrade.

The Mac decode probe alternated 2048 and 768 caps four times per input from in-memory bytes. Ten of 52 files reached the larger cap. Across all 52 files the medians were 3.45 and 3.41 ms. The full editing commands include exports and comparison sheets. Their peaks varied substantially. There is no established editing speedup or memory saving. All 52 primary decisions and ordered choices matched. Original-aspect and centered portrait Guide each matched all 44 prior decisions, directions and endpoints, including 19 and 17 simulated ready outcomes respectively. Still replays cannot test tracking cadence in motion.

### Verification and outstanding work

The 159 existing tests and 13 [performance regression tests](../FramerTests/CameraPerformanceTests.swift) passed on iPhone 18 Pro and iPhone 17e simulators. The new cases cover delayed and failed writes, retries, ordering, 20-shot backpressure, pressure handling, all eight EXIF transforms, progressive replacement, cancellation, mode changes, request reuse, sampling and timing history. Signed device Debug passed signature verification and unsigned device Release built successfully. Debug simulator fixtures exercised the timing screen, Guide and Review.

Use the [physical benchmark](../README.md#stage-75-iphone-benchmark) and [Stage 7 checks](../README.md#stage-7-field-check) for real launch, low light, camera readiness, display timing, memory, heat, privacy indicator, sustained captures, PhotoKit and image quality. The photographer subsequently reported substantially better performance on a physical iPhone in Release. Numeric timing targets remain unverified.

## Stage 8 — Camera and editing interface

### One viewfinder

The original simulator screens showed the viewfinder changing height between Coach and Guide. The selected mode competed with the shutter, and the small test control made it difficult to judge the production layout. [CameraView](../Framer/Views/CameraView.swift) now keeps a single preview and the same space for controls in every mode. In landscape the shutter and mode names sit on the right. Buttons and swipes on the mode names change analysis policy. The preview retains its UIKit tap, hold and pinch recognizers. A change of ratio still goes through CameraGeometry and invalidates old observations before accepting a new frame. The controls avoid animating that geometry.

Photo normally puts zoom and EV below the image. Coach and Guide reserve that space for one cue. Their compact presets use the existing hardware scale and the current factor between stops. Presets scroll if necessary. A pinned view with detail low in the frame can move these controls to the top. The initial reference determines the edge so registration noise cannot make controls jump. The flip button balances the recent thumbnail around the shutter.

[FramerDesign](../Framer/Views/FramerDesign.swift) shares native type styles, 44-point targets, black surfaces, adaptive secondary text, a dark backing over photographs and the #C5F879 accent. An underline, selected traits, a checkmark or an explicit label accompanies important color changes. Short ease-out transitions respect Reduce Motion. The existing haptic preference covers mode and editing selections, neutral crossings, accepted capture and alignment. Compact shooting and editing controls scale to XXXL, with the review toolbar capped at XXL. Larger reading surfaces include scrollable settings, help and save options. VoiceOver offers center focus and a separate composition lock action when available.

The introduction uses a separate `camera.introduction.v1` flag. Reading it adds no permission or modal prerequisite. Dismissal, opening help or taking a shot retires it. Camera, Composition, Guidance and General share the original `camera.preferences.v1` schema, including the combined light and focus switch. Reset leaves dismissal intact. Debug retains the performance screen and timing overlays.

### Showing evidence

[CoachMessage](../Framer/Views/DiscoveryView.swift) accepts the existing filtered assessment and contextual recommendation. A missed subject, uncertainty or a generic promising verdict without explanatory evidence stays quiet. A measured action takes priority, followed by strong confirmation or a concrete observation beyond placement alone. Level guidance still requires stable motion and corroborating horizontal edges. Tapping a cue holds its explanation still while the camera continues. Large provisional boxes shrink to a center marker. Holding shows candidates and a lock restores the tracked extent. Yellow feedback follows the tapped focus point independently.

[GuideView](../Framer/Views/GuideView.swift) reads the existing phase, matched region and filtered direction. Search may invite another scan. A pinned photograph can be enlarged or skipped. Corners trace visible registration and a central arrow distinguishes pan from tilt. The zoom action still requires a tap. The two fresh matches, camera checks and advice gates are unchanged. Confirmation uses lime corners, a checked label and a shutter ring. The haptic re-arms when the session leaves its ready phase so repeated exposure settling alone cannot trigger it. No shutter path waits on these visual changes. Alignment can still fail around repeated textures, occlusion and lens changes.

### Progressive editing and saving

[PhotoReviewView](../Framer/Views/PhotoReviewView.swift) displays the first real preview before the editor prepares its larger source. The initial decode, delayed stop, thermal policy, Quick Capture queue and full-resolution export stay on the Stage 7.5 paths. Only the controls fade in. Review uses the same top actions across Looks, Adjust and Crop, with the workspace beside the photo in landscape. Holding or tapping Compare reveals the entire original with an explicit label. Returning to the edit or changing a recipe clears comparison. A temporary Preview needs Apply before export.

[LooksPanel](../Framer/Views/LooksPanel.swift) pins Original or As framed beside the entire ordered list of applicable treatments. All looks groups corrective and creative options and shows each full thumbnail. Only a real recommendation gets a star. A utility task per visible tile shares the current shot’s 168-pixel source. A serial worker reuses up to ten small renders keyed by shot and recipe. Changing the shot or clearing caches drops them. The independent 1440-pixel renderer still checks cancellation, shot ID and recipe before publishing. Selection and temporary previews preserve absolute overrides including zero. An empty result leaves manual editing available.

[AdjustmentRuler](../Framer/Views/AdjustmentRuler.swift) draws visible ticks around a fixed index. Dragging the scale left increases the value by the control’s existing step. Buttons and adjustable actions move a single step. A neutral marker and haptic indicate zero, or 100% for look strength. Double-tapping resets that control. Each drag brackets one history operation, including cancellation or disappearance. Each group remembers its selected control. The active name also opens a menu so the last control never depends on a clipped text strip. Crop places a thirds grid over the actual rendered image.

SavePresentation combines original state, chosen frame and edits. An unedited full original has a direct save or retry. When a new copy is possible, the action sheet describes the SDR JPEG, loss of an unsaved source on copy-only save and separate assets for Both. Existing and saved sources offer only export. A pending original cannot be submitted again. A failed write or leaving with edits asks before discarding. A successful writer return advances the feedback counter, announces the outcome and briefly marks the recent thumbnail. The sequence check still protects a newer thumbnail from an older retry.

### Verification and limits

The pre-edit Stage 7.5 checkout passed 172 tests. Xcode 27.3 ran **185 tests with zero failures on each** of iPhone 18 Pro and iPhone 17e, iOS 27.2. Twelve [interface tests](../FramerTests/InterfaceTests.swift) cover gesture thresholds, preference compatibility, navigation, ruler behavior and accessibility values, preview cancellation, tile reuse, saving, discard protection and Coach evidence. An additional delayed-write test checks feedback through failure and retry. Signed generic device Debug passed signature verification. Unsigned generic device Release built for the existing iOS 17 target.

The same ordered local inputs produced the following matches against Stage 7.5. Each JPEG was compared byte for byte.

| Replay | Inputs | Result | Identical JPEGs |
| --- | ---: | --- | ---: |
| Guide, original aspect | 44 | Same decisions, sequences and endpoints, 19 ready | 44 |
| Guide, portrait start | 44 | Same decisions, sequences and endpoints, 17 ready | 44 |
| Creative review | 52 | Same primary decisions and ordered options | 52 sheets and 5 exports |

Eight pre-edit simulator captures and their matching launches form four comparison sheets. Ten additional sheets cover the camera, Coach, Guide, settings, Looks, manual controls, saving, larger text, compact devices and all ratios in portrait and landscape. The local files stay in ignored `.build/stage8/{before,after,comparisons}`. Rendered checks led to fixes for overlapping expanded thumbnails, the full-frame comparison indicator, adjustment labels and clearance around Guide corners. The [Debug scenes](../README.md#static-images) supply simulated hardware and evidence for specific layouts. Simulated alignment runs on a copy of the session. The camera never receives a synthetic readiness event.

These tests establish layout and deterministic behavior on the fixtures. A new physical Release run is still needed for camera and PhotoKit timing, one-handed use, VoiceOver, tactile feedback, live subject and lens changes, memory, heat and sustained responsiveness. Follow the [Stage 8 field check](../README.md#stage-8-field-check).

## Stage 8.1 — Interface simplification

### Review first

[PhotoReviewView](../Framer/Views/PhotoReviewView.swift) opens on the captured frame with Retake or Close, a menu and any applicable Save action at the top. Looks and Edit stay in place while assessment runs. A recommendation can fill the space between them with a starred thumbnail. Tapping it temporarily previews the recipe. Cancel and Apply take the place of the other editing controls. The menu holds details, the expanded gallery, comparison, recommended preview and reset when applicable. Undo and Redo appear only when available.

The portrait controls below the initial preview use 88 points at default text size. The previous panel with suggestions used 234. In both simulator captures the upright sailboat grew from about 92% to 100% of the screen width, without changing the crop. A wide photo in portrait already used the full width. In landscape the initial controls take a 106-point side column, expanding for the selected tool.

As in the viewfinder, a tap recognizer waits for the hold recognizer to fail. A 250 ms hold shows the full original until release or cancellation. A tap hides or restores the controls without losing the tool, recipe or temporary preview. The separate Compare action stays on the original until Show edit or a recipe change. The photograph also exposes accessibility actions. The existing compact type limits, reduced motion transitions, haptic preference and adjustable rulers still apply.

### Choosing an edit

A trial row of all 14 adjustments showed four full labels and part of Black Point on both phones. Reaching Color or Crop required scrolling. The selected [toolbar](../Framer/Views/AdjustmentRuler.swift) starts with three labeled groups. Choosing a group replaces that row with its four or five controls and one ruler. Each group remembers its last control. This trades an extra tap for some edits against seeing all three groups without a swipe.

| From a new Review | Interaction before adjusting |
| --- | --- |
| Try the starred recommendation | Tap Preview |
| Select an available look | Tap Looks and a thumbnail |
| Exposure, Warmth or Straighten | Tap Edit then Light, Color or Crop |
| Other values, including individual crop edges | Choose the group and tap one more icon |

[LooksPanel](../Framer/Views/LooksPanel.swift) keeps Original or As framed beside a horizontal strip, fits whole tiles to the available width and shows strength only for a selected style. All looks still separates measured fixes from creative suggestions. Both surfaces use the same on-device thumbnails, full preview renderer, parameter history and absolute overrides, including explicit zero. Each continuous adjustment remains one undo step. Clearing a recipe leaves the camera frame intact.

### Saving

| State | Action |
| --- | --- |
| Unsaved full original, no changes | Save Original immediately, or Retry Original after failure |
| Unsaved or failed source with a chosen frame or edit | Save Both, Save Framed or Save Edited as applicable, and Save Original |
| Saved or imported source | Save the framed or edited copy directly when there is one |
| Original write in progress | Show progress and prevent another submission |

The native confirmation dialog leads with the consequence of choosing the copy alone. A scrollable system sheet shares the same actions in landscape and at accessibility text sizes, where a compact dialog could cut off the warning. Copies are separate SDR JPEGs with selected metadata. Only the original preserves all original data, including any HDR. A temporary preview must be applied before export. A failed original or unsaved edits still require confirmation to discard. Leaving an unedited shot with Retake remains immediate.

### Shooting

The ratio and available flash stay visible. The options menu contains the grid and timer. An active timer returns to the toolbar. Coach gives priority to a single action, strong confirmation or measured observation. A focus tap, camera suggestion or manual EV adjustment suppresses the provisional subject marker. Selection, a deliberate lock and diagnostics have their own indicators. The info button still explains the cue. Guide shows the intent on discovery and in the enlarged reference. Movement uses the measured arrow with a single instruction. Readiness keeps the text, corners, shutter ring and haptic. The scoring, planning, registration, capture quality, concurrency, preview and export algorithms are unchanged.

### Visual verification

The private directory `.build/stage81/comparisons` contains 15 sheets. Sheets 01–10 pair 18 original Stage 8 launches with the same arguments after editing. In sheet 03 the earlier Looks fixture opened the entire gallery. The same argument now opens the filmstrip. Sheet 15 shows the retained gallery. Sheets 11–15 include the contextual tools, comparison, immersive view, large text and the two toolbar designs. See the [Debug simulator arguments](../README.md#static-images). These are local images and synthetic camera states. The complete set is also available locally in `.build/stage81/Stage-8.1-comparisons.pdf`.

### Tests and limits

The Stage 8 baseline passed 185 tests before changes. Xcode 27.3 ran **187 tests with zero failures on each** iPhone 17e and iPhone 18 Pro simulator on iOS 27.2. The [interface tests](../FramerTests/InterfaceTests.swift) now exercise the paths back through immersion, comparison and tools, along with 20 combinations of original state, frame and edits. Signed generic iPhone Debug passed signature verification. Unsigned device Release built for the existing iOS 17 deployment target.

A private XCUITest copy passed 12 journeys on iPhone 17e. They included immediate original save, look selection and strength, exposure with Save Both, crop and save, a style with a manual override and comparison, undo and reset, retake, and Guide through capture. The remaining checks covered temporary previews, reopening and directly saving a copy, framed saving at the largest text size and timer controls. Four targeted checks on iPhone 18 Pro covered the edited-save warning, discarding edits and framed saves in landscape and at the largest text size.

The harness used a separate bundle identifier, synthetic still delivery, a simulated pan with two alignment observations, real review and export code, and in-memory resources in place of Photos authorization and writes. These changes were confined to ignored test copies. Live guidance, shutter timing, real Photos assets, failure recovery under device pressure, VoiceOver and haptics still require the [iPhone field check](../README.md#stage-81-field-check).

## Stage 8.5 — Precision zoom and product identity

### From a gesture to a photograph

[ZoomSelector](../Framer/Views/ZoomSelector.swift) shares the existing row with exposure compensation. A tap chooses a preset. A 0.26 second hold opens the wheel at the current value. A horizontal drag begins immediately. One touch surface remains in place during expansion. It measures travel in window coordinates so resizing the view cannot move the scale under a stationary finger. A stationary hold sends no zoom request. Pinching the viewfinder closes the dial and uses the same model. Focus, subject selection, exposure and mode swipes retain their own gesture areas.

The curved ruler occupies 86 points, reduced to 56 when floating over a compact landscape viewfinder. Only the original row reserves layout space. The pinned reference determines which edge to use. The movement cue, reference and shutter remain separate. A tap outside or 1.35 seconds of inactivity closes the dial without changing zoom. VoiceOver exposes the value and adjustable actions on presets and the dial, moves to the next displayed tenth in either direction, and keeps the dial open until dismissal. Reduce Motion skips the scale animation.

[ZoomScale](../Framer/Camera/CameraControls.swift) keeps camera state, presets, Guide targets and pre-shot readings in AVFoundation units. The conversion is `displayed = hardware × multiplier`. The inverse divides by the same multiplier. Both paths clamp in hardware units. On iOS 18 and later the camera supplies `displayVideoZoomFactorMultiplier`. The fallback uses the reciprocal of the wide camera’s position among the constituent zoom factors, or 1 without a usable reference. For example, with a multiplier of 0.5 the displayed 1.7× corresponds to hardware 3.4. The available range comes from the active front or rear camera. A fixed range hides the selector.

[ZoomDial](../Framer/Camera/PrecisionZoom.swift) multiplies the starting factor by `2^(-dx / 132)`. Each 132 points to the left doubles zoom. The ruler uses the inverse log scale. Each movement updates the anchor even at a limit so reversing responds immediately. Ticks and labels represent the visible range only. There is no snapping. Dots identify in-range constituent positions from the base factor and virtual-device switchovers. A secondary native-resolution crop can be a preset without being a lens position. AVFoundation still decides which lens to use. A selection haptic on crossing a lens mark respects the existing preference and re-arms after moving more than 10 points away.

[CameraViewModel](../Framer/ViewModels/CameraViewModel.swift) runs one worker per burst. It retains one in-flight command and replaces the pending value with the newest one. It waits about 16 ms between iterations. Scrubbing updates the readout immediately. A preset follows actual ramp progress. Camera Control supersedes pending software input. Constituent changes refresh capabilities while retaining newer input. Revisions, cancellation and the camera side protect against stale completions after a flip or stop.

[CameraService](../Framer/Camera/CameraService.swift) writes on the existing serial executor. It skips an unchanged, stationary factor and rechecks live limits under the configuration lock. Progress reads require no lock or session rebuild. After 140 ms at rest the model refreshes controls and resumes eligible analysis. Zoom invalidates alignment and pending analysis while preserving the Guide reference. Full readiness still requires two fresh registration matches and the existing camera checks.

Once normal shutter checks pass, the model freezes geometry, intent and the latest direct zoom request, then cancels further writes. On the camera executor, capture applies the last pending scrub or stops a preset ramp at the reached factor. It records the actual controls and submits the still without suspending between these operations. The 140 ms delay only gates analysis. Quality priority, maximum dimensions, original encoded bytes, bounded saves and progressive Review are unchanged.

### Identity and interface

Three original vectors were compared on light and dark backgrounds at large size and at 72, 44 and 28 pixels. Composition’s nested frames became crowded at the smallest size. Perspective kept a clear silhouette but conveyed less about photography. Viewfinder kept the frame recognizable. In the final design the offset focal point takes the place of the upper-right corner, leaving space around it at 28 pixels.

[Framer.svg](../Framer/Assets.xcassets/FramerMark.imageset/Framer.svg) is the editable source. [RenderIcon.swift](../Tools/RenderIcon.swift) uses AppKit to write three opaque 1024-pixel sRGB PNGs into AppIcon. Edit the SVG and run `xcrun swift Tools/RenderIcon.swift` from the root. Keep the two source colors in sync with the renderer when changing the palette. The default uses lime on near-black, the dark variant deepens the background and the monochrome variant supports system tinting. App.xcconfig selects AppIcon and the dark interface with the existing generated launch screen. Launch adds no waiting, logo sequence, analysis or network work.

[FramerDesign](../Framer/Views/FramerDesign.swift) supplies the lime indicator, neutral text, overlays, type, panel spacing and motion. The camera, Coach and Guide keep one primary message. The audit kept the existing overlay geometry, Review actions, Looks strip and manual rulers. Updated copy covers the first tip, control help, permissions, interruption, missing preview and empty Looks. Recommendation evidence and thresholds are unchanged. **Camera settings → About Framer** pairs the mark with the bundle version and build, purpose and privacy information. The mark stays off the viewfinder and exported photos.

### Verification and limits

Xcode 27.3 ran the previous 187 tests on the iPhone 18 Pro simulator before editing. The final suite passed 199 tests on each iPhone 18 Pro and iPhone 17e simulator running iOS 27.2. The signed device Debug build passed strict code-signature verification. The unsigned device Release build succeeded with iOS 17 as the deployment target. Its compiled asset catalog includes the default, dark and tinted icons and FramerMark. The version and build shown in About matched the built bundle.

- [PrecisionZoomTests](../FramerTests/PrecisionZoomTests.swift) adds 11 cases for display conversion, lens and crop presets, front and fixed ranges, mapping, limits, boundary feedback, accessibility, taps, a 1,000-input burst, camera changes and shutter state. [GuideTests](../FramerTests/GuideTests.swift) adds a pin across a lens boundary, overshoot, loss and fresh registration.
- Seven additional XCUITest journeys passed on the larger simulator in a temporary local test project. They exercised taps, stationary holds, dragging, retained values, dismissal, pinch, exposure, mode changes, both landscape Guide layouts and the simulator shutter opening the file picker. The app project retains its usual test target.
- Local sheets cover both phones, presets, the expanded dial, 1.2×, 1.7×, 2.4×, 3.8×, both simulated limits, Coach, pinned and ready Guide, a large type setting, both landscape directions, the installed Home Screen icon, first use, settings and About. The Debug scenes use a static picture and a synthetic 0.5×–8× scale. Readiness fixtures affect presentation only.

No physical camera run was performed. The [Stage 8.5 field procedure](../README.md#stage-85-field-check) covers actual zoom response, lens handoffs, shutter timing, captured framing, Guide reacquisition, haptics, VoiceOver and app appearance. The simulator observations cannot establish those device results.

## Stage 9 — Personalized photography intelligence

Personalization starts off. [Camera settings](../Framer/Views/CameraSettings.swift) provides the switch, an optional summary and a confirmed erase action. Coach, capture advice, optical controls, capture priority, evaluation budgets and the renderer use their existing inputs. The two places that consult taste are Guide discovery before confirmation and Looks after creative validation.

### Evidence and uncertainty

[PhotographyProfile](../Framer/Personalization/PhotographyProfile.swift) holds separate weighted statistics for framing and edits. Each dimension has effective mass W, sum S and sum of squares Q. On an eligible decision multiply all three statistics in that domain by 0.94. For each observed value x with weight w then add w, wx and wx² respectively. This gives old evidence a half-life of about 11 relevant decisions. Time away from the app does not change taste.

For a direction or a look to influence ranking, require W ≥ 3.5 and |S/W| ≥ 0.60. The signed influence is S/(W+4), equivalent to adding four neutral votes. Otherwise it is zero. Conflict reduces the mean and can return a dimension to silence. The weight limit from repeated unit votes is about 16.67. The threshold takes four consistent full-weight decisions, six aligned saves or seven consistently first-listed choices. Each domain accepts at most one update per 90 seconds. This intentionally discards some independent decisions made close together.

- **Guide** uses +1 for the full observed frame and −1 for a crop spanning at most 80% of each axis. Both must have survived planning. The original target must be ready at shutter acceptance and explicitly saved in Review without further cropping. The weight is 0.75. A promoted target earns no framing vote. This is weak evidence about following a wider or closer view relative to the observed scene. A photographer may simply have liked that particular picture.
- **Creative direction** records 1 for the saved creative look and 0 for other available creative options only when there were alternatives. These zeros count opportunities, without inferring a preference for opposite colors or tone. Availability does not establish that every tile was seen. The first or starred selection receives weight 0.65 instead of 1. At least one nonzero treatment control must remain effective at 15% intensity or above.
- **Intensity** uses the actual saved fraction for that look. Require W ≥ 3.5, a mean from 0.15 to 0.92 and a standard deviation no greater than 0.12, computed from Q/W − (S/W)². The optional action rounds the mean to whole percent and uses the existing undoable intensity adjustment. Thumbnails, initial Original or As framed selection and the default 100% remain unchanged.
- **Manual choices** use the sign of at least four points of contrast, warmth, saturation or vibrance. An override is compared with the treatment at saved strength, including explicit zero. Manual-only choices and adjustments made with each creative look have separate statistics. Corrections, exposure, highlights, shadows, black point, tint and crop are excluded from preference inference. Scene rescue is too ambiguous to generalize. No association with a person, lighting condition, subject category or location is inferred.
- **Unsupported dimensions** include global preferences for symmetry, repetition, alignment, negative space, position and isolation. Existing structural evidence can validate an idea but does not show which feature led someone to keep it. Changes in brightness, color temperature of the light, clipping and shadow detail remain scene evidence. No new image analysis is performed.

### Decision boundaries and storage

[CameraViewModel](../Framer/ViewModels/CameraViewModel.swift) freezes the eligible target ID and consent generation at pinning, carries only a generation and span into the captured file when ready and clears this signal for automatic workflows. [PhotoEditor](../Framer/ViewModels/PhotoEditor.swift) checks the exact committed recipe against the requested save. Save Both counts as one decision. Only successful explicit writes from the same review and generation reach learning. A failed attempt can succeed later. The automatic writer never sends events. A separate deliberate edit of an already saved or imported source can count.

Opening, scrolling, previewing, canceling, temporary adjustments, ignoring advice, losing alignment, skipping, retaking, permission failures, interruptions and backgrounding supply no votes. Choosing only the original teaches no edit preference. The model cannot reliably distinguish a rejection from deciding to leave a photo alone.

[Personalization](../Framer/ViewModels/Personalization.swift) uses a separate UserDefaults consent key. It reads asynchronously only after opt-in. Before loading completes, ranking uses the baseline. A utility task chain orders reload, update and deletion on a storage actor. A generation change immediately returns the UI to baseline, excludes old save completions and invalidates queued submissions. Reset turns off consent and queues deletion after any ongoing write. Turning off alone retains the existing profile. Disk errors are surfaced in Settings.

The only profile file is Application Support/LocalPreferences/photography.json. The directory is excluded from backup. Atomic writes use complete file protection. Version 1 contains a fixed vocabulary of numerical aggregates and the last accepted time for each domain. There was no earlier preference file to migrate. Missing, oversized, malformed, invalid and unsupported records fall back to neutral. A subsequent eligible save writes a fresh v1 record. No per-picture history, recipe, face data, location, image, embedding or photo identifier is written. No added permissions or remote services.

After a successful save, process-random hashes sample at most 64 encoded bytes plus length for each source and output. A memory-only set suppresses reopened source and copy duplicates while the store lives. This can miss re-encoded copies, and a collision can suppress an independent vote. It cannot identify a reopened file across launches. Reset clears the set. Two burst timestamps persist across launches. Camera delivery and shutter acceptance never await profile work.

### Bounded selection

[PersonalizedRanking](../Framer/Personalization/PersonalizedRanking.swift) inspects only the existing shortlist. SceneMetrics, StructuralAnalysis, RegionalAnalysis, Techniques, GuidePlanner and Vision retain their own quality and relationship checks. Guide can move the first preferred opposite span ahead of the winner only when the raw priority gap is less than 0.035 times absolute influence. A promotion leaves the next confirmed discovery to baseline. Candidate scores, skip filtering, the 36-plan and four-crop maxima, two confirmations, target registration and camera controls stay unchanged. A pinned reference never enters reranking.

StyleAdvisor exposes the merits of validated, distinct creative options. The bonus is 0.065 times the look influence plus 0.018 per matching signed manual influence for recipe components of at least three points. Opposing directions reduce the bonus. Repeatedly undoing a component of that specific look also subtracts up to 0.016 times its paired influence. Clamp the total to 0…0.07. Stable sorting uses merit plus bonus only in creative slots. A creative star can transfer only if one already existed and the new winner independently cleared the original 0.69 merit threshold. Technical fixes and all applicable alternatives remain available. Suitability, skin and tonal checks, Guide and color protection, deliberate exposure and manual overrides stay upstream or under manual control.

### Matched local evaluation

Run `Tools/analyze --personalize` with explicit local paths. [The study](../Tools/PersonalizationStudy.swift) shares each image's validated candidates across profiles and checks that every candidate ID and edit goal remains available. The 52 verified local inputs produced 104 private sheets for two synthetic profiles. Each uses 12 spaced decisions. Wide-Film favors a wider frame, Film, added warmth and reduced contrast. Close-Cinematic favors a closer frame, Cinematic, cooler edits and higher contrast. These are deterministic sensitivity checks. No human preference or usability result follows from them.

| Profile | Guide changed / preserved | Looks order changed / preserved | First creative look changed | Star changed | Mean first creative merit |
| --- | --- | --- | --- | --- | --- |
| Neutral, one decision or alternating directions, each | 0 / 52 | 0 / 52 | 0 | 0 | 0.70481 |
| Wide-Film | 0 / 52 | 2 / 50 | 1 | 0 | 0.70372 |
| Close-Cinematic | 0 / 52 | 1 / 51 | 0 | 0 | 0.70481 |

All runs retained 22 Guide offers across ten distinct ideas, mean priority 0.86907. Five scenes offered both spans and none crossed the near-tie threshold. A controlled regression exercises an actual switch. The 46 strips with creative choices retained six distinct first looks. Baseline recorded 20 Guide rejection entries and 94 rejected edits, including weak, unsafe and redundant candidates. None re-entered selection. A separate replay matched all 44 prior Guide decisions, cue sequences and endpoints and all 52 primary edit decisions and ordered option lists.

Visual inspection of sheet 23 found Film lighter and gentler on the colored shelves than Moody. The room can look flatter, so the Balanced light fix correctly retained the star. On 36 the quieter Film option overtook Vibrant below Moody and lost some of the blue sky's separation from the lit tower. On 14 Cinematic moved above Moody in third place. Their lightning previews looked similar at this scale. The unchanged monochrome first option loses the purple sky. On 2 the close street view still cuts environmental context. Taste cannot restore an option that failed planning. There is no basis here to increase the bounds.

For matched timing, compile once and run `/usr/bin/time -l .build/analyze` with the same explicit files using `--baseline-cost`, `--profile-cost`, then the reverse order. These runs omit sheets. Median combined ranking times were 2.17 and 2.21 microseconds neutral versus 20.38 and 21.33 microseconds with Wide-Film. Peak RSS of the full commands was 650.61 and 651.67 MiB versus 653.06 and 652.33 MiB, a mean difference of about 1.55 MiB including Vision, rendering and allocator variation. The synthetic profiles encoded to 514 and 525 bytes before the version wrapper. These measurements do not isolate heap allocations or establish device latency.

### Verification

Xcode 27.3 ran 199 baseline tests on iPhone 18 Pro and 218 final tests on each iPhone 18 Pro and iPhone 17e simulator, iOS 27.2. The signed device Debug build passed strict codesign verification. Unsigned device Release succeeded. The 19 new tests cover evidence gating, consistency, recency, intensity and overrides, quality limits and availability, Guide confirmation, bounded cost, transaction failures, retry, duplicate callbacks, stale consent, reset, persistence and corruption. An isolated iPhone 17e XCUITest exercised opt-in, the neutral summary, pause, resume, confirmed erasure and relaunch. No physical device run. Use the [multi-session iPhone procedure](../README.md#stage-9-field-check) for the remaining checks.
