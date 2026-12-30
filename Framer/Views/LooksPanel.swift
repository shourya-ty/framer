import SwiftUI

struct LooksPanel: View {
    let editor: PhotoEditor
    let haptics: Bool
    let back: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Button(action: back) { ToolIcon(name: "chevron.left") }
                    .accessibilityLabel("Back to review")
                if let report = editor.report, !report.options.isEmpty {
                    GeometryReader { proxy in
                        let slots = max(2, min(4, Int((proxy.size.width + 8) / 82)))
                        let width = min(96, (proxy.size.width + 8) / CGFloat(slots) - 8)
                        gallery(report, width: width)
                    }
                    .frame(height: 90).padding(.trailing, 10)
                } else {
                    HStack(spacing: Studio.gap) {
                        if let report = editor.report {
                            LookTile(editor: editor, idea: nil)
                            Text(editor.photo.framed ? "Keep this frame." : report.keep)
                        } else if editor.analysisFailed {
                            Text("Looks aren’t available. Try Edit.")
                        } else {
                            ProgressView().controlSize(.small)
                            Text("Preparing looks…")
                        }
                    }
                    .font(.footnote).foregroundStyle(Color.quiet)
                    .frame(maxWidth: .infinity, minHeight: 72)
                }
            }
            .padding(.leading, 6)
            if let style = editor.history.current.style {
                let amount = editor.history.current.amount
                HStack(spacing: 0) {
                    Text(amount.formatted(.percent.precision(.fractionLength(0))))
                        .font(Studio.value).foregroundStyle(Color.signal)
                        .frame(width: 63).lineLimit(1).minimumScaleFactor(0.72)
                        .accessibilityHidden(true)
                    if let suggestion = editor.suggestedAmount(style) {
                        Button("Use " + suggestion.formatted(.percent)) {
                            editor.history.intensity(suggestion)
                        }
                        .font(Studio.caption).foregroundStyle(Color.signal)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .disabled(abs(suggestion - amount) <= 0.005)
                        .accessibilityHint("Use your usual intensity for this look")
                    }
                    AdjustmentRuler(title: "Look intensity", scale: RulerScale(range: 0...100, step: 1, neutral: 100),
                                    value: amount * 100, display: amount.formatted(.percent), haptics: haptics,
                                    edit: { editor.history.intensity($0 / 100) }, history: editor.trackDrag)
                        .id(style)
                }.padding(.horizontal, 6)
            }
        }
        .animation(Studio.motion(reduced), value: editor.history.current.style)
        .sensoryFeedback(.selection, trigger: editor.history.current.style) { _, _ in haptics }
    }

    private func gallery(_ report: EditReport, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            LookTile(editor: editor, idea: nil, width: width)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(report.options) { look in
                            LookTile(editor: editor, idea: look, width: width).id(look.goal)
                        }
                    }.scrollTargetLayout()
                }
                .scrollIndicators(.automatic)
                .scrollTargetBehavior(.viewAligned)
                .onChange(of: editor.request.recipe.style, initial: true) { _, goal in
                    if let goal { withAnimation(Studio.motion(reduced)) { scroll.scrollTo(goal, anchor: .center) } }
                }
            }
        }
        .frame(height: 90)
    }
}

struct LookTile: View {
    let editor: PhotoEditor
    let idea: EditSuggestion?
    var width: CGFloat = 84
    var expanded = false
    var preview = false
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
            if preview, let idea { editor.preview(idea) }
            else { editor.choose(idea) }
            close?()
        } label: {
            VStack(spacing: 5) {
                Color.white.opacity(0.065)
                    .frame(width: expanded ? nil : width, height: expanded ? 112 : preview ? 46 : 58)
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
                Text(preview ? "Preview" : name).font(Studio.caption).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: expanded ? nil : width)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(selected ? Color.signal : .paper)
            }
            .frame(width: expanded ? nil : width)
            .contentShape(Rectangle())
            .animation(Studio.motion(reduced), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preview ? "Preview recommended \(name)" : recommended ? "\(name), recommended" : name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(preview ? "Try without applying" : idea == nil ? "Clear all edits" : "Select this look")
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
                        Text("Switching looks keeps your manual adjustments. Choosing the original clears all edits.")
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
