import AppKit
import StudioCore
import StudioExtensions
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Extension 1: Pre-Build Visual Spec & Post-Build Verification

public struct SpecVerificationPanel: View {
    @Bindable var vm: StudioViewModel
    @State private var newReqText = ""
    @State private var newReqCategory: RequirementCategory = .subject
    @State private var newReqPriority: RequirementPriority = .critical
    @State private var newReqAvoid = false
    @State private var showMetadataDetails = false

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Visual Spec & Verify", systemImage: "checklist.checked")
                        .font(.headline)
                    Spacer()
                    Menu("Actions") {
                        Button("Load Sci-Fi Starter Template") {
                            vm.mutateActiveProject {
                                $0.draft.specDocument = SpecVerificationService.starterTemplate()
                            }
                        }
                        Button("Clear Checklist") {
                            vm.mutateActiveProject {
                                $0.draft.specDocument.requirements.removeAll()
                            }
                        }
                        Divider()
                        Button("Export Spec as Markdown...") {
                            exportSpecMarkdown()
                        }
                    }
                    .controlSize(.small)
                }

                // Natural-Language LLM Spec Builder
                GroupBox("Describe Requirements in Plain English") {
                    VStack(alignment: .leading, spacing: 8) {
                        let cachedModels = vm.cachedVLMModels
                        HStack {
                            Text("LLM:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("LLM Model", selection: Binding(
                                get: { vm.settings.vlmModelID },
                                set: { newVal in
                                    vm.settings.vlmModelID = newVal
                                    try? vm.settings.save()
                                }
                            )) {
                                ForEach(cachedModels, id: \.self) { m in
                                    Text(m.components(separatedBy: "/").last ?? m).tag(m)
                                }
                                if !cachedModels.contains(vm.settings.vlmModelID) {
                                    Text(vm.settings.vlmModelID).tag(vm.settings.vlmModelID)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        }

                        SafePromptTextView(
                            text: $vm.specNaturalLanguageInput,
                            placeholder: "Describe what you want (and what to avoid), e.g. 'Retro sci-fi oil painting of a gunner woman with freckles and a side braid inside a clear glass bubble dome. Avoid CGI sheen or distorted hands.'",
                            font: .systemFont(ofSize: 12)
                        )
                        .frame(height: 82)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                        HStack(spacing: 6) {
                            Button {
                                vm.extractSpecFromNaturalLanguage(merge: true)
                            } label: {
                                if vm.isExtractingSpec {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Label("Add Requirements", systemImage: "text.badge.plus")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isExtractingSpec || vm.specNaturalLanguageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button("Replace Full Spec") {
                                vm.extractSpecFromNaturalLanguage(merge: false)
                            }
                            .controlSize(.small)
                            .disabled(vm.isExtractingSpec || vm.specNaturalLanguageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(4)
                }

                if let spec = vm.activeProject?.draft.specDocument {
                    DisclosureGroup("Spec Metadata (\(spec.title))", isExpanded: $showMetadataDetails) {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Spec Title", text: Binding(
                                get: { spec.title },
                                set: { v in vm.mutateActiveProject { $0.draft.specDocument.title = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.weight(.semibold))

                            labeledSpecEditor("Creative Brief", text: Binding(
                                get: { spec.brief },
                                set: { v in vm.mutateActiveProject { $0.draft.specDocument.brief = v } }
                            ), height: 48)

                            labeledSpecEditor("Style & Medium", text: Binding(
                                get: { spec.styleNotes },
                                set: { v in vm.mutateActiveProject { $0.draft.specDocument.styleNotes = v } }
                            ), height: 38)

                            labeledSpecEditor("Composition & Lighting", text: Binding(
                                get: { spec.compositionNotes },
                                set: { v in vm.mutateActiveProject { $0.draft.specDocument.compositionNotes = v } }
                            ), height: 38)
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                    GroupBox("Feature Checklist (\(spec.requirements.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(spec.requirements) { req in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(req.isNegativeConstraint ? "AVOID" : req.priority.rawValue.prefix(4).uppercased())
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 2)
                                        .background(
                                            (req.isNegativeConstraint ? Color.red : (req.priority == .critical ? Color.orange : Color.blue)).opacity(0.2),
                                            in: RoundedRectangle(cornerRadius: 4)
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(req.category.rawValue)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                        Text(req.description)
                                            .font(.caption)
                                    }
                                    Spacer()
                                    Button {
                                        vm.mutateActiveProject { p in
                                            p.draft.specDocument.requirements.removeAll { $0.id == req.id }
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(6)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }

                            Divider()

                            TextField("Add feature requirement (e.g. clear glass bubble dome)...", text: $newReqText)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit { addRequirement() }

                            HStack(spacing: 6) {
                                Picker("Category", selection: $newReqCategory) {
                                    ForEach(RequirementCategory.allCases) { c in
                                        Text(c.rawValue).tag(c)
                                    }
                                }
                                .labelsHidden()
                                .controlSize(.small)

                                Picker("Priority", selection: $newReqPriority) {
                                    ForEach(RequirementPriority.allCases) { p in
                                        Text(p.rawValue).tag(p)
                                    }
                                }
                                .labelsHidden()
                                .controlSize(.small)

                                Toggle("Avoid", isOn: $newReqAvoid)
                                    .toggleStyle(.checkbox)
                                    .font(.caption2)

                                Button("Add") { addRequirement() }
                                    .controlSize(.small)
                            }
                        }
                        .padding(4)
                    }

                    HStack(spacing: 8) {
                        Button {
                            vm.draftPromptFromSpec()
                        } label: {
                            Label("Draft Prompt", systemImage: "text.badge.plus")
                        }
                        .controlSize(.small)

                        Button {
                            vm.verifySelectedImageAgainstSpec()
                        } label: {
                            if vm.isVerifyingSpec {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("Verify Image", systemImage: "checkmark.shield")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(vm.isVerifyingSpec || vm.selectedGeneration == nil)
                    }

                    // Latest Post-Build Verification Report
                    if let report = vm.selectedGeneration?.verificationReports.first {
                        GroupBox("Verification Report (\(report.passCount)/\(report.verdicts.count) Passed)") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Model: \(report.modelID.components(separatedBy: "/").last ?? report.modelID)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if report.verdicts.contains(where: { $0.status != .pass && !$0.suggestedPromptFix.isEmpty }) {
                                        Button("Apply Fixes to Prompt") {
                                            vm.appendVerificationFixesToPrompt(report)
                                        }
                                        .controlSize(.mini)
                                    }
                                }

                                Text(report.summary)
                                    .font(.caption)
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))

                                ForEach(report.verdicts) { v in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Image(systemName: statusIcon(v.status))
                                                .foregroundStyle(statusColor(v.status))
                                            Text(v.requirementText)
                                                .font(.caption.weight(.semibold))
                                        }
                                        if !v.observedEvidence.isEmpty {
                                            Text("Observed: \(v.observedEvidence)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if !v.suggestedPromptFix.isEmpty && v.status != .pass {
                                            Text("Fix: \(v.suggestedPromptFix)")
                                                .font(.caption2)
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(statusColor(v.status).opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                            .padding(4)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func addRequirement() {
        let trimmed = newReqText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let req = SpecRequirement(
            category: newReqAvoid ? .avoid : newReqCategory,
            priority: newReqPriority,
            description: trimmed,
            isNegativeConstraint: newReqAvoid
        )
        vm.mutateActiveProject { $0.draft.specDocument.requirements.append(req) }
        newReqText = ""
    }

    private func exportSpecMarkdown() {
        guard let spec = vm.activeProject?.draft.specDocument else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(spec.title.replacingOccurrences(of: "/", with: "-")).md"
        if panel.runModal() == .OK, let url = panel.url {
            try? spec.toMarkdown().write(to: url, atomically: true, encoding: .utf8)
            vm.showStatus("Exported visual spec Markdown")
        }
    }

    private func labeledSpecEditor(_ title: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            SafePromptTextView(
                text: text,
                placeholder: title,
                font: .systemFont(ofSize: 11.5)
            )
            .id("spec-\(title)-\(vm.activeProjectId?.uuidString ?? "none")")
            .frame(height: height)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.22)))
        }
    }

    private func statusIcon(_ status: VerificationStatus) -> String {
        switch status {
        case .pass: return "checkmark.circle.fill"
        case .partial: return "exclamationmark.circle.fill"
        case .fail: return "xmark.circle.fill"
        case .uncertain: return "questionmark.circle.fill"
        }
    }

    private func statusColor(_ status: VerificationStatus) -> Color {
        switch status {
        case .pass: return .green
        case .partial: return .orange
        case .fail: return .red
        case .uncertain: return .secondary
        }
    }
}

// MARK: - Extension 3: Interactive Pose Control Studio

public struct PoseStudioPanel: View {
    @Bindable var vm: StudioViewModel
    @State private var draggedJoint: PoseJointKind?

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Pose Studio", systemImage: "figure.walk.motion")
                        .font(.headline)
                    Spacer()
                    Menu("Presets") {
                        ForEach(PoseEngine.presets) { preset in
                            Button(preset.name) {
                                vm.mutateActiveProject { $0.draft.poseDocument = preset.document }
                            }
                        }
                    }
                    .controlSize(.small)
                }

                // Interactive 2D Skeleton Canvas
                if let pose = vm.activeProject?.draft.poseDocument {
                    GeometryReader { geo in
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.black)

                            if vm.poseOverlayOnSelectedImage,
                               let sel = vm.selectedGeneration,
                               let nsImg = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: sel)) {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .scaledToFit()
                                    .opacity(0.35)
                            }

                            // Bones
                            Canvas { context, size in
                                for bone in PoseEngine.bones {
                                    guard let a = pose.point(for: bone.from),
                                          let b = pose.point(for: bone.to) else { continue }
                                    var path = Path()
                                    path.move(to: CGPoint(x: a.x * size.width, y: a.y * size.height))
                                    path.addLine(to: CGPoint(x: b.x * size.width, y: b.y * size.height))
                                    context.stroke(
                                        path,
                                        with: .color(Color(red: bone.r, green: bone.g, blue: bone.b)),
                                        style: StrokeStyle(lineWidth: 4, lineCap: .round)
                                    )
                                }
                            }

                            // Draggable Joint Handles
                            ForEach(pose.joints, id: \.kind) { joint in
                                let pt = CGPoint(x: joint.x * geo.size.width, y: joint.y * geo.size.height)
                                Circle()
                                    .fill(draggedJoint == joint.kind ? Color.yellow : Color.white)
                                    .frame(width: 11, height: 11)
                                    .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                                    .position(pt)
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                draggedJoint = joint.kind
                                                let nx = Double(value.location.x / max(1, geo.size.width))
                                                let ny = Double(value.location.y / max(1, geo.size.height))
                                                vm.mutateActiveProject { p in
                                                    p.draft.poseDocument.setPoint(joint.kind, x: nx, y: ny)
                                                }
                                            }
                                            .onEnded { _ in
                                                draggedJoint = nil
                                            }
                                    )
                                    .help(joint.kind.rawValue)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.35)))
                    }
                    .aspectRatio(1, contentMode: .fit)

                    Toggle("Trace over selected image", isOn: $vm.poseOverlayOnSelectedImage)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    GroupBox("Camera, Framing & Gaze") {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Framing (e.g. full-body shot)", text: Binding(
                                get: { pose.framing },
                                set: { v in vm.mutateActiveProject { $0.draft.poseDocument.framing = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                            TextField("Camera angle (e.g. low-angle three-quarter)", text: Binding(
                                get: { pose.cameraAngle },
                                set: { v in vm.mutateActiveProject { $0.draft.poseDocument.cameraAngle = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                            TextField("Gaze / head turn", text: Binding(
                                get: { pose.gazeDirection },
                                set: { v in vm.mutateActiveProject { $0.draft.poseDocument.gazeDirection = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        }
                        .padding(4)
                    }

                    // Compiled Anatomical Pose Description
                    let compiled = PoseEngine.compilePoseDescription(from: pose)
                    let layoutObjectRegions = (vm.activeProject?.draft.layoutDocument.regions ?? [])
                        .filter { $0.elementKind == .object && $0.depth != .negativeSpace }
                    GroupBox("Compiled Pose Prompt") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(compiled)
                                .font(.caption)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 6) {
                                Button {
                                    vm.insertPoseDescriptionIntoPrompt()
                                } label: {
                                    Label("Insert into Prompt", systemImage: "text.insert")
                                }
                                .controlSize(.small)

                                if !layoutObjectRegions.isEmpty {
                                    Menu {
                                        ForEach(layoutObjectRegions) { reg in
                                            Button(reg.label) {
                                                vm.insertPoseDescriptionIntoLayoutRegion(id: reg.id)
                                            }
                                        }
                                    } label: {
                                        Label("Send to Layout Box", systemImage: "square.grid.2x2")
                                    }
                                    .controlSize(.small)
                                    .help("Embeds this pose inside a Layout Studio box caption (and recompiles MOSS JSON automatically)")
                                }
                            }
                        }
                        .padding(4)
                    }

                    // Reference Guide Export (for Qwen 2.1 Moodboard / ControlNet)
                    GroupBox("Pose Reference Image") {
                        VStack(alignment: .leading, spacing: 8) {
                            if !vm.isActiveModelKontextCapable {
                                Text("Note: \(vm.activeProject?.draft.recipe.modelDisplayName ?? "This model") is T2I-only and ignores pose PNG references. Use Pose Text / Layout Box above (or switch to Qwen 2.1).")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Picker("Render Style", selection: $vm.poseRenderStyle) {
                                ForEach(PoseRenderStyle.allCases) { style in
                                    Text(style.rawValue).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)

                            Button {
                                vm.exportPoseGuideToReferences()
                            } label: {
                                Label("Send Pose PNG to References", systemImage: "photo.badge.plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(4)
                    }
                }
            }
            .padding(12)
        }
    }
}
