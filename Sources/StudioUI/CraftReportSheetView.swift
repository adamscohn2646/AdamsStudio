import AppKit
import StudioCore
import StudioExtensions
import SwiftUI
import UniformTypeIdentifiers

/// On-demand editorial sheet showing verifiable creative labor & provenance statistics
/// for the active project, with AI-powered Design Element extraction, inline editing,
/// and one-click Export Process Card (PNG) + Copy Markdown.
public struct CraftReportSheetView: View {
    @Bindable var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var editingElementId: UUID? = nil

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        if let project = vm.activeProject {
            let summary = CraftProvenanceAnalyzer.computeSummary(for: project)
            let analysis = project.draft.craftAnalysis
            let byId = Dictionary(uniqueKeysWithValues: project.generations.map { ($0.id, $0) })
            let heroRecord = summary.heroGenerationId.flatMap { byId[$0] }
            let milestones: [GenerationRecord] = summary.milestoneGenerationIds.compactMap { byId[$0] }

            VStack(spacing: 0) {
                // MARK: Header Toolbar
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CREATIVE PROVENANCE & PROCESS SHEET")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(.secondary)
                        Text(project.name)
                            .font(.title2.weight(.bold))
                    }

                    Spacer()

                    if !project.generations.isEmpty {
                        Picker("Final Artwork", selection: Binding(
                            get: { summary.heroGenerationId ?? project.generations.first!.id },
                            set: { newId in
                                vm.mutateActiveProject(immediateSave: true) {
                                    $0.draft.craftAnalysis.heroGenerationId = newId
                                }
                            }
                        )) {
                            ForEach(project.generations) { gen in
                                Text("Final: \(gen.displayTitle)").tag(gen.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(maxWidth: 195)
                        .help("Choose which generation is featured as the Final Artwork on the Process Card")
                    }

                    Button {
                        let md = CraftProvenanceAnalyzer.renderMarkdownReport(summary: summary, analysis: analysis)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(md, forType: .string)
                        vm.showStatus("Copied Craft & Provenance Report (Markdown) to clipboard")
                    } label: {
                        Label("Copy Markdown", systemImage: "doc.on.doc")
                            .font(.caption)
                    }
                    .controlSize(.small)

                    Button {
                        exportProcessCard(project: project, summary: summary, analysis: analysis, heroRecord: heroRecord, milestones: milestones)
                    } label: {
                        Label("Export Process Card (PNG)", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(project.generations.isEmpty)

                    Button("Done") { dismiss() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                if project.generations.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "chart.bar.doc.horizontal")
                            .font(.system(size: 40))
                            .foregroundStyle(.tertiary)
                        Text("No generations recorded yet")
                            .font(.headline)
                        Text("Generate or edit images in this project to build its verifiable creative provenance sheet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            // Optional 1-line Artist Note included on exported Process Card
                            HStack(spacing: 8) {
                                Text("Card Subtitle:")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                TextField(
                                    "Optional artist statement or production note shown on exported PNG card…",
                                    text: Binding(
                                        get: { analysis.artistNote },
                                        set: { val in
                                            vm.mutateActiveProject { $0.draft.craftAnalysis.artistNote = val }
                                        }
                                    )
                                )
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                            }

                            // MARK: Hero + 6 Headline Metrics
                            HStack(alignment: .top, spacing: 16) {
                                // Hero Artwork Thumbnail
                                VStack(spacing: 6) {
                                    if let hero = heroRecord,
                                       let img = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: hero)) {
                                        Image(nsImage: img)
                                            .resizable()
                                            .interpolation(.high)
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 248, height: 248)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(Color.accentColor.opacity(0.45), lineWidth: 1.5)
                                            )
                                            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                                    }
                                    if let hero = heroRecord {
                                        Text("Final · \(hero.displayTitle)")
                                            .font(.caption2.monospaced().weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                // 2x3 Metrics Grid + Phase Bar
                                VStack(alignment: .leading, spacing: 10) {
                                    LazyVGrid(columns: [
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10)
                                    ], spacing: 10) {
                                        metricCard(
                                            title: "TOTAL RUNS",
                                            value: "\(summary.totalGenerations)",
                                            subtitle: "\(summary.baseCompositions) base · \(summary.editPasses) edits",
                                            accent: .orange
                                        )
                                        metricCard(
                                            title: "SURGICAL EDITS",
                                            value: "\(summary.editPasses)",
                                            subtitle: "\(summary.maskedEditPasses) masked local passes",
                                            accent: .purple
                                        )
                                        metricCard(
                                            title: "WORDS AUTHORED",
                                            value: formatted(summary.netWordsAuthored),
                                            subtitle: "\(summary.uniquePrompts) revisions · \(summary.peakPromptWords)w peak",
                                            accent: .teal
                                        )
                                        metricCard(
                                            title: "ACTIVE STUDIO TIME",
                                            value: ProjectCraftSummary.formatDuration(summary.activeStudioSeconds),
                                            subtitle: "\(summary.sessionCount) working \(summary.sessionCount == 1 ? "session" : "sessions")",
                                            accent: .blue
                                        )
                                        metricCard(
                                            title: "GPU RENDER TIME",
                                            value: ProjectCraftSummary.formatDuration(summary.gpuRenderSeconds),
                                            subtitle: "Local Apple Silicon compute",
                                            accent: .pink
                                        )
                                        metricCard(
                                            title: "CALENDAR SPAN",
                                            value: ProjectCraftSummary.formatDuration(summary.calendarSpanSeconds),
                                            subtitle: "\(summary.curatedCount) curated · \(summary.favoriteCount) fav",
                                            accent: .green
                                        )
                                    }

                                    // Phase Mix & Models Strip
                                    phaseAndModelsCard(summary: summary)
                                }
                            }

                            // MARK: Creative Evolution Filmstrip
                            if !milestones.isEmpty {
                                evolutionFilmstripSection(milestones: milestones, heroId: heroRecord?.id)
                            }

                            // MARK: Design Elements Breakdown
                            designElementsSection(project: project, analysis: analysis)

                            // Methodology Transparency Note
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                                Text("Honest accounting: word counts are computed by word-level diff across prompt revisions (re-rolling seeds on an unchanged prompt adds 0 words), and base vs. edit streams are diffed separately so model switches never double-count.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 2)
                        }
                        .padding(18)
                    }
                }
            }
            .frame(minWidth: 940, idealWidth: 980, minHeight: 680, idealHeight: 760)
        }
    }

