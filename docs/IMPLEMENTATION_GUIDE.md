# How Framer works

Follow one tap through the capture path, then follow one frame through the coaching path. They share a camera but have different latency, quality and ownership requirements. The [README](../README.md) covers setup, commands and the device checklist.

## Stage 1 — Capture

### A session is a graph

[CameraService](../Framer/Camera/CameraService.swift) owns the input and outputs. An `AVCaptureDevice` represents the rear wide-angle hardware. An `AVCaptureDeviceInput` connects it to an `AVCaptureSession`. The session negotiates a format and moves media through connections to the preview and outputs.

`configure()` selects the photo preset, checks that each component can be added, and installs it between `beginConfiguration()` and `commitConfiguration()`. The deferred cleanup removes partial inputs and outputs on failure. The service configures once and reuses the session across stops.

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

`ReviewPhoto.save()` asks Photos for add-only access, then hands the original encoded bytes to a creation request. Retake releases the in-memory review. A failed save keeps it available. The coaching pipeline never analyzes that capture.

### Sampling and backpressure

[FrameSampler](../Framer/Camera/FrameSampler.swift) accepts the first finite presentation timestamp, then requires a gap of at least `1 / framesPerSecond` seconds. A backward timestamp starts a new sequence. At the default 4 Hz, the timestamps `[0, 0.10, 0.25, 0.26, 0.50]` produce `[accept, skip, accept, skip, accept]`. Adjust the rate in the processor initializer for experiments.

The sampler limits *starts*. The serial delegate and synchronous Vision calls limit *concurrency*. If a request takes longer than the interval, `alwaysDiscardsLateVideoFrames` lets old frames fall away. A slow pass can reduce throughput. No task is queued per frame. The viewfinder keeps its independent preview path. A newest-only `AsyncStream` also bounds completed results waiting for SwiftUI.

A generation number changes when the viewport, camera status or coaching state changes. An old result cannot overwrite the new view. Results more than a second old on delivery are ignored. A 1.25-second absence of updates clears the display and filter history.

### Verification boundary

Stage 1 built and passed two sampler tests before Vision was added. Later tests exercised ImageIO orientation and original-byte preservation. The session graph, permissions, device focus and exposure, delivered still resolution, Photos changes and interruption recovery need a physical iPhone.

## Stage 2 — Measurements and coaching

### From pixels to observations

[VisionAnalyzer](../Framer/Vision/VisionAnalyzer.swift) uses one `VNImageRequestHandler` per sample. For example, a 1920 × 1440 rear buffer becomes a 1440 × 1920 upright coordinate space through `.right`. This is orientation metadata for Vision. Framer does not rotate or copy the live pixels. Static input is already upright after ImageIO applies EXIF, so it uses `.up`.

The analyzer performs three independent requests on the handler. Separate calls allow a partial result if a request is unsupported. All three failing clears guidance. The handler and request objects stay on the frame queue.

1. `VNGenerateObjectnessBasedSaliencyImageRequest` estimates a heat map of object-like content. Its salient rectangles can suggest multiple foreground candidates. A rectangle carries no category, depth, identity or guarantee that the photographer intended it as the subject.
2. `VNDetectFaceRectanglesRequest` supplies face boxes without recognizing identities. Faces and salient regions retain their source and confidence.
3. `VNDetectHorizonRequest` receives the visible image rectangle as its region of interest. It can return an angle or no estimate. A horizon may be absent even in a level image.

[SceneObservation](../Framer/Models/SceneObservation.swift) contains upright dimensions, value-type subject records, an optional horizon, elapsed request time, and failed request names. No heat map or image escapes the live callback.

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

[CompositionOverlay](../Framer/Views/CompositionOverlay.swift) multiplies those normalized coordinates by the same view’s width and height. The still-image overlay is attached directly to the fitted image so letterboxing stays outside the measurement area. The live view can crop the edges of the sensor image. Review shows the full photo.

### Selecting a subject and scoring thirds

[CompositionAnalyzer](../Framer/Composition/CompositionAnalyzer.swift) filters out weak faces below 0.55 confidence and salient regions below 0.35. Visible area must cover 0.2% through 85% of the preview. At least 35% of the original box must remain visible. These are initial heuristics. The remaining candidates are sorted with faces first, then by visible area times confidence within a kind. The first is provisional. The other boxes remain available. Overlapping face and saliency regions can describe the same person.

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

The complete suite passed 18 tests on the simulator. Tests include a flat pixel buffer, a real Vision pass on the generated sailboat, EXIF orientation, crop geometry, threshold boundaries, priorities and temporal behavior. During development an attention-based fallback returned the same region for blank and unrelated inputs on this simulator. It was removed. The retained objectness request found the boat on macOS and returned no region on this simulator. Empty observations are valid and produce no invented overlay.

Diagnostics use monotonic uptime around the synchronous Vision requests and elapsed time across up to nine successful completion timestamps. For example, five completions spanning one second imply four intervals per second. Static input shows a single latency. These measurements exclude display latency and are not a camera frame-rate benchmark.

The unsigned Release build checks device compilation only. Validate real detections, overlay registration, rotation direction, throughput, battery and thermal costs using the README checklist. The coordinate model assumes matching optics and a centered aspect-fill crop. Hardware-specific stabilization or field-of-view differences deserve calibration. Future refinements within these stages include tuning evidence thresholds on diverse local images, improving primary-subject continuity in groups and measuring how sampling cadence affects heat on older phones.
