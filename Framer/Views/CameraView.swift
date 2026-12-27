import SwiftUI
import UniformTypeIdentifiers

struct CameraView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model = CameraViewModel()
    @State private var focusPoint: CGPoint?
    @State private var importing = false

    var body: some View {
        ZStack {
            Color(white: 0.045).ignoresSafeArea()
            if let photo = model.photo {
                PhotoReviewView(photo: photo, busy: model.busy, retake: model.retake, save: model.save)
            } else {
                VStack(spacing: 0) {
                    toolbar
                    GeometryReader { proxy in
                        ZStack {
                            #if DEBUG
                            if let test = model.testImage {
                                Image(decorative: test.image, scale: 1)
                                    .resizable().scaledToFit()
                                    .overlay { overlays }
                                    .accessibilityLabel("Static test image")
                            } else {
                                viewfinder
                            }
                            #else
                            viewfinder
                            #endif
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .onChange(of: proxy.size, initial: true) { _, size in model.viewport = size }
                    }
                    guidance
                    controls
                }
            }
        }
        .task { await model.observe() }
        .task { await model.observeAnalysis() }
        #if DEBUG
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do { model.loadImage(try result.get()) }
            catch { model.message = error.localizedDescription }
        }
        #if targetEnvironment(simulator)
        .task {
            if !model.testing { model.loadImage(nil) }
        }
        #endif
        #endif
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.update(active: phase == .active)
        }
        .onDisappear { model.update(active: false) }
        .alert("Framer", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Image(systemName: "viewfinder").foregroundStyle(Color.signal)
            Text(model.testing ? "TEST IMAGE" : "FRAMER").font(.caption.bold()).tracking(2)
            Spacer()
            if let level = model.level {
                Label(String(format: "%.1f°", abs(level)), systemImage: abs(level) <= 1
                      ? "equal" : level > 0 ? "arrow.clockwise" : "arrow.counterclockwise")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(abs(level) <= 1 ? Color.signal : .white)
                    .accessibilityLabel(abs(level) <= 1 ? "Scene level" : "Horizon correction")
            }
            icon("grid", "Thirds grid", model.grid) { model.grid.toggle() }
            Menu {
                Toggle("Diagnostics", isOn: $model.diagnostics)
                #if DEBUG
                Button("Open test image…", systemImage: "photo") { importing = true }
                Button("Sample scene", systemImage: "sailboat") { model.loadImage(nil) }
                if model.testing {
                    Button("Return to camera", systemImage: "camera", action: model.returnToCamera)
                }
                #endif
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Viewfinder options")
            .disabled(model.busy)
            .tint(.white)
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(minHeight: 50)
    }

    private func icon(_ symbol: String, _ label: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }
        .foregroundStyle(on ? Color.signal : .white.opacity(0.65))
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
    }

    private var overlays: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if model.grid { ThirdsGrid() }
            if let composition = model.composition {
                CompositionOverlay(composition: composition, boxes: model.showBoxes)
            }
            if model.diagnostics && model.coaching { DiagnosticsView(model: model).padding(10) }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            CameraPreviewView(preview: model.preview).opacity(model.status == .running ? 1 : 0)
            switch model.status {
            case .stopped: ProgressView()
            case .interrupted: Text("Camera interrupted · Waiting to resume")
            case .denied:
                ContentUnavailableView {
                    Label("Camera access needed", systemImage: "camera")
                } description: { Text("Allow camera access in Settings to use the viewfinder.") }
                actions: { Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) } }
            case .failed(let text):
                ContentUnavailableView {
                    Label("Camera unavailable", systemImage: "camera")
                } description: { Text(text) }
                actions: { Button("Try again") { model.update(active: true) } }
            case .running:
                overlays
                if let focusPoint {
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.signal, lineWidth: 1.5)
                        .frame(width: 62, height: 62).position(focusPoint)
                }
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { point in
            guard model.status == .running else { return }
            focusPoint = point
            model.focus(at: point)
        }
        .task(id: focusPoint) {
            guard focusPoint != nil else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            focusPoint = nil
        }
    }

    private var guidance: some View {
        Group {
            if let advice = model.advice {
                Text(advice.text).foregroundStyle(Color.signal)
            } else if model.analysisFailed {
                Text("Analysis unavailable").foregroundStyle(.secondary)
            } else if model.testing {
                Text(model.coaching ? "No clear composition cue" : "Coaching off")
                    .foregroundStyle(.secondary)
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
    }

    private var controls: some View {
        HStack {
            icon("lightbulb", "Coaching", model.coaching) { model.coaching.toggle() }
            Spacer()
            #if DEBUG
            if model.testing {
                Button("Open image", systemImage: "photo", action: { importing = true })
                    .font(.subheadline.bold())
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(model.busy)
                    .frame(height: 72)
            } else { shutter }
            #else
            shutter
            #endif
            Spacer()
            icon("rectangle.dashed", "Subject boxes", model.showBoxes) { model.showBoxes.toggle() }
                .disabled(!model.coaching)
        }
        .font(.title3)
        .padding(.horizontal, 32)
        .padding(.bottom, 16)
    }

    private var shutter: some View {
        Button(action: model.capture) {
            ZStack {
                Circle().stroke(.white, lineWidth: 3)
                if model.busy { ProgressView() }
                else { Circle().fill(.white).padding(6) }
            }.frame(width: 72, height: 72)
        }
        .tint(.white)
        .disabled(model.busy || model.status != .running)
        .accessibilityLabel("Take photo")
    }
}

struct ThirdsGrid: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            for fraction in [1.0 / 3, 2.0 / 3] {
                let x = fraction * size.width
                let y = fraction * size.height
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.52)), lineWidth: 0.7)
        }
    }
}
