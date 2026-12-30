import SwiftUI

struct SavePresentation {
    enum Route: Equatable {
        case original, copy, choose
    }

    let state: OriginalState
    let framed: Bool
    let edited: Bool

    var route: Route? {
        guard state != .saving else { return nil }
        if framed || edited { return state.protected ? .copy : .choose }
        return state.canSave ? .original : nil
    }

    var discardWarning: String? {
        if state == .failed { return "Discard this unsaved photo?" }
        guard edited else { return nil }
        return state == .unsaved ? "Discard this photo and its edits?" : "Discard your edits?"
    }

    var copyTitle: String { edited ? "Save Edited" : "Save Framed" }
    var action: String? {
        switch route {
        case .original: state == .failed ? "Retry Original" : "Save Original"
        case .copy: copyTitle
        case .choose: "Save…"
        case nil: nil
        }
    }

    var originalWarning: String { "\(copyTitle) alone discards the unsaved original." }
    var copyDetails: String { "Copies are SDR JPEGs. Only the original keeps HDR and full metadata." }
    var disclosure: String {
        if state.protected { return "Saves a separate SDR JPEG with selected metadata. Your source stays unchanged." }
        return originalWarning + " " + copyDetails
    }
}

private enum ReviewSheet: Int, Identifiable {
    case details, gallery, save
    var id: Int { rawValue }
}

struct PhotoReviewView: View {
    let editor: PhotoEditor
    let haptics: Bool
    let busy: Bool
    let state: OriginalState
    let retake: () -> Void
    let save: (SaveChoice) -> Void

    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var sheet: ReviewSheet?
    @State private var workspace = EditingWorkspace()
    @State private var discarding = false
    @State private var choosingSave = false
    @State private var holding = false

