import SwiftUI

struct PhotoReviewView: View {
    var photo: ReviewPhoto { editor.photo }
    let busy: Bool
    let state: OriginalState
    @Environment(\.verticalSizeClass) private var verticalSize
    let retake: () -> Void
    let save: (SaveChoice) -> Void

    let editor: PhotoEditor
    @State private var details = false
    @State private var saving = false
    @State private var discarding = false
    @State private var adjusting = false
    @State private var expanded = false
    @State private var compare = false
    @GestureState private var holding = false

    init(editor: PhotoEditor, busy: Bool, state: OriginalState, retake: @escaping () -> Void, save: @escaping (SaveChoice) -> Void) {
        self.editor = editor
        self.busy = busy
        self.state = state
        self.retake = retake
        self.save = save
        #if DEBUG && targetEnvironment(simulator)
        _adjusting = State(initialValue: ProcessInfo.processInfo.arguments.contains("-FramerAdjust"))
        #endif
    }

    private var suggestions: [EditSuggestion] { editor.report?.options ?? [] }
    private var comparing: Bool { (holding || compare) && (photo.framed || !editor.request.recipe.isOriginal) }

    var body: some View {
        let wide = verticalSize == .compact
        let layout = wide ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 8))
        VStack(spacing: 4) {
            toolbar
            layout {
                photograph
                VStack(spacing: 6) {
                    if photo.framed || state != .unsaved {
                        HStack {
                            if photo.framed, let frame = photo.geometry {
                                Text("\(frame.aspect.rawValue) frame").foregroundStyle(Color.signal)
                            }
                            switch state {
                            case .saved: Text("Original saved")
                            case .existing: Text("Editing a copy")
                            case .saving: Text("Saving original…")
                            case .failed: Text("Original unsaved")
                            case .unsaved: Text("Hold for full original")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    if adjusting { AdjustmentPanel(editor: editor) }
                    else { advice }
                    actions
                }
                .frame(maxWidth: wide ? 385 : .infinity)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .task(priority: .utility) { await editor.analyze() }
        .task(id: editor.request) { await editor.render(editor.request) }
        .onChange(of: editor.request) { compare = false }
        .sheet(isPresented: $details) {
            ReviewDetails(photo: photo, suggestions: suggestions, protected: state.protected, previewMS: editor.previewMS)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Button(state.protected || state == .saving ? "Close" : state == .failed ? "Discard" : "Retake") {
                if state == .failed { discarding = true } else { retake() }
            }
            .tint(.white).disabled(busy)
            .confirmationDialog("Discard this unsaved photo?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard", role: .destructive, action: retake)
                Button("Cancel", role: .cancel) {}
            }
            Spacer()
            Button {
                details = true
            } label: {
                Label("Review", systemImage: "info.circle").font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Capture and edit details")
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { editor.history.undo() }
                .disabled(!editor.history.canUndo || editor.trying != nil)
                .frame(width: 44, height: 44)
            Button("Redo", systemImage: "arrow.uturn.forward") { editor.history.redo() }
                .disabled(!editor.history.canRedo || editor.trying != nil)
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 18)
    }

    private var photograph: some View {
        Image(decorative: comparing ? photo.fullPreview : editor.current, scale: 1)
            .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, state, _ in state = true })
            .accessibilityLabel(
                comparing || editor.request.recipe.isOriginal ? "Original photograph" : "Edited preview"
            )
            .overlay(alignment: .top) {
                if comparing || editor.trying != nil || !editor.ready {
                    Text(
                        comparing
                            ? "Original"
                            : editor.failure == editor.request
                                ? "Preview failed · Showing original" : !editor.ready ? "Rendering…" : "Preview"
                    )
                    .font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.74), in: Capsule()).padding(.top, 10)
                    .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private var advice: some View {
        if !photo.editable {
            Text(EditError.unsupported.localizedDescription).font(.footnote)
        } else if editor.analysisFailed {
            Text("Suggestions unavailable. You can still adjust this photo.").font(.footnote)
        } else if let report = editor.report {
            strip(report)
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text("Checking light and framing…").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func strip(_ report: EditReport) -> some View {
        let current = editor.history.current
        let pick = report.recommendation
        let limit = pick == nil ? 2 : 3
        return VStack(spacing: 6) {
            if editor.trying != nil {
                HStack {
                    Button("Cancel") { editor.trying = nil }
                    Spacer()
                    Text(editor.trying?.goal.rawValue ?? "").foregroundStyle(.secondary)
                    Spacer()
                    Button("Apply") { editor.apply() }.disabled(!editor.ready || comparing)
                }.frame(minHeight: 40)
            } else if let style = current.style {
                HStack {
                    Text(style.rawValue).lineLimit(1)
                    Slider(
                        value: Binding(
                            get: { editor.history.current.amount },
                            set: { editor.history.intensity($0) }), in: 0...1
                    ) {
                        Text("Intensity")
                    } onEditingChanged: { moving in
                        if moving { editor.history.beginDrag() } else { editor.history.endDrag() }
                    }
                    Text("\(Int((current.amount * 100).rounded()))%").monospacedDigit()
                    Button("Reset") { editor.history.reset() }
                }.frame(minHeight: 40)
            } else if current.hasOverrides {
                HStack {
                    Text("Manual adjustments").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { editor.history.reset() }
                }.frame(minHeight: 40)
            } else if let pick {
                HStack {
                    Text(pick.goal.corrective ? "Suggested fix" : "Creative idea").foregroundStyle(.secondary)
                    Spacer()
                    Button("Preview \(pick.goal.rawValue)") {
                        editor.trying = EditSuggestion(
                            goal: pick.goal, recipe: current.selecting(pick),
                            effect: pick.effect, evidence: pick.evidence, limitation: pick.limitation)
                    }
                }.frame(minHeight: 40)
            } else {
                Text(report.keep).foregroundStyle(.secondary).frame(minHeight: 28)
            }
            if !report.options.isEmpty {
                HStack(spacing: 4) {
                    ScrollViewReader { scroll in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                StyleTile(editor: editor, idea: nil, recommended: false).id("original")
                                ForEach(Array(report.options.prefix(expanded ? report.options.count : limit))) { idea in
                                    StyleTile(editor: editor, idea: idea, recommended: pick?.goal == idea.goal).id(
                                        idea.goal.rawValue)
                                }
                            }
                        }.onChange(of: expanded) {
                            withAnimation {
                                scroll.scrollTo(
                                    expanded ? report.options.last?.goal.rawValue ?? "original" : "original",
                                    anchor: expanded ? .trailing : .leading)
                            }
                        }
                    }
                    if report.options.count > limit {
                        Button(expanded ? "Less" : "More", systemImage: expanded ? "chevron.left" : "ellipsis.circle") {
                            expanded.toggle()
                        }.labelStyle(.iconOnly).frame(width: 36, height: 60)
                            .accessibilityLabel(expanded ? "Fewer styles" : "More styles")
                    }
                }.frame(height: 88)
            }
            if current.hasOverrides && !report.options.isEmpty {
                Text("Manual values stay fixed across styles. Reset clears all.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.font(.subheadline.weight(.medium)).padding(.horizontal, 16)
    }

    private var actions: some View {
        HStack {
            if photo.editable {
                Button(adjusting ? "Done" : "Adjust", systemImage: adjusting ? "checkmark" : "slider.horizontal.3") {
                    adjusting.toggle()
                }
                .disabled(editor.trying != nil || editor.preparing)
                .frame(minHeight: 44)
                Button("Compare original", systemImage: "rectangle.split.2x1") { compare.toggle() }
                    .labelStyle(.iconOnly).accessibilityValue(compare ? "Original" : "Edited")
                    .frame(width: 44, height: 44)
                    .tint(compare ? Color.signal : .white)
                    .disabled(editor.request.recipe.isOriginal && !photo.framed)
            }
            Spacer()
            if busy || state == .saving { ProgressView() }
            if !busy && state != .saving {
                let recipe = editor.history.current
                let canExport = photo.editable && (photo.framed || !recipe.isOriginal) && editor.trying == nil
                if canExport {
                    Button(state.protected ? "Export…" : "Save…") { saving = true }
                        .buttonStyle(ReviewSaveStyle())
                        .confirmationDialog("Save a new photo", isPresented: $saving, titleVisibility: .visible) {
                            if state.canSave { Button("Save Original") { save(.original) } }
                            Button(recipe.isOriginal ? "Save Framed" : "Save Edited") { save(.edited(recipe)) }
                                .disabled(!editor.ready)
                            if state.canSave { Button("Save Both") { save(.both(recipe)) }.disabled(!editor.ready) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(state.protected
                                 ? "Export a separate SDR JPEG with selected camera details. Your source stays unchanged."
                                 : recipe.isOriginal
                                    ? "Save Framed alone keeps only the cropped SDR JPEG. Save Both also keeps the full original with HDR and metadata."
                                    : PhotoRenderer.exportNote)
                        }
                } else if state.canSave {
                    Button(state == .failed ? "Retry Original" : "Save Original") { save(.original) }
                        .buttonStyle(ReviewSaveStyle())
                }
            }
        }
        .font(.subheadline.bold())
        .padding(.horizontal, 18)
    }
}

private struct StyleTile: View {
    let editor: PhotoEditor
    let idea: EditSuggestion?
    let recommended: Bool
    @State private var image: CGImage?
    @State private var loaded: PhotoEditor.Request?

    var body: some View {
        let recipe = idea.map { editor.history.current.selecting($0) } ?? EditRecipe()
        let work = PhotoEditor.Request(id: editor.photo.id, recipe: recipe)
        let selected = idea.map { editor.request.recipe.style == $0.goal } ?? (editor.request.recipe == EditRecipe())
        let name = idea?.goal.rawValue ?? (editor.photo.framed ? "As framed" : "Original")
        Button {
            editor.choose(idea)
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    if let image, loaded == work {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .frame(width: 76, height: 60).clipped()
                    } else {
                        Color.white.opacity(0.06).frame(width: 76, height: 60)
                    }
                    if recommended {
                        Image(systemName: "star.fill").font(.caption2).padding(4)
                            .background(.black.opacity(0.73), in: Circle()).foregroundStyle(Color.signal).padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.signal : .clear, lineWidth: 2))
                Text(name).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? Color.signal : Color.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recommended ? "\(name), recommended" : name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: work, priority: .utility) {
            guard loaded != work else { return }
            let thumb = try? await editor.thumbnails.thumbnail(editor.photo, recipe: recipe)
            guard !Task.isCancelled else { return }
            image = thumb
            loaded = work
        }
    }
}

private struct ReviewSaveStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 18).frame(minHeight: 44)
            .foregroundStyle(.black).background(Color.signal, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct AdjustmentPanel: View {
    let editor: PhotoEditor
    @State private var group = EditGroup.light
    @State private var control = EditControl.exposure

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                Picker("Adjustments", selection: $group) {
                    ForEach(EditGroup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: group) { control = group.controls[0] }
                Button("Reset") { editor.history.reset() }
                    .disabled(editor.history.current.isOriginal)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(group.controls, id: \.self) { item in
                        Button(item.rawValue) { control = item }
                            .foregroundStyle(item == control ? Color.signal : Color.white)
                            .accessibilityAddTraits(control == item ? .isSelected : [])
                            .frame(minHeight: 38)
                            .overlay(alignment: .bottom) {
                                if editor.history.current[item] != 0 {
                                    Circle().fill(Color.signal).frame(width: 4, height: 4)
                                }
                            }
                    }
                }
            }.id(group)
            HStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { editor.history.current[control] },
                        set: { editor.history.adjust(control, to: $0) }),
                    in: control.range, step: control.step
                ) {
                    Text(control.rawValue)
                } onEditingChanged: { moving in
                    if moving { editor.history.beginDrag() } else { editor.history.endDrag() }
                }
                .accessibilityValue(control.display(editor.history.current[control]))
                Button(control.display(editor.history.current[control])) { editor.history.adjust(control, to: 0) }
                    .monospacedDigit().frame(minWidth: 68, minHeight: 40)
                    .accessibilityLabel("Reset \(control.rawValue)")
            }
        }
        .font(.subheadline.weight(.medium)).padding(.horizontal, 20)
    }
}

