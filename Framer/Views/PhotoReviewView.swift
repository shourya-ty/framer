import SwiftUI

struct SavePresentation {
    let state: OriginalState
    let framed: Bool
    let edited: Bool

    var hasCopy: Bool { framed || edited }
    var discardWarning: String? {
        if state == .failed { return "Discard this unsaved photo?" }
        guard edited else { return nil }
        return state == .unsaved ? "Discard this photo and its edits?" : "Discard your edits?"
    }
    var copyTitle: String { edited ? "Save Edited" : "Save Framed" }
    var action: String? {
        if state == .saving { return nil }
        if hasCopy { return state.protected ? "Export…" : "Save…" }
        if !state.canSave { return nil }
        return state == .failed ? "Retry Original" : "Save Original"
    }
    var disclosure: String {
        let copy = "A separate SDR JPEG with selected camera details."
        return state.protected ? copy + " Your source stays unchanged." :
            copy + " Choosing \(copyTitle) alone discards the unsaved original when Review closes."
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var sheet: ReviewSheet?
    @State private var workspace = EditingWorkspace()
    @State private var presented = false
    @State private var discarding = false
    @GestureState private var holding = false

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
            toolbar
                .opacity(reduced || presented ? 1 : 0.7)
                .onAppear { withAnimation(Studio.motion(reduced)) { presented = true } }
            if wide {
                HStack(spacing: 0) {
                    photograph
                    workbench.frame(width: 332)
                }
            } else {
                photograph
                workbench
            }
        }
        .background(.black)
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
                SaveOptions(choices: choices, ready: editor.ready, recipe: editor.history.current) { choice in
                    sheet = nil
                    save(choice)
                }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-FramerAdjust") { workspace.open(.adjust) }
            switch StudioFixture.name {
            case "light": workspace.select(.light)
            case "color": workspace.select(.color)
            case "crop": workspace.select(.crop)
            case "save", "compare":
                editor.history.adjust(.contrast, to: 12)
                if StudioFixture.name == "save" { sheet = .save }
            default: break
            }
        }
        .onChange(of: editor.completed) {
            if StudioFixture.name == "compare" { workspace.compare = true }
        }
        .onChange(of: editor.report != nil) {
            if StudioFixture.name == "looks" { sheet = .gallery }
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
                Text(state.protected ? "Done" : state == .saving ? "Close" : state == .failed ? "Discard" : "Retake")
                    .font(Studio.cue).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .disabled(busy)
            .confirmationDialog(choices.discardWarning ?? "Discard changes?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard", role: .destructive, action: retake)
                Button("Cancel", role: .cancel) {}
            }
            Spacer(minLength: 4)
            Button { editor.history.undo() } label: { ToolIcon(name: "arrow.uturn.backward") }
                .disabled(!editor.history.canUndo || editor.trying != nil)
                .accessibilityLabel("Undo")
            Button { editor.history.redo() } label: { ToolIcon(name: "arrow.uturn.forward") }
                .disabled(!editor.history.canRedo || editor.trying != nil)
                .accessibilityLabel("Redo")
            Button { sheet = .details } label: { ToolIcon(name: "info.circle") }
                .accessibilityLabel("Photo and edit details")
            Spacer(minLength: 4)
            if busy || state == .saving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Saving").font(Studio.caption)
                }
            } else if let action = choices.action {
                Button(action) {
                    if choices.hasCopy { sheet = .save } else { save(.original) }
                }
                .buttonStyle(StudioAction()).disabled(editor.trying != nil || comparing)
                .accessibilityHint(choices.hasCopy ? "Choose which files to save" : "Save the full original to Photos")
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 12)
        .frame(height: wide ? 46 : 52)
    }

    private var photograph: some View {
        Image(decorative: comparing ? photo.fullPreview : editor.current, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                if workspace.section == .crop && !comparing {
                    ThirdsGrid().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, value, _ in value = true })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(comparing ? "Full original photograph" : choices.edited || editor.trying != nil
                ? "Edited preview" : photo.framed ? "As framed" : "Original photograph")
            .accessibilityValue(photographStatus ?? "")
            .accessibilityHint(hasDifference ? "Hold or use Compare to see the full original" : "")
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
        if editor.trying != nil { return "Preview" }
        if state == .failed { return "Original unsaved" }
        if state == .saved { return "Original saved" }
        if state == .existing { return "Editing a copy" }
        if photo.framed, let frame = photo.geometry { return frame.aspect.rawValue + " frame" }
        return nil
    }

    private var workbench: some View {
        VStack(spacing: 0) {
            Group {
                if !photo.editable {
                    Text(EditError.unsupported.localizedDescription).font(.footnote).padding()
                } else if workspace.isManual {
                    AdjustmentPanel(editor: editor, workspace: $workspace, haptics: haptics)
                } else {
                    LooksPanel(editor: editor, haptics: haptics, comparing: comparing) { sheet = .gallery }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: !workspace.isManual && (editor.report?.options.isEmpty == true || editor.analysisFailed) ? 76 : 184)
            .animation(Studio.motion(reduced), value: workspace.section)
            HStack(spacing: 0) {
                ForEach(ReviewSection.allCases, id: \.self) { section in
                    Button { workspace.open(section) } label: {
                        SectionTitle(title: section.rawValue, selected: workspace.section == section)
                    }
                    .accessibilityAddTraits(workspace.section == section ? .isSelected : [])
                    .disabled(!photo.editable || editor.preparing || editor.trying != nil)
                }
                Button { workspace.compare.toggle() } label: {
                    SectionTitle(title: comparing ? "Back" : "Compare", selected: comparing)
                }
                .accessibilityLabel(comparing ? "Return to current edit" : "Compare with full original")
                .accessibilityValue(comparing ? "Showing original" : "Showing current edit")
                .accessibilityHint("Tap to switch. You can also hold the photo.")
                .accessibilityAddTraits(comparing ? .isSelected : [])
                .disabled(!hasDifference)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Studio.gutter)
            .padding(.bottom, 6)
            .sensoryFeedback(.selection, trigger: workspace.section) { _, _ in haptics }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(Color.darkroom)
    }
}

private struct SaveOptions: View {
    let choices: SavePresentation
    let ready: Bool
    let recipe: EditRecipe
    let save: (SaveChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if choices.state.canSave {
                        Button { save(.both(recipe)) } label: {
                            Label("Save Both", systemImage: "square.stack").frame(maxWidth: .infinity)
                        }.buttonStyle(StudioAction()).disabled(!ready)
                        Text("Keep the full original and a separate SDR JPEG in Photos.")
                            .font(.subheadline).foregroundStyle(Color.quiet)
                    }
                    Button { save(.edited(recipe)) } label: {
                        Label(choices.copyTitle, systemImage: "photo.badge.plus")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.disabled(!ready)
                    Text(choices.disclosure).font(.subheadline).foregroundStyle(Color.quiet)
                    if choices.state.canSave {
                        Button { save(.original) } label: {
                            Label("Save Original", systemImage: "photo")
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        Text("Keep the complete file with original metadata and any HDR data. Changes made here won’t be saved.")
                            .font(.subheadline).foregroundStyle(Color.quiet)
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
            .background(Color.darkroom.ignoresSafeArea())
            .navigationTitle("Save to Photos").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .presentationDetents(type.isAccessibilitySize ? [.large] :
            [.height(choices.state.canSave ? 475 : 246), .large])
        .presentationDragIndicator(.visible)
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
