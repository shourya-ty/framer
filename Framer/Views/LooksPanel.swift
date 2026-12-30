import SwiftUI

struct LooksPanel: View {
    let editor: PhotoEditor
    let haptics: Bool
    let comparing: Bool
    let browse: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 4) {
            if let report = editor.report {
                controls(report)
                    .padding(.horizontal, Studio.gutter)
                    .frame(height: 44)
                if !report.options.isEmpty {
                    gallery(report)
                    if editor.history.current.style != nil && editor.trying == nil {
                        let amount = editor.history.current.amount
                        AdjustmentRuler(title: "Look intensity", scale: RulerScale(range: 0...100, step: 1, neutral: 100),
                            value: amount * 100, display: amount.formatted(.percent), haptics: haptics,
                            edit: { editor.history.intensity($0 / 100) }, history: editor.trackDrag)
                        .id(editor.history.current.style)
                    } else {
                        Text(editor.history.current.hasOverrides ? "Manual values stay fixed across looks." :
                                editor.trying != nil ? "Hold the photo to compare." : "Tap a look to adjust its strength.")
                            .font(Studio.caption).foregroundStyle(Color.quiet)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(height: 46)
                    }
                }
            } else {
                HStack {
                    if !editor.analysisFailed { ProgressView().controlSize(.small) }
                    Text(editor.analysisFailed ? "Looks unavailable. Try Adjust or Crop." :
                            editor.preparing ? "Preparing adjustments…" : "Checking light and color…")
                        .font(.footnote).foregroundStyle(Color.quiet)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(Studio.motion(reduced), value: editor.history.current.style)
        .sensoryFeedback(.selection, trigger: editor.history.current.style) { _, _ in haptics }
    }

    private func controls(_ report: EditReport) -> some View {
        let current = editor.history.current
        return HStack(spacing: 10) {
            if let trying = editor.trying {
                Button { editor.trying = nil } label: {
                    Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                Text(trying.goal.rawValue).foregroundStyle(Color.quiet)
                Spacer(minLength: 0)
                Button("Apply", action: editor.apply).buttonStyle(StudioAction()).disabled(!editor.ready || comparing)
            } else {
                if let style = current.style {
                    Text(style.rawValue + "  " + current.amount.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                } else if current.hasOverrides {
                    Button { editor.history.reset() } label: {
                        Text("Reset adjustments").frame(minHeight: Studio.touch).contentShape(Rectangle())
                    }
                } else if let pick = report.recommendation {
                    Button { editor.preview(pick) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.signal)
                            Text(pick.goal.corrective ? "Suggested fix" : "Creative pick")
                            Text("Preview").foregroundStyle(Color.signal)
                        }
                        .frame(minHeight: Studio.touch)
                    }
                    .accessibilityLabel("Preview recommended \(pick.goal.rawValue)")
                } else {
                    Text(editor.photo.framed ? "Keep this frame." : report.keep).foregroundStyle(Color.quiet)
                }
                Spacer(minLength: 0)
                if !report.options.isEmpty {
                    Button(action: browse) {
                        Label("All looks", systemImage: "square.grid.2x2")
                            .frame(minHeight: Studio.touch)
                    }.accessibilityLabel("Browse all available looks")
                }
            }
        }
        .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.72)
    }

    private func gallery(_ report: EditReport) -> some View {
        HStack(spacing: 10) {
            LookTile(editor: editor, idea: nil)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(report.options) { look in
                            LookTile(editor: editor, idea: look).id(look.goal)
                        }
                    }.padding(.trailing, 12)
                }
                .scrollIndicators(.automatic)
                .onChange(of: editor.request.recipe.style, initial: true) { _, goal in
                    if let goal { withAnimation(Studio.motion(reduced)) { scroll.scrollTo(goal, anchor: .center) } }
                }
            }
        }
        .padding(.leading, Studio.gutter).frame(height: 86)
        .disabled(editor.trying != nil)
    }
}

private struct LookTile: View {
    let editor: PhotoEditor
    let idea: EditSuggestion?
    var expanded = false
    var close: (() -> Void)?
    @State private var image: CGImage?
    @State private var loaded: PhotoEditor.Request?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let recipe = idea.map { editor.history.current.selecting($0) } ?? EditRecipe()
        let work = PhotoEditor.Request(id: editor.photo.id, recipe: recipe)
        let selected = idea.map { editor.request.recipe.style == $0.goal } ?? (editor.request.recipe == EditRecipe())
        let name = idea?.goal.rawValue ?? (editor.photo.framed ? "As framed" : "Original")
        let recommended = idea != nil && editor.report?.recommendation?.goal == idea?.goal
        return Button {
            editor.choose(idea)
            close?()
        } label: {
            VStack(spacing: 5) {
                Color.white.opacity(0.065)
                    .frame(width: expanded ? nil : 84, height: expanded ? 112 : 58)
                    .overlay {
                        if let image, loaded == work {
                            Image(decorative: image, scale: 1).resizable()
                                .aspectRatio(contentMode: expanded ? .fit : .fill)
                        }
                    }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.signal : .clear, lineWidth: 2)
                }
                .overlay(alignment: .topLeading) {
                    if recommended || selected {
                        Image(systemName: selected ? "checkmark" : "star.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.signal)
                            .frame(width: 19, height: 19).background(.black.opacity(0.78), in: Circle()).padding(4)
                    }
                }
                Text(name).font(Studio.caption).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: expanded ? nil : 84)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(selected ? Color.signal : .paper)
            }
            .frame(width: expanded ? nil : 84)
            .contentShape(Rectangle())
            .animation(Studio.motion(reduced), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recommended ? "\(name), recommended" : name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(idea == nil ? "Clear all edits" : "Select this look")
        .task(id: work, priority: .utility) {
            guard loaded != work else { return }
            let thumb = try? await editor.thumbnails.thumbnail(editor.photo, recipe: recipe)
            guard !Task.isCancelled else { return }
            image = thumb
            loaded = thumb == nil ? nil : work
        }
    }
}

struct LooksBrowser: View {
    let editor: PhotoEditor
    let close: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let report = editor.report {
                        if let pick = report.recommendation {
                            Label("Recommended · \(pick.goal.rawValue)", systemImage: "star.fill")
                                .foregroundStyle(Color.signal).font(Studio.cue)
                        } else { Text(editor.photo.framed ? "Keep this frame." : report.keep).font(Studio.cue) }
                        let fixes = report.options.filter { $0.goal.corrective }
                        let creative = report.options.filter { !$0.goal.corrective }
                        if !fixes.isEmpty {
                            row(editor.photo.framed ? "As framed & corrections" : "Original & corrections",
                                ideas: fixes, original: true)
                        }
                        if !creative.isEmpty {
                            row("Creative looks", ideas: creative, original: fixes.isEmpty)
                        }
                        Text("Available looks depend on the photograph. Manual adjustments stay fixed when you switch. Choosing the original clears all edits.")
                            .font(.footnote).foregroundStyle(Color.quiet)
                    }
                }.padding(20)
            }
            .navigationTitle("All looks").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done", action: close) }
        }.presentationDragIndicator(.visible)
    }

    private func row(_ title: String, ideas: [EditSuggestion], original: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 16) {
                if original { LookTile(editor: editor, idea: nil, expanded: true, close: close) }
                ForEach(ideas) { idea in
                    LookTile(editor: editor, idea: idea, expanded: true, close: close)
                }
            }
        }
    }
}