private struct ReviewDetails: View {
    let photo: ReviewPhoto
    let suggestions: [EditSuggestion]
    let protected: Bool
    let previewMS: Double?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(suggestions) { idea in
                    Section(idea.goal.rawValue) {
                        Text(idea.effect)
                        Text(idea.evidence)
                        Text(idea.recipe.description).font(.subheadline.monospacedDigit())
                        Text(idea.limitation).foregroundStyle(.secondary)
                    }
                }
                if let idea = photo.intent.idea {
                    Section("Guide") { Text(idea.rawValue) }
                }
                if let camera = photo.before {
                    Section("Camera before capture") {
                        Text(camera.lens)
                        Text(
                            String(
                                format: "ISO %.0f · %.2f ms · %+.2f EV", camera.device.iso,
                                camera.device.seconds * 1000, camera.bias))
                    }
                }
                Section("Original file") {
                    Text(photo.metadata.summary)
                    if let camera = photo.before { Text(photo.metadata.biasReport(comparedWith: camera.bias)) }
                    Text("Processing can combine several exposures. File tags may describe only one of them.")
                        .foregroundStyle(.secondary)
                }
                Section("Saving") {
                    if photo.framed, let frame = photo.geometry {
                        Text("The \(frame.aspect.rawValue) frame applies to copies. The original includes the full image.")
                    }
                    Text(protected ? "Export creates a separate SDR JPEG with selected camera details."
                         : PhotoRenderer.exportNote)
                    #if DEBUG
                    if let previewMS { Text(String(format: "Last preview %.0f ms", previewMS)) }
                    #endif
                }
            }
            .navigationTitle("Review details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}