    // MARK: - Subviews

    private func metricCard(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
    }

    private func phaseAndModelsCard(summary: ProjectCraftSummary) -> some View {
        let total = max(1, summary.totalGenerations)
        let baseFrac = CGFloat(summary.baseCompositions) / CGFloat(total)
        let basePct = Int((baseFrac * 100).rounded())
        let editPct = 100 - basePct

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("WORKFLOW PHASE MIX")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Base \(basePct)%  ·  Surgical Edits \(editPct)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                HStack(spacing: 0) {
                    if baseFrac > 0 {
                        Rectangle()
                            .fill(Color.teal.opacity(0.85))
                            .frame(width: geo.size.width * baseFrac)
                    }
                    if baseFrac < 1 {
                        Rectangle()
                            .fill(Color.purple.opacity(0.85))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)

            HStack(spacing: 8) {
                ForEach(summary.models) { model in
                    Text("\(model.modelName): \(model.runCount) runs (\(ProjectCraftSummary.formatDuration(model.gpuSeconds)))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                }
            }
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
    }

    private func evolutionFilmstripSection(milestones: [GenerationRecord], heroId: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CREATIVE EVOLUTION · FIRST PASS TO FINAL")
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(milestones.indices, id: \.self) { idx in
                    let rec = milestones[idx]
                    milestoneCell(rec: rec, isFinal: rec.id == heroId)
                    if idx < milestones.count - 1 {
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
    }

    private func milestoneCell(rec: GenerationRecord, isFinal: Bool) -> some View {
        let isEdit = CraftProvenanceAnalyzer.isEditGeneration(rec)
        let strokeColor: Color = isFinal ? Color.accentColor : Color.secondary.opacity(0.25)
        let badgeColor: Color = isFinal ? Color.accentColor : (isEdit ? Color.purple : Color.teal)
        let badgeLabel: String = isFinal ? "Final" : (isEdit ? "Edit" : "Base")
        return VStack(spacing: 4) {
            if let img = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: rec)) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(height: 112)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(strokeColor, lineWidth: isFinal ? 2 : 1)
                    )
            }
            HStack(spacing: 4) {
                Text(rec.sequenceCode)
                    .font(.caption2.monospaced().weight(isFinal ? .bold : .medium))
                Text(badgeLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(badgeColor)
            }
        }
    }

    private func designElementsSection(project: Project, analysis: CraftAnalysisDocument) -> some View {
        let maxScore = max(1, analysis.elements.map { $0.wordsAuthored + $0.editPasses * 25 }.max() ?? 1)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DESIGN ELEMENTS BREAKDOWN")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    if !analysis.elements.isEmpty {
                        Text(categorySummaryLine(elements: analysis.elements))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if vm.isAnalyzingCraftElements {
                    ProgressView()
                        .controlSize(.small)
                    Text("Analyzing with local LLM…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        vm.analyzeProjectCraftElements()
                    } label: {
                        Label(
                            analysis.elements.isEmpty ? "Analyze Design Elements (AI)" : "Re-Analyze with AI",
                            systemImage: "sparkles"
                        )
                        .font(.caption)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .help("Uses your local MLX model to identify characters, costumes, robots, weapons, and sets, and counts exact words & edits for each")

                    Button {
                        let newEl = DesignElementCraftEntry(
                            name: "New Design Element",
                            category: .character,
                            summary: "",
                            wordsAuthored: 0,
                            promptRevisions: 1,
                            editPasses: 0,
                            isUserEdited: true
                        )
                        vm.mutateActiveProject(immediateSave: true) {
                            $0.draft.craftAnalysis.elements.append(newEl)
                        }
                        editingElementId = newEl.id
                    } label: {
                        Label("Add Element", systemImage: "plus")
                            .font(.caption)
                    }
                    .controlSize(.small)
                }
            }

            if analysis.elements.isEmpty {
                VStack(spacing: 8) {
                    Text("Break this artwork down by Characters, Costumes, Robots, Weapons, Props, and Background.")
                        .font(.subheadline.weight(.medium))
                    Text("Click \"Analyze Design Elements (AI)\" to automatically extract each designed component from your prompts & edit passes and calculate words written and edits per element. You can tweak or rename any entry afterward.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 540)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            } else {
                VStack(spacing: 6) {
                    ForEach(analysis.elements) { el in
                        designElementRow(el: el, maxScore: maxScore)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
    }

    @ViewBuilder
    private func designElementRow(el: DesignElementCraftEntry, maxScore: Int) -> some View {
        let isEditing = (editingElementId == el.id)
        let catColor = swiftUIColor(for: el.category)
        let score = el.wordsAuthored + el.editPasses * 25
        let barFrac = max(0.05, CGFloat(score) / CGFloat(maxScore))

        if isEditing {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Picker("Category", selection: binding(for: el.id, keyPath: \.category)) {
                        ForEach(DesignElementCategory.allCases) { cat in
                            Text(cat.rawValue).tag(cat)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 145)

                    TextField("Element Name", text: binding(for: el.id, keyPath: \.name))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.weight(.semibold))

                    Button("Done") { editingElementId = nil }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 10) {
                    TextField("1-line summary", text: binding(for: el.id, keyPath: \.summary))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    Stepper("Words: \(el.wordsAuthored)", value: binding(for: el.id, keyPath: \.wordsAuthored), in: 0...50000, step: 5)
                        .font(.caption2.monospacedDigit())
                        .fixedSize()
                    Stepper("Edits: \(el.editPasses)", value: binding(for: el.id, keyPath: \.editPasses), in: 0...500)
                        .font(.caption2.monospacedDigit())
                        .fixedSize()
                }
            }
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.45)))
        } else {
            HStack(spacing: 10) {
                Label(el.category.rawValue, systemImage: el.category.systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(catColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(width: 132, alignment: .leading)
                    .background(catColor.opacity(0.14), in: Capsule())

                VStack(alignment: .leading, spacing: 2) {
                    Text(el.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if !el.summary.isEmpty {
                        Text(el.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 190, maxWidth: .infinity, alignment: .leading)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.14))
                        Capsule()
                            .fill(catColor.opacity(0.85))
                            .frame(width: geo.size.width * barFrac)
                    }
                }
                .frame(width: 130, height: 8)

                Text("\(formatted(el.wordsAuthored))w · \(el.promptRevisions) rev · \(el.editPasses) \(el.editPasses == 1 ? "edit" : "edits")")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .frame(width: 165, alignment: .trailing)

                Button {
                    editingElementId = el.id
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("Edit name, category, or counts")

                Button(role: .destructive) {
                    vm.mutateActiveProject(immediateSave: true) {
                        $0.draft.craftAnalysis.elements.removeAll { $0.id == el.id }
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove element")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    // MARK: - Helpers

    private func binding<Value>(
        for elementId: UUID,
        keyPath: WritableKeyPath<DesignElementCraftEntry, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                vm.activeProject?.draft.craftAnalysis.elements.first(where: { $0.id == elementId })?[keyPath: keyPath]
                    ?? DesignElementCraftEntry(name: "")[keyPath: keyPath]
            },
            set: { newVal in
                vm.mutateActiveProject { p in
                    if let idx = p.draft.craftAnalysis.elements.firstIndex(where: { $0.id == elementId }) {
                        p.draft.craftAnalysis.elements[idx][keyPath: keyPath] = newVal
                        p.draft.craftAnalysis.elements[idx].isUserEdited = true
                    }
                }
            }
        )
    }

    private func exportProcessCard(
        project: Project,
        summary: ProjectCraftSummary,
        analysis: CraftAnalysisDocument,
        heroRecord: GenerationRecord?,
        milestones: [GenerationRecord]
    ) {
        let frames: [CraftProcessCardRenderer.MilestoneFrame] = milestones.map { rec in
            let isFinal = (rec.id == heroRecord?.id)
            let isEdit = CraftProvenanceAnalyzer.isEditGeneration(rec)
            return CraftProcessCardRenderer.MilestoneFrame(
                label: rec.sequenceCode,
                badge: isFinal ? "Final" : (isEdit ? "Edit" : "Base"),
                isEdit: isEdit,
                isFinal: isFinal,
                imageURL: vm.projectStore.imageURL(for: rec)
            )
        }

        let heroURL = heroRecord.map { vm.projectStore.imageURL(for: $0) }
        guard let pngData = CraftProcessCardRenderer.renderPNG(
            summary: summary,
            analysis: analysis,
            heroImageURL: heroURL,
            heroCode: heroRecord?.sequenceCode ?? "img00000",
            milestones: frames
        ) else {
            vm.lastErrorMessage = "Could not render Craft Process Card PNG."
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let safeName = project.name.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeName)-process-card.png"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try pngData.write(to: url, options: .atomic)
                vm.showStatus("Exported Process Card PNG to \(url.lastPathComponent)")
            } catch {
                vm.lastErrorMessage = "Could not save Process Card: \(error.localizedDescription)"
            }
        }
    }

    private func categorySummaryLine(elements: [DesignElementCraftEntry]) -> String {
        var counts: [DesignElementCategory: Int] = [:]
        for el in elements { counts[el.category, default: 0] += 1 }
        return DesignElementCategory.allCases.compactMap { cat in
            guard let n = counts[cat], n > 0 else { return nil }
            return cat.countLabel(n)
        }.joined(separator: " · ")
    }

    private func formatted(_ n: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    private func swiftUIColor(for category: DesignElementCategory) -> Color {
        Color(nsColor: CraftProcessCardRenderer.color(for: category))
    }
}
