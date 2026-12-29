import AppKit
import StudioCore
import StudioEngine
import StudioExtensions
import SwiftUI
import UniformTypeIdentifiers

public struct CanvasWorkspaceView: View {
    @Bindable var vm: StudioViewModel
    @State private var showNegativePrompt = false
    @State private var showPromptHistory = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var splitRatio: CGFloat = 0.5
    @State private var useSplitWipe = false

    // Resizable & collapsible Prompt Editor <-> Canvas split
    @State private var isPromptExpanded = true
    @State private var promptEditorHeight: CGFloat = 135
    @State private var dragStartHeight: CGFloat? = nil
    @State private var isHoveringDivider = false

    // String-backed Seed editor so pasting/typing concrete seeds works effortlessly
    @State private var seedFieldText: String = ""
    @State private var isSyncingSeedField: Bool = false
    @FocusState private var isSeedFieldFocused: Bool

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top Mode & Status Bar
            HStack(spacing: 12) {
                Picker("Workspace Mode", selection: $vm.centerMode) {
                    ForEach(CenterWorkspaceMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 390)

                Spacer()

                if let selected = vm.selectedGeneration, vm.centerMode == .canvas {
                    HStack(spacing: 8) {
                        Text(selected.sequenceCode)
                            .fontWeight(.semibold)
                            .foregroundStyle(selected.annotation.isRejected ? .red : .primary)
                        Text("•")
                        Text("\(String(selected.recipe.width))×\(String(selected.recipe.height))")
                        Text("•")
                        Text("Seed \(String(selected.recipe.seed))")
                        Text("•")
                        Text(String(format: "%.1fs", selected.durationSeconds))
                    }
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                if vm.centerMode == .canvas {
                    if let selected = vm.selectedGeneration {
                        Button {
                            vm.openInEditStudio(selected)
                        } label: {
                            Label("Edit", systemImage: "pencil.and.outline")
                                .font(.caption)
                        }
                        .controlSize(.small)
                        .help("Open this image in Qwen Edit Studio with red-box/circle markup & Before/After comparison")
                    }

                    HStack(spacing: 4) {
                        Button { zoomScale = max(0.25, zoomScale - 0.25) } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .help("Zoom out")
                        Button { zoomScale = 1.0 } label: {
                            Text("\(Int(zoomScale * 100))%").font(.caption.monospacedDigit())
                        }
                        .buttonStyle(.borderless)
                        .help("Reset zoom to Fit (100%)")
                        Button { zoomScale = min(5.0, zoomScale + 0.25) } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .help("Zoom in")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Main Viewport
            ZStack {
                Color(nsColor: .underPageBackgroundColor)

                switch vm.centerMode {
                case .canvas:
                    canvasStageView
                case .edit:
                    EditWorkspaceView(vm: vm)
                case .compare:
                    compareStageView
                case .matrix:
                    BatchMatrixView(vm: vm)
                }

                // Live Generation Progress Overlay + Live Denoising Preview
                if vm.isGenerating {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(vm.currentProgress?.stage ?? "Generating...")
                                        .font(.caption.weight(.semibold))
                                    if vm.batchQueueRemaining > 1 {
                                        Text("(\(vm.batchQueueRemaining) remaining)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let frac = vm.currentProgress?.fraction {
                                    ProgressView(value: frac)
                                        .frame(width: 220)
                                }
                                if let log = vm.currentProgress?.logLine, !log.isEmpty {
                                    Text(log)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Button("Cancel", role: .destructive) {
                                vm.cancelGeneration()
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .shadow(radius: 6)
                        .padding(.top, 12)

                        if let preview = vm.livePreviewImage {
                            VStack(spacing: 4) {
                                Image(nsImage: preview)
                                    .resizable()
                                    .interpolation(.medium)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 320, maxHeight: 320)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.6), lineWidth: 1.5))
                                Text("Live Preview · \(vm.currentProgress?.stage ?? "Denoising")")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .shadow(radius: 8)
                        }
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // MARK: - Reference Images / Moodboard Strip
            if vm.centerMode == .canvas {
                referenceTrayView
            }

            // MARK: - Draggable & Collapsible Split Handle (Canvas <-> Prompt Editor)
            promptSplitDivider

            // MARK: - Docked Prompt Composer (SafePromptTextView + Concrete Seed Bar)
            promptComposerView
        }
        .onAppear {
            syncSeedFieldFromModel()
        }
        .onChange(of: vm.activeProject?.draft.recipe.seed) { _, _ in
            if !isSeedFieldFocused {
                syncSeedFieldFromModel()
            }
        }
        .onChange(of: vm.activeProjectId) { _, _ in
            syncSeedFieldFromModel()
        }
    }

    private func syncSeedFieldFromModel() {
        if let seed = vm.activeProject?.draft.recipe.seed {
            isSyncingSeedField = true
            seedFieldText = String(seed)
            isSyncingSeedField = false
        }
    }

    private var promptSplitDivider: some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.45))
                .frame(height: 1)

            HStack(spacing: 10) {
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 36, height: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(height: 10)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering && !isHoveringDivider {
                isHoveringDivider = true
                NSCursor.resizeUpDown.push()
            } else if !hovering && isHoveringDivider {
                isHoveringDivider = false
                NSCursor.pop()
            }
        }
        .onDisappear {
            if isHoveringDivider {
                isHoveringDivider = false
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartHeight == nil {
                        dragStartHeight = isPromptExpanded ? promptEditorHeight : 60
                    }
                    let proposed = (dragStartHeight ?? promptEditorHeight) - value.translation.height
                    if proposed < 56 {
                        isPromptExpanded = false
                    } else {
                        isPromptExpanded = true
                        promptEditorHeight = max(72, min(460, proposed))
                    }
                }
                .onEnded { _ in
                    dragStartHeight = nil
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.18)) {
                isPromptExpanded.toggle()
            }
        }
        .help("Drag up/down to resize prompt editor vs canvas, or double-click to collapse/expand")
    }

    // MARK: - Canvas Stage
    @ViewBuilder
    private var canvasStageView: some View {
        if let record = vm.selectedGeneration,
           let nsImage = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: record)) {
            GeometryReader { viewport in
                let pad: CGFloat = 20
                let availSize = CGSize(
                    width: max(100, viewport.size.width - pad * 2),
                    height: max(100, viewport.size.height - pad * 2)
                )
                let baseFit = EditMarkupRenderer.aspectFitRect(
                    imageSize: nsImage.size,
                    containerSize: availSize
                ).size
                let zoomedW = max(1, (baseFit.width * zoomScale).rounded())
                let zoomedH = max(1, (baseFit.height * zoomScale).rounded())
                let contentW = max(viewport.size.width, zoomedW + pad * 2)
                let contentH = max(viewport.size.height, zoomedH + pad * 2)

                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    ZStack {
                        Image(nsImage: nsImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: zoomedW, height: zoomedH)
                            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                    }
                    .frame(width: contentW, height: contentH)
                }
            }
        } else {
            VStack(spacing: 14) {
                if let logo = StudioBranding.loadLogoImage() {
                    Image(nsImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 148, height: 148)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
                } else {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 42))
                        .foregroundStyle(.tertiary)
                }
                Text(vm.activeProject?.name ?? StudioBranding.appName)
                    .font(.title3.weight(.semibold))
                Text("Craft your prompt below, or draft from an Image Spec, and press ⌘↩ to generate.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                if let health = vm.backendHealth {
                    Label(health.message, systemImage: health.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(health.isReady ? .green : .orange)
                        .padding(.top, 4)
                }
                if vm.modelCatalog.models.isEmpty {
                    Button("Configure Models Folder…") {
                        vm.showSettingsSheet = true
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                }
            }
            .padding(24)
        }
    }

    // MARK: - Reference Moodboard Tray
    private var referenceTrayView: some View {
        let refs = vm.activeProject?.draft.recipe.referenceImages ?? []
        let hasCanvas = refs.contains { $0.role == .canvas }
        let hasMoodboard = refs.contains { $0.role != .canvas }
        let strength = vm.activeProject?.draft.recipe.strength ?? 1.0
        let supportsKontext = vm.isActiveModelKontextCapable

        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Label("References", systemImage: "photo.on.rectangle.angled")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if !refs.isEmpty {
                    let orderedRefs = GenerationRecipe.canonicalOrderedReferences(refs)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(orderedRefs.enumerated()), id: \.element.id) { idx, ref in
                                HStack(spacing: 5) {
                                    Text("Img \(idx + 1)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 2)
                                        .background(
                                            (idx == 0 ? Color.accentColor : Color.secondary).opacity(0.22),
                                            in: RoundedRectangle(cornerRadius: 4)
                                        )
                                        .help(idx == 0
                                              ? "Image 1 (Primary base image when aspect ratio matches output)"
                                              : "Image \(idx + 1) (Reference / Moodboard donor image)")

                                    if let projId = vm.activeProject?.id {
                                        AsyncLocalThumbnail(
                                            url: vm.projectStore.referenceURL(projectId: projId, filename: ref.filename),
                                            size: 28
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ref.label)
                                            .font(.caption2.weight(.medium))
                                            .lineLimit(1)
                                            .frame(maxWidth: 120, alignment: .leading)
                                        HStack(spacing: 4) {
                                            Menu {
                                                ForEach(ReferenceImageRef.ReferenceRole.allCases, id: \.self) { roleOption in
                                                    Button {
                                                        vm.setReferenceRole(id: ref.id, role: roleOption)
                                                    } label: {
                                                        if ref.role == roleOption {
                                                            Label(roleOption.rawValue, systemImage: "checkmark")
                                                        } else {
                                                            Text(roleOption.rawValue)
                                                        }
                                                    }
                                                }
                                            } label: {
                                                Text(ref.role.rawValue)
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(
                                                        (ref.role == .canvas ? Color.blue : (ref.role == .moodboard ? Color.purple : Color.teal)).opacity(0.22),
                                                        in: RoundedRectangle(cornerRadius: 3)
                                                    )
                                            }
                                            .menuStyle(.borderlessButton)
                                            .fixedSize()
                                            .help("Choose exact engine role: Canvas (img2img/inpaint), Moodboard (shuffle), or ControlNet hint (Pose/Depth/Canny/Scribble)")

                                            if ref.role != .canvas {
                                                Menu {
                                                    ForEach([0.25, 0.5, 0.75, 1.0, 1.25, 1.5], id: \.self) { w in
                                                        Button(String(format: "Weight %.2f", w)) {
                                                            vm.setReferenceWeight(id: ref.id, weight: w)
                                                        }
                                                    }
                                                } label: {
                                                    Text(String(format: "w=%.2f", ref.weight))
                                                        .font(.system(size: 9, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                                .menuStyle(.borderlessButton)
                                                .fixedSize()
                                                .help("Adjust reference hint weight sent to gRPC engine")
                                            }
                                        }
                                    }
                                    if orderedRefs.count > 1 {
                                        VStack(spacing: 1) {
                                            Button {
                                                vm.moveReferenceImage(id: ref.id, direction: -1)
                                            } label: {
                                                Image(systemName: "chevron.left")
                                                    .font(.system(size: 8, weight: .bold))
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(idx == 0)
                                            .help("Move earlier (toward Image 1 / Base)")

                                            Button {
                                                vm.moveReferenceImage(id: ref.id, direction: 1)
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 8, weight: .bold))
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(idx == orderedRefs.count - 1)
                                            .help("Move later (toward Moodboard donor)")
                                        }
                                    }
                                    Button {
                                        vm.removeReferenceImage(id: ref.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                } else {
                    Text("None attached (add Canvas for img2img or Moodboard for Qwen 2.1)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }

                Spacer(minLength: 4)

                Button {
                    vm.studioImagePickerPurpose = .referenceTray
                    vm.showStudioImagePickerSheet = true
                } label: {
                    Label("From Studio", systemImage: "photo.stack")
                        .font(.caption)
                }
                .controlSize(.small)
                .help("Pick any generated image from any project in Adam's Studio for your Moodboard or Canvas")

                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png, .jpeg, .tiff]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        let defaultRole: ReferenceImageRef.ReferenceRole = supportsKontext ? .moodboard : .canvas
                        for url in panel.urls {
                            vm.addReferenceImage(from: url, role: defaultRole)
                        }
                    }
                } label: {
                    Label("From File", systemImage: "plus")
                        .font(.caption)
                }
                .controlSize(.small)

                if vm.selectedGeneration != nil {
                    Button(supportsKontext ? "Current → Moodboard" : "Current → Canvas") {
                        vm.sendSelectedGenerationToReferences(role: supportsKontext ? .moodboard : .canvas)
                    }
                    .controlSize(.small)
                }
            }

            // Self-Seed Collision Advisory Banner (prevents same-model fixed-point collapse)
            if let collidingLabel = vm.selfSeedCollisionSourceLabel {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption2)
                    Text(vm.settings.autoBumpSeedOnSelfCollision
                         ? "Locked seed matches \(collidingLabel) on the same model — Adam's Studio will auto-bump seed (+1) on generate to prevent fixed-point lockup."
                         : "Locked seed matches \(collidingLabel) on the same model — reusing the exact seed can lock onto the input image.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button("Bump Seed (+1)") {
                        vm.bumpSeed()
                    }
                    .controlSize(.mini)
                    Spacer()
                }
                .padding(.top, 2)
            }

            // Contextual compatibility hints so references behave predictably
            if hasCanvas && strength >= 0.99 && !supportsKontext {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                    Text("Canvas attached, but Strength is 1.00 (100% noise ignores the canvas image).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button("Set Strength 0.75") {
                        vm.mutateActiveProject { $0.draft.recipe.strength = 0.75 }
                    }
                    .controlSize(.mini)
                    Spacer()
                }
                .padding(.top, 2)
            } else if hasMoodboard && !supportsKontext {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                    Text("\(vm.activeProject?.draft.recipe.modelDisplayName ?? "This model") ignores Moodboard refs. Click the role badge to switch to Canvas (img2img) or switch to Qwen Image 2.1.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.top, 2)
            } else if supportsKontext && (hasMoodboard || hasCanvas) && strength < 0.99 {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                    Text("Strength < 1.00 skips early steps in Qwen 2.1 Turbo and clones Image 1. Keep Strength at 1.00 for Qwen edits.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button("Fix: Set 1.00") {
                        vm.mutateActiveProject { $0.draft.recipe.strength = 1.0 }
                    }
                    .controlSize(.mini)
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.85))
    }

    // MARK: - Side-by-Side Comparison & Recipe Diff Stage
    private var compareStageView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Baseline (A):")
                    .font(.caption.weight(.semibold))
                Picker("Baseline", selection: Binding(
                    get: { vm.activeProject?.draft.baselineGenerationId },
                    set: { id in vm.mutateActiveProject { $0.draft.baselineGenerationId = id } }
                )) {
                    ForEach(vm.activeProject?.generations ?? []) { rec in
                        Text("\(rec.displayTitle) (Seed \(String(rec.recipe.seed)))").tag(Optional(rec.id))
                    }
                }
                .frame(maxWidth: 230)

                Text("Candidate (B):")
                    .font(.caption.weight(.semibold))
                Picker("Candidate", selection: Binding(
                    get: { vm.activeProject?.draft.comparisonGenerationId ?? vm.activeProject?.draft.selectedGenerationId },
                    set: { id in vm.mutateActiveProject { $0.draft.comparisonGenerationId = id } }
                )) {
                    ForEach(vm.activeProject?.generations ?? []) { rec in
                        Text("\(rec.displayTitle) (Seed \(String(rec.recipe.seed)))").tag(Optional(rec.id))
                    }
                }
                .frame(maxWidth: 230)

                Spacer()
                Toggle("Split Wipe", isOn: $useSplitWipe)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))

            if let left = vm.baselineGeneration, let right = vm.comparisonGeneration {
                if useSplitWipe {
                    if let imgA = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: left)),
                       let imgB = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: right)) {
                        SplitWipeComparisonView(
                            leftImage: imgA,
                            rightImage: imgB,
                            leftLabel: "A · \(left.sequenceCode)",
                            rightLabel: "B · \(right.sequenceCode)",
                            splitRatio: $splitRatio
                        )
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                    }
                } else {
                    HStack(spacing: 12) {
                        compareCard(label: "A · Baseline", record: left)
                        compareCard(label: "B · Candidate", record: right)
                    }
                    .padding(12)
                }

                Divider()

                // Parameter & Prompt Diff Table
                let diffs = left.recipe.diff(against: right.recipe)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(
                                diffs.isEmpty ? "Recipes are identical" : "Recipe Differences (\(diffs.count))",
                                systemImage: diffs.isEmpty ? "checkmark.seal.fill" : "arrow.left.arrow.right"
                            )
                            .font(.caption.weight(.semibold))
                            Spacer()
                        }
                        ForEach(diffs) { d in
                            HStack(alignment: .top, spacing: 8) {
                                Text(d.field)
                                    .font(.caption2.weight(.semibold))
                                    .frame(width: 95, alignment: .leading)
                                Text(d.leftValue)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(3)
                                Text("→")
                                    .foregroundStyle(.tertiary)
                                Text(d.rightValue)
                                    .font(.caption2.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(3)
                            }
                            .padding(6)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 165)
            } else {
                Spacer()
                Text("Generate at least two images to compare recipes and outputs side-by-side.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func compareCard(label: String, record: GenerationRecord) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text("\(label): \(record.displayTitle)")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("Seed \(String(record.recipe.seed))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let img = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: record)) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom Prompt Composer
    private var promptComposerView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isPromptExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isPromptExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(isPromptExpanded ? "Collapse Prompt Editor" : "Expand Prompt Editor")

                Label(promptHeaderTitle, systemImage: "text.alignleft")
                    .font(.caption.weight(.semibold))

                if let promptText = vm.activeProject?.draft.recipe.prompt {
                    let words = promptText.split { $0.isWhitespace || $0.isNewline }.count
                    Text("\(words) words · \(promptText.count) chars")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    showPromptHistory.toggle()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showPromptHistory) {
                    promptHistoryPopover
                }

                if isPromptExpanded {
                    Toggle("Negative", isOn: $showNegativePrompt)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }

                Spacer()

                // Concrete Seed Controls (supports direct typing, Cmd+V pasting, auto-lock, and clipboard button)
                HStack(spacing: 4) {
                    Text("Seed:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField("Seed", text: $seedFieldText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospacedDigit())
                        .frame(width: 112)
                        .focused($isSeedFieldFocused)
                        .onChange(of: seedFieldText) { _, newValue in
                            if !isSyncingSeedField, isSeedFieldFocused, let parsed = SeedGenerator.parseSeed(from: newValue) {
                                vm.mutateActiveProject { p in
                                    p.draft.recipe.seed = parsed
                                    p.draft.seedLocked = true
                                }
                            }
                        }
                        .onSubmit {
                            if vm.applySeedText(seedFieldText, autoLock: true) {
                                syncSeedFieldFromModel()
                                if let seed = vm.activeProject?.draft.recipe.seed {
                                    vm.showStatus("Seed locked to \(String(seed))")
                                }
                            } else {
                                syncSeedFieldFromModel()
                            }
                        }

                    Button {
                        vm.pasteSeedFromClipboard()
                        syncSeedFieldFromModel()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)
                    .help("Paste seed from clipboard and lock it")

                    Button {
                        vm.mutateActiveProject { $0.draft.seedLocked.toggle() }
                    } label: {
                        Image(systemName: (vm.activeProject?.draft.seedLocked ?? false) ? "lock.fill" : "lock.open")
                            .foregroundStyle((vm.activeProject?.draft.seedLocked ?? false) ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help((vm.activeProject?.draft.seedLocked ?? false)
                          ? "Seed Locked: will reuse this exact concrete seed"
                          : "Seed Unlocked: generates a fresh concrete seed and saves it before running")

                    Button {
                        let fresh = SeedGenerator.resolve(locked: false, currentSeed: 0)
                        vm.mutateActiveProject { $0.draft.recipe.seed = fresh }
                        isSyncingSeedField = true
                        seedFieldText = String(fresh)
                        isSyncingSeedField = false
                    } label: {
                        Image(systemName: "die.face.5")
                    }
                    .buttonStyle(.borderless)
                    .help("Roll a concrete random seed now")
                }

                Button {
                    vm.generateSingle()
                } label: {
                    let isEditReady = vm.centerMode == .edit && (vm.activeProject?.draft.editSession.hasSource ?? false)
                    Label(
                        vm.isGenerating ? "Running..." : (isEditReady ? "Generate Edit" : "Generate"),
                        systemImage: isEditReady ? "wand.and.stars" : "sparkles"
                    )
                    .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(vm.isGenerating || isMissingRequiredLockMask)
                .help(isMissingRequiredLockMask
                      ? "Draw a shaded mask region on the Before image first (or switch to Edit with Box)"
                      : "Generate image (⌘↩)")
            }

            if isPromptExpanded {
                SafePromptTextView(
                    text: Binding(
                        get: { vm.activeProject?.draft.recipe.prompt ?? "" },
                        set: { newVal in vm.mutateActiveProject { $0.draft.recipe.prompt = newVal } }
                    ),
                    placeholder: promptPlaceholderText,
                    onCommandReturn: { vm.generateSingle() }
                )
                .id("prompt-\(vm.activeProjectId?.uuidString ?? "none")")
                .frame(height: promptEditorHeight)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22)))

                if showNegativePrompt {
                    SafePromptTextView(
                        text: Binding(
                            get: { vm.activeProject?.draft.recipe.negativePrompt ?? "" },
                            set: { newVal in vm.mutateActiveProject { $0.draft.recipe.negativePrompt = newVal } }
                        ),
                        placeholder: "Negative prompt (optional)...",
                        font: .systemFont(ofSize: 12)
                    )
                    .id("neg-\(vm.activeProjectId?.uuidString ?? "none")")
                    .frame(height: 46)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22)))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, isPromptExpanded ? 10 : 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var isMissingRequiredLockMask: Bool {
        guard vm.centerMode == .edit,
              let session = vm.activeProject?.draft.editSession,
              session.hasSource else { return false }
        return session.editMode == .lockOutside && session.shapes.isEmpty
    }

    private var promptHeaderTitle: String {
        guard vm.centerMode == .edit,
              let session = vm.activeProject?.draft.editSession,
              session.hasSource else {
            return "Prompt"
        }
        return session.editMode == .lockOutside
            ? "Edit Command (Outside Locked)"
            : "Edit Command"
    }

    private var promptPlaceholderText: String {
        guard vm.centerMode == .edit,
              let session = vm.activeProject?.draft.editSession,
              session.hasSource else {
            return "Describe your image..."
        }
        if session.editMode == .lockOutside {
            return "Write an edit command naming what to change (e.g. 'Replace the purple helmet with a floating metallic green helmet tilted right')..."
        }
        if let first = session.shapes.first {
            return "Write an edit command (e.g. 'Inside the \(first.qwenReferencePhrase), replace the purple helmet with a metallic green helmet tilted right')..."
        }
        return "Write an edit command (e.g. 'Change her flight jacket to crimson red')..."
    }

    private var promptHistoryPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompt Revision History")
                .font(.headline)
            if let history = vm.activeProject?.draft.promptHistory, !history.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(history) { rev in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(rev.timestamp, style: .time)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Restore") {
                                        vm.mutateActiveProject {
                                            $0.draft.recipe.prompt = rev.prompt
                                            $0.draft.recipe.negativePrompt = rev.negativePrompt
                                        }
                                        showPromptHistory = false
                                    }
                                    .controlSize(.mini)
                                }
                                Text(rev.prompt)
                                    .font(.caption)
                                    .lineLimit(3)
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            } else {
                Text("No previous prompt revisions in this project yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 380, height: 300)
    }
}