    private var photo: ReviewPhoto { editor.photo }
    private var wide: Bool { verticalSize == .compact }
    private var options: [EditSuggestion] { editor.report?.options ?? [] }
    private var hasDifference: Bool { photo.framed || !editor.request.recipe.isOriginal }
    private var comparing: Bool { (holding || workspace.compare) && hasDifference }
    private var choices: SavePresentation {
        SavePresentation(state: state, framed: photo.framed && photo.editable, edited: !editor.history.current.isOriginal)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.immersive { toolbar }
            HStack(spacing: 0) {
                photograph
                if wide && !workspace.immersive {
                    workbench.frame(width: workspace.section == .review && editor.trying == nil ? 106 : 326)
                }
            }
            if !wide && !workspace.immersive { workbench }
        }
        .background(.black)
        .statusBarHidden(workspace.immersive)
        .disabled(busy)
        .task(priority: .utility) { await editor.analyze() }
        .task(id: editor.request) { await editor.render(editor.request) }
        .onChange(of: editor.request) { workspace.compare = false }
        .sheet(item: $sheet) { panel in
            switch panel {
            case .details:
                ReviewDetails(photo: photo, suggestions: options, protected: state.protected, previewMS: editor.previewMS)
            case .gallery:
                LooksBrowser(editor: editor) { sheet = nil }
            case .save:
                List {
                    Section {
                        Text(choices.disclosure).font(.callout)
                        saveActions.foregroundStyle(Color.signal)
                    }
                    Button("Cancel", role: .cancel) { sheet = nil }
                }
                .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: state) { _, next in
            if next == .failed { workspace.immersive = false }
        }
        .sensoryFeedback(.selection, trigger: workspace.section) { _, _ in haptics }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-FramerAdjust") { workspace.open(.adjustment(.light)) }
            switch StudioFixture.name {
            case "light": workspace.open(.adjustment(.light))
            case "color": workspace.open(.adjustment(.color))
            case "crop": workspace.open(.adjustment(.crop))
            case "tools": workspace.open(.tools)
            case "immersive": workspace.immersive = true
            case "save", "compare", "edited":
                editor.history.adjust(.contrast, to: 12)
            case "looks", "strength": workspace.open(.looks)
            default: break
            }
        }
        .onChange(of: editor.completed) {
            if StudioFixture.name == "compare" { workspace.compare = true }
            if StudioFixture.name == "save" { presentSaveOptions() }
        }
        .onChange(of: editor.report != nil) {
            if StudioFixture.name == "gallery" { sheet = .gallery }
            if StudioFixture.name == "strength", let look = options.first { editor.choose(look) }
            if StudioFixture.name == "preview", let look = editor.report?.recommendation { editor.preview(look) }
        }
        #endif
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Button {
                if choices.discardWarning != nil { discarding = true } else { retake() }
            } label: {
                Text(state.protected || state == .saving ? "Close" : state == .failed ? "Discard" : "Retake")
                    .font(Studio.cue).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint(state == .unsaved ? "Discards this unsaved photo" : "")
            .confirmationDialog(choices.discardWarning ?? "Discard changes?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard", role: .destructive, action: retake)
                Button("Cancel", role: .cancel) {}
            }
            Spacer(minLength: 4)
            if editor.trying == nil {
                if editor.history.canUndo {
                    Button { editor.history.undo() } label: { ToolIcon(name: "arrow.uturn.backward") }
                        .accessibilityLabel("Undo")
                }
                if editor.history.canRedo {
                    Button { editor.history.redo() } label: { ToolIcon(name: "arrow.uturn.forward") }
                        .accessibilityLabel("Redo")
                }
            }
            more
            if busy || state == .saving {
                ProgressView("Saving").font(Studio.caption).controlSize(.small)
                    .frame(minWidth: 76)
            } else if editor.trying == nil, let action = choices.action {
                saveButton(action)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 12)
        .frame(height: wide ? 46 : 52)
    }

    private var more: some View {
        Menu {
            Button("Photo details", systemImage: "info.circle") { sheet = .details }
            if hasDifference {
                Button(workspace.compare ? "Show edit" : "Compare original", systemImage: "rectangle.split.2x1") {
                    workspace.compare.toggle()
                }
            }
            if editor.trying == nil {
                if !options.isEmpty {
                    Button("All looks", systemImage: "square.grid.2x2") { sheet = .gallery }
                }
                if let pick = editor.report?.recommendation {
                    Button("Preview \(pick.goal.rawValue)", systemImage: "star") { editor.preview(pick) }
                }
                if editor.history.current != EditRecipe() {
                    Button("Reset all", systemImage: "arrow.counterclockwise") { editor.history.reset() }
                }
            }
        } label: { ToolIcon(name: "ellipsis.circle") }
        .accessibilityLabel("Review options")
    }

    private func saveButton(_ action: String) -> some View {
        Button {
            switch choices.route {
            case .original: save(.original)
            case .copy: save(.edited(editor.history.current))
            case .choose: presentSaveOptions()
            case nil: break
            }
        } label: {
            VStack(spacing: 0) {
                Text(action)
                if choices.route == .copy { Text("SDR JPEG").font(.caption2) }
            }
        }
        .buttonStyle(StudioAction())
        .disabled(comparing || (choices.route == .copy && !editor.ready))
        .accessibilityHint(choices.route == .original ? "Save the full original to Photos" : choices.disclosure)
        .confirmationDialog(choices.originalWarning, isPresented: $choosingSave, titleVisibility: .visible) {
            saveActions
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(choices.copyDetails)
        }
    }

    private func presentSaveOptions() {
        // A compact dialog can clip the original-loss warning at accessibility sizes.
        if wide || typeSize.isAccessibilitySize { sheet = .save }
        else { choosingSave = true }
    }

    @ViewBuilder private var saveActions: some View {
        if choices.route == .choose {
            Button("Save Both") { finish(.both(editor.history.current)) }.disabled(!editor.ready)
            Button(choices.copyTitle) { finish(.edited(editor.history.current)) }.disabled(!editor.ready)
            Button("Save Original") { finish(.original) }
        }
    }

    private func finish(_ choice: SaveChoice) {
        sheet = nil
        save(choice)
    }

    private func toggleImmersion() {
        withAnimation(Studio.motion(reduced)) { workspace.immersive.toggle() }
    }

    private var photograph: some View {
        Image(decorative: comparing ? photo.fullPreview : editor.current, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                if workspace.currentGroup == .crop && !comparing && !workspace.immersive && editor.trying == nil {
                    ThirdsGrid().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if choosingSave { Color.black.opacity(0.82) } }
            .contentShape(Rectangle())
            .overlay { ReviewGestures(holding: $holding, tap: toggleImmersion) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(comparing ? "Full original photograph" : choices.edited || editor.trying != nil
                ? "Edited preview" : photo.framed ? "As framed" : "Original photograph")
            .accessibilityValue(photographStatus ?? "")
            .accessibilityHint(workspace.immersive ? "Show controls" : "Hide controls")
            .accessibilityAction { toggleImmersion() }
            .accessibilityActions {
                if hasDifference {
                    Button(workspace.compare ? "Show edit" : "Compare original") { workspace.compare.toggle() }
                }
            }
            .accessibilityAction(.escape) { dismissPanel() }
            .overlay(alignment: .top) {
                if let status = photographStatus {
                    Text(status).font(Studio.caption).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Studio.overPhoto, in: RoundedRectangle(cornerRadius: 7))
                        .padding(10).allowsHitTesting(false)
                }
            }
    }

    private var photographStatus: String? {
        if comparing { return "Original · Full frame" }
        if editor.failure == editor.request { return "Preview failed · Showing original" }
        if workspace.immersive { return nil }
        if state == .failed { return "Original unsaved" }
        if editor.trying != nil { return "Preview" }
        if state == .saved { return "Original saved" }
        return nil
    }

    private func dismissPanel() {
        if !workspace.immersive && !workspace.compare && editor.trying != nil {
            editor.trying = nil
        } else {
            workspace.back()
        }
    }

    private var workbench: some View {
        Group {
            if workspace.compare {
                Button { workspace.compare = false } label: {
                    Text("Show edit").font(Studio.cue)
                        .frame(minWidth: 90, minHeight: 60).contentShape(Rectangle())
                }
            } else if let trying = editor.trying {
                HStack {
                    Button { editor.trying = nil } label: {
                        Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    Spacer(minLength: 4)
                    Text(trying.goal.rawValue).foregroundStyle(Color.quiet).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    Button("Apply", action: editor.apply).buttonStyle(StudioAction()).disabled(!editor.ready || comparing)
                }.font(Studio.cue).padding(.horizontal, Studio.gutter)
            } else if !photo.editable {
                Text(EditError.unsupported.localizedDescription).font(.footnote).padding()
            } else {
                switch workspace.section {
                case .review: overview
                case .looks:
                    LooksPanel(editor: editor, haptics: haptics) { workspace.back() }
                case .tools, .adjustment:
                    AdjustmentPanel(editor: editor, workspace: $workspace, haptics: haptics)
                }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(workspace.section == .review ? Color.black : .darkroom)
        .animation(Studio.motion(reduced), value: workspace.section)
    }

    private var overview: some View {
        let layout = wide ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ReviewTool(title: "Looks", symbol: "photo.stack") { workspace.open(.looks) }
            if let pick = editor.report?.recommendation, editor.history.current == EditRecipe() {
                LookTile(editor: editor, idea: pick, preview: true)
            } else if hasDifference {
                ReviewTool(title: "Compare", symbol: "rectangle.split.2x1") { workspace.compare = true }
            } else {
                Color.clear.frame(width: wide ? 1 : 84, height: wide ? 68 : 1)
            }
            ReviewTool(title: "Edit", symbol: "slider.horizontal.3") { workspace.open(.tools) }
                .disabled(editor.preparing)
        }
        .frame(maxWidth: wide ? nil : 340, minHeight: wide ? nil : 72)
    }
}

// Use the same recognizer arbitration as the viewfinder. A hold consumes the tap.
private struct ReviewGestures: UIViewRepresentable {
    @Binding var holding: Bool
    let tap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held))
        hold.minimumPressDuration = 0.25
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ReviewGestures
        init(_ parent: ReviewGestures) { self.parent = parent }
        @objc func tapped() { parent.tap() }
        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began: parent.holding = true
            case .ended, .cancelled, .failed: parent.holding = false
            default: break
            }
        }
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
