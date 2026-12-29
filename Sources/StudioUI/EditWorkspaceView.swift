import AppKit
import StudioCore
import StudioEngine
import StudioExtensions
import SwiftUI
import UniformTypeIdentifiers

public enum EditMarkupTool: String, CaseIterable, Identifiable {
    case select = "Select"
    case rectangle = "Box"
    case ellipse = "Circle"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "square"
        case .ellipse: return "circle"
        }
    }
}

/// Simplified, zero-hidden-state Edit Studio:
/// - Two clear, separate modes:
///   1. `Replace Area`: Shaded purple mask, outside 100% locked pixel-for-pixel, inside replaced.
///   2. `Edit / Transform`: Crisp colored outlines for Qwen 2.1 instruction editing (or whole-image edits).
/// - Always-live Side-by-Side layout (Left = editable Before canvas, Right = live preview / latest After result)
///   with a one-click `Split Wipe` toggle — no tab-jumping and no disappearing toolbars.
/// - Always-visible `Sending:` transparency strip right above the prompt showing every image & mask dispatched.
public struct EditWorkspaceView: View {
    @Bindable var vm: StudioViewModel

    @State private var activeTool: EditMarkupTool = .rectangle
    @State private var activeColor: EditMarkupColor = .red
    @State private var strokeFraction: Double = 0.008
    @State private var selectedShapeId: UUID? = nil

    // Popover, Zoom & Split Wipe state
    @State private var showMaskOptionsPopover: Bool = false
    @State private var splitRatio: CGFloat = 0.5
    @State private var showOverlayOnSplitWipe: Bool = false
    @State private var editZoomScale: CGFloat = 1.0

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    private var session: ImageEditSession {
        vm.activeProject?.draft.editSession ?? ImageEditSession()
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Row 1: Source picker + Side-by-Side / Split Wipe view toggle
            editHeaderToolbar

            if session.hasSource {
                Divider()
                // Row 2: Two-mode toggle + shape tools + tucked Mask Options popover
                editControlsToolbar

                // Row 3: Plain-English expectation strip
                expectationStrip

                // Honest model & engine advisory banners whenever an actual capability mismatch exists
                if !vm.isActiveModelKontextCapable {
                    nonEditingModelBanner
                } else if vm.settings.engineBackendMode == .legacyCLI && session.editMode == .lockOutside {
                    legacyCLIMaskBanner
                }
            }

            Divider()

            // Main Stage
            ZStack {
                Color(nsColor: .underPageBackgroundColor)

                if let sourceURL = vm.editSourceImageURL,
                   let sourceImage = LocalImageCache.shared.fullImage(for: sourceURL) {
                    switch vm.editDisplayMode {
                    case .sideBySide:
                        sideBySideStage(sourceImage: sourceImage)
                    case .splitWipe:
                        splitWipeStage(sourceImage: sourceImage)
                    }
                } else {
                    emptySourceStage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Row 4: Zero-hidden-state "Sending:" transparency strip right above Prompt Composer
            if session.hasSource {
                Divider()
                sendingTransparencyStrip
            }
        }
        .onChange(of: vm.activeProjectId) { _, _ in
            selectedShapeId = nil
            showMaskOptionsPopover = false
            editZoomScale = 1.0
        }
    }

    // MARK: - Row 1: Top Workspace Bar
    private var editHeaderToolbar: some View {
        HStack(spacing: 8) {
            if session.hasSource {
                HStack(spacing: 5) {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(session.sourceLabel.isEmpty ? "Edit Source" : session.sourceLabel)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let dims = vm.editSourcePixelDimensions {
                        Text("(\(String(dims.width))×\(String(dims.height)))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            } else {
                Label("Edit Studio", systemImage: "pencil.and.outline")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Button {
                vm.studioImagePickerPurpose = .editSource
                vm.showStudioImagePickerSheet = true
            } label: {
                Label("From Studio", systemImage: "photo.stack")
                    .font(.caption)
            }
            .controlSize(.small)
            .help("Pick any generated image from any project as the Edit Source")

            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.png, .jpeg, .tiff]
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url {
                    vm.loadEditSource(from: url)
                }
            } label: {
                Label("From File", systemImage: "folder")
                    .font(.caption)
            }
            .controlSize(.small)

            if let sel = vm.selectedGeneration, sel.id != session.sourceGenerationId {
                Button("Use \(sel.sequenceCode)") {
                    vm.openInEditStudio(sel)
                }
                .controlSize(.small)
                .help("Load currently selected generation as the Edit Source")
            }

            if session.hasSource {
                Button("Match Size") {
                    vm.matchRecipeSizeToEditSource()
                }
                .controlSize(.small)
                .help("Set output width & height to match the Edit Source image")
            }

            Spacer()

            if session.hasSource {
                HStack(spacing: 4) {
                    Button {
                        stepEditZoom(zoomIn: false)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .disabled(editZoomScale <= 1.0)
                    .help("Zoom out")

                    Button {
                        editZoomScale = 1.0
                    } label: {
                        Text("\(Int((editZoomScale * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 38)
                    }
                    .buttonStyle(.borderless)
                    .help("Reset zoom to Fit (100%)")

                    Button {
                        stepEditZoom(zoomIn: true)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .disabled(editZoomScale >= 5.0)
                    .help("Zoom in to draw tight boxes and inspect details")
                }

                Divider().frame(height: 16)

                Picker("View", selection: $vm.editDisplayMode) {
                    ForEach(EditStageDisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 196)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Row 2: Two-Mode Bar + Shape Tools + Tucked Mask Options
    private var editControlsToolbar: some View {
        HStack(spacing: 8) {
            // The Two Clear Qwen 2.1 Edit Modes
            Picker("Edit Mode", selection: Binding(
                get: { session.editMode },
                set: { mode in
                    vm.mutateActiveProject { $0.draft.editSession.editMode = mode }
                    if mode != .lockOutside {
                        showMaskOptionsPopover = false
                    }
                }
            )) {
                Text("Edit with Box").tag(EditApplicationMode.editWithBox)
                Text("Lock Outside").tag(EditApplicationMode.lockOutside)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 224)
            .help("Edit with Box draws colored outlines on the image for Qwen 2.1; Lock Outside sends your clean image and freezes 100% of pixels outside the purple mask.")

            Divider().frame(height: 16)

            // Shape Tools
            Picker("Tool", selection: $activeTool) {
                ForEach(EditMarkupTool.allCases) { tool in
                    Label(tool.rawValue, systemImage: tool.systemImage).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 192)

            Divider().frame(height: 16)

            if session.editMode == .lockOutside {
                // Tucked-away Mask Options Popover (keeps main toolbar calm!)
                Button {
                    showMaskOptionsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                        Text("Mask Options")
                            .font(.caption)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .controlSize(.small)
                .popover(isPresented: $showMaskOptionsPopover, arrowEdge: .bottom) {
                    maskOptionsPopoverContent
                }
            } else {
                // Color Swatches + Stroke Thickness (only for Edit / Transform)
                HStack(spacing: 5) {
                    ForEach(EditMarkupColor.allCases) { color in
                        let isChosen = activeColor == color
                        Button {
                            activeColor = color
                            if let selId = selectedShapeId {
                                vm.updateEditMarkupShape(id: selId) { $0.color = color }
                            }
                        } label: {
                            Circle()
                                .fill(swiftUIColor(for: color))
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .stroke(Color.primary, lineWidth: isChosen ? 2 : 0)
                                        .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Outline color: \(color.displayName)")
                    }
                }

                Picker("Stroke", selection: $strokeFraction) {
                    Text("Thin").tag(0.005)
                    Text("Med").tag(0.008)
                    Text("Thick").tag(0.013)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 112)
                .onChange(of: strokeFraction) { _, newVal in
                    if let selId = selectedShapeId {
                        vm.updateEditMarkupShape(id: selId) { $0.strokeWidthFraction = newVal }
                    }
                }
            }

            Spacer()

            Button {
                vm.undoLastEditMarkupShape()
                if !session.shapes.contains(where: { $0.id == selectedShapeId }) {
                    selectedShapeId = nil
                }
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.borderless)
            .disabled(session.shapes.isEmpty)
            .help("Undo last region")

            Button("Clear") {
                vm.clearEditMarkupShapes()
                selectedShapeId = nil
            }
            .controlSize(.small)
            .disabled(session.shapes.isEmpty)
            .help("Remove all drawn regions")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var maskOptionsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Advanced Mask Options")
                .font(.caption.weight(.semibold))

            Divider()

            Toggle("Preserve Original Outside", isOn: Binding(
                get: { vm.activeProject?.draft.recipe.preserveOriginalAfterInpaint ?? true },
                set: { val in vm.mutateActiveProject { $0.draft.recipe.preserveOriginalAfterInpaint = val } }
            ))
            .toggleStyle(.checkbox)
            .font(.caption)

            Toggle("Invert Mask (replace outside)", isOn: Binding(
                get: { session.invertMask },
                set: { val in vm.mutateActiveProject { $0.draft.editSession.invertMask = val } }
            ))
            .toggleStyle(.checkbox)
            .font(.caption)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Mask Edge Blur")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f px", vm.activeProject?.draft.recipe.maskBlur ?? 1.5))
                        .font(.caption.monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { vm.activeProject?.draft.recipe.maskBlur ?? 1.5 },
                        set: { val in vm.mutateActiveProject { $0.draft.recipe.maskBlur = val } }
                    ),
                    in: 0...8,
                    step: 0.5
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Mask Outset")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(vm.activeProject?.draft.recipe.maskBlurOutset ?? 0) px")
                        .font(.caption.monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { Double(vm.activeProject?.draft.recipe.maskBlurOutset ?? 0) },
                        set: { val in vm.mutateActiveProject { $0.draft.recipe.maskBlurOutset = Int(val.rounded()) } }
                    ),
                    in: 0...32,
                    step: 2
                )
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    // MARK: - Row 3: Plain-English Expectation Strip
    private var expectationStrip: some View {
        let isLock = (session.editMode == .lockOutside)
        let isKontext = vm.isActiveModelKontextCapable
        let badgeColor: Color = isLock ? .purple : .red
        let badgeText = isLock
            ? ((vm.activeProject?.draft.recipe.preserveOriginalAfterInpaint ?? true) ? "Outside 100% Frozen" : "Masked Region")
            : "Qwen Visual Edit"
        let descText: String = {
            if isLock {
                if isKontext {
                    return "Focused masks auto-zoom via Crop & Stitch for crisp detail; wide or inverted masks use native per-step masking to keep subjects aligned across the border."
                }
                return "Sends your clean image and freezes 100% of pixels outside the purple mask. Write an edit command naming what to change."
            }
            return "Draws colored outlines onto the image so Qwen knows what to target. Write an edit command (e.g. 'Inside the red box, replace the purple helmet with...')."
        }()

        return HStack(spacing: 8) {
            Text(badgeText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(badgeColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(badgeColor.opacity(0.30), lineWidth: 1)
                )

            Text(descText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private var legacyCLIMaskBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("Lock Outside requires the Local Engine Server (gRPC). Legacy CLI ignores masks.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Switch to gRPC Server") {
                vm.settings.engineBackendMode = .grpcServer
                vm.saveSettings()
            }
            .controlSize(.mini)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.10))
    }

    private var nonEditingModelBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("\(vm.activeProject?.draft.recipe.modelDisplayName ?? "This model") is a Text-to-Image model — it cannot see your image, red boxes, or edit commands. Switch to Qwen Image 2.1 for image editing.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if vm.preferredKontextModel != nil {
                Button("Switch to Qwen 2.1") {
                    vm.switchToKontextModelForEditing()
                }
                .controlSize(.mini)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Empty Source Stage
    private var emptySourceStage: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("Edit Studio")
                .font(.title3.weight(.semibold))
            Text("Load an image to either Replace a shaded area (keeping the rest 100% frozen) or Edit / Transform with Qwen 2.1 red boxes — with permanent Before & After side-by-side.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 10) {
                if let sel = vm.selectedGeneration {
                    Button {
                        vm.openInEditStudio(sel)
                    } label: {
                        Label("Edit Selected (\(sel.sequenceCode))", systemImage: "pencil.and.outline")
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    vm.studioImagePickerPurpose = .editSource
                    vm.showStudioImagePickerSheet = true
                } label: {
                    Label("Pick From Studio...", systemImage: "photo.stack")
                }

                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png, .jpeg, .tiff]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        vm.loadEditSource(from: url)
                    }
                } label: {
                    Label("Open File...", systemImage: "folder")
                }
            }
        }
        .padding(24)
    }

    // MARK: - View 1 (Default): Permanent Side-by-Side (Left ALWAYS Editable, Right ALWAYS Live Result)
    private func sideBySideStage(sourceImage: NSImage) -> some View {
        HStack(spacing: 10) {
            // LEFT PANE: Always-Interactive Before Canvas
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text("Before · \(session.sourceLabel.isEmpty ? "Source" : session.sourceLabel)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(session.shapes.isEmpty ? "— drag to draw" : "— drag box to move")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(regionCountBadge)
                        .font(.caption2.monospaced())
                        .foregroundStyle(session.shapes.isEmpty && session.editMode == .lockOutside ? .orange : .secondary)
                }
                .padding(.horizontal, 6)

                GeometryReader { geo in
                    let pad: CGFloat = 8
                    let availSize = CGSize(
                        width: max(80, geo.size.width - pad * 2),
                        height: max(80, geo.size.height - pad * 2)
                    )
                    let baseFit = EditMarkupRenderer.aspectFitRect(
                        imageSize: sourceImage.size,
                        containerSize: availSize
                    ).size
                    let zoomedW = max(1, (baseFit.width * editZoomScale).rounded())
                    let zoomedH = max(1, (baseFit.height * editZoomScale).rounded())
                    let contentW = max(geo.size.width, zoomedW + pad * 2)
                    let contentH = max(geo.size.height, zoomedH + pad * 2)

                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        MarkupCanvasView(
                            sourceImage: sourceImage,
                            shapes: session.shapes,
                            selectedShapeId: selectedShapeId,
                            activeTool: activeTool,
                            activeColor: activeColor,
                            strokeWidthFraction: strokeFraction,
                            editMode: session.editMode,
                            invertMask: session.invertMask,
                            onSelectShape: { id in
                                selectedShapeId = id
                            },
                            onAddShape: { shape in
                                vm.addEditMarkupShape(shape)
                                selectedShapeId = shape.id
                            },
                            onUpdateShape: { updated in
                                vm.updateEditMarkupShape(id: updated.id) { target in
                                    target.x = updated.x
                                    target.y = updated.y
                                    target.width = updated.width
                                    target.height = updated.height
                                }
                            },
                            onDeleteShape: { id in
                                vm.removeEditMarkupShape(id: id)
                                if selectedShapeId == id { selectedShapeId = nil }
                            },
                            onMagnify: { delta in
                                editZoomScale = max(1.0, min(5.0, editZoomScale * (1.0 + delta)))
                            }
                        )
                        .frame(width: contentW, height: contentH)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // RIGHT PANE: Live Preview While Generating OR Latest After Result
            VStack(spacing: 4) {
                afterPaneHeader

                ZStack {
                    if vm.isGenerating {
                        liveGeneratingAfterPane
                    } else if let afterRecord = vm.selectedEditResultGeneration,
                              let afterImage = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: afterRecord)) {
                        GeometryReader { geo in
                            let pad: CGFloat = 8
                            let availSize = CGSize(
                                width: max(80, geo.size.width - pad * 2),
                                height: max(80, geo.size.height - pad * 2)
                            )
                            let baseFit = EditMarkupRenderer.aspectFitRect(
                                imageSize: afterImage.size,
                                containerSize: availSize
                            ).size
                            let zoomedW = max(1, (baseFit.width * editZoomScale).rounded())
                            let zoomedH = max(1, (baseFit.height * editZoomScale).rounded())
                            let contentW = max(geo.size.width, zoomedW + pad * 2)
                            let contentH = max(geo.size.height, zoomedH + pad * 2)

                            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                                ZStack {
                                    Image(nsImage: afterImage)
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: zoomedW, height: zoomedH)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
                                }
                                .frame(width: contentW, height: contentH)
                            }
                        }
                    } else {
                        emptyAfterPlaceholder
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var regionCountBadge: String {
        let count = session.shapes.count
        if count == 0 {
            return session.editMode == .lockOutside ? "Draw mask region" : "Whole image"
        }
        if session.editMode == .lockOutside {
            return count == 1 ? "1 mask region" : "\(count) mask regions"
        }
        return count == 1 ? "1 outline" : "\(count) outlines"
    }

    private var afterPaneHeader: some View {
        let results = vm.editResultGenerations
        return HStack(spacing: 6) {
            if vm.isGenerating {
                ProgressView()
                    .controlSize(.mini)
                Text(liveStageDescription)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button(role: .destructive) {
                    vm.cancelGeneration()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle.fill")
                        .font(.caption2)
                }
                .controlSize(.mini)
            } else if let afterRecord = vm.selectedEditResultGeneration {
                if results.count > 1 {
                    Picker("After", selection: Binding(
                        get: { afterRecord.id },
                        set: { id in vm.mutateActiveProject { $0.draft.editSession.selectedResultGenerationId = id } }
                    )) {
                        ForEach(results) { rec in
                            Text("After · \(rec.displayTitle) (\(String(format: "%.1fs", rec.durationSeconds)))").tag(rec.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(maxWidth: 210)
                } else {
                    Text("After · \(afterRecord.displayTitle)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(String(format: "%.1fs", afterRecord.durationSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    vm.promoteEditResultToSource(afterRecord)
                } label: {
                    Label("Use After as Source", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption2)
                }
                .controlSize(.mini)
                .help("Promote this result to the Left pane for another edit pass")

                if session.sourceGenerationId != nil {
                    Button("Compare") {
                        vm.mutateActiveProject { p in
                            p.draft.baselineGenerationId = session.sourceGenerationId
                            p.draft.comparisonGenerationId = afterRecord.id
                        }
                        vm.centerMode = .compare
                    }
                    .controlSize(.mini)
                    .help("Open Before vs After in the full Compare tab with Recipe Diff")
                }
            } else {
                Text("After · Result")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 6)
    }

    private var liveGeneratingAfterPane: some View {
        VStack(spacing: 12) {
            if let preview = vm.livePreviewImage {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                    .padding(8)
                    .overlay(alignment: .bottom) {
                        liveProgressPill
                            .padding(.bottom, 16)
                    }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.large)
                    liveProgressPill
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                .padding(8)
            }
        }
    }

    private var liveProgressPill: some View {
        HStack(spacing: 8) {
            if let prog = vm.currentProgress {
                if let frac = prog.fraction {
                    ProgressView(value: frac)
                        .frame(width: 90)
                }
                Text(liveStageDescription)
                    .font(.caption2.monospacedDigit().weight(.medium))
            } else {
                Text("Starting edit...")
                    .font(.caption2.weight(.medium))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var liveStageDescription: String {
        guard let prog = vm.currentProgress else { return "Generating edit..." }
        if let step = prog.currentStep, let total = prog.totalSteps, total > 0 {
            return "\(prog.stage) (\(step)/\(total))"
        }
        return prog.stage
    }

    private var emptyAfterPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: session.editMode == .lockOutside ? "checkerboard.rectangle" : "wand.and.stars")
                .font(.system(size: 30))
                .foregroundStyle(.tertiary)
            Text("Ready for your edit")
                .font(.subheadline.weight(.medium))
            Text(
                session.editMode == .lockOutside
                ? "1. Drag on the Before image to shade the unlocked region.\n2. Write an edit command below (e.g. 'Replace the purple helmet with...').\n3. Press Generate Edit (⌘↩)."
                : "1. Optionally draw a red box/circle on the Before image.\n2. Write an edit command below (e.g. 'Inside the red box, replace...').\n3. Press Generate Edit (⌘↩)."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        )
        .padding(8)
    }

    // MARK: - View 2: Split Wipe Stage (Fixed Exact Alignment!)
    private func splitWipeStage(sourceImage: NSImage) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Before (\(session.sourceLabel)) ⇄ After (\(vm.selectedEditResultGeneration?.displayTitle ?? "—"))")
                    .font(.caption.weight(.semibold))

                if !session.shapes.isEmpty {
                    Toggle("Show Region Overlay", isOn: $showOverlayOnSplitWipe)
                        .toggleStyle(.checkbox)
                        .font(.caption2)
                }

                Spacer()

                if let afterRec = vm.selectedEditResultGeneration {
                    Button {
                        vm.promoteEditResultToSource(afterRec)
                    } label: {
                        Label("Use After as Source", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption2)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.9))

            if let afterRecord = vm.selectedEditResultGeneration,
               let afterImage = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: afterRecord)) {
                SplitWipeComparisonView(
                    leftImage: sourceImage,
                    rightImage: afterImage,
                    leftLabel: "Before",
                    rightLabel: "After",
                    splitRatio: $splitRatio,
                    zoomScale: editZoomScale
                ) { fittedSize in
                    if showOverlayOnSplitWipe {
                        staticRegionOverlay(shapes: session.shapes, size: fittedSize)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("Generate an edit first to use Split Wipe")
                        .font(.subheadline.weight(.medium))
                    Button("Back to Side-by-Side") {
                        vm.editDisplayMode = .sideBySide
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    // MARK: - Row 4: Zero-Hidden-State "Sending:" Transparency Strip
    private var sendingTransparencyStrip: some View {
        HStack(spacing: 7) {
            Text("SENDING:")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)

            // Source chip
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text("\(session.sourceLabel.isEmpty ? "Source" : session.sourceLabel) (Source)")
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.22)))

            // Mode / overlay chip
            sendingModeChip

            // Explicit donor reference chips (never hidden!)
            if session.donorReferences.isEmpty {
                Text("· 0 extra references")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(session.donorReferences) { donor in
                            HStack(spacing: 4) {
                                Text("Donor: \(donor.label)")
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                Button {
                                    vm.removeEditDonorReference(id: donor.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))
                        }
                    }
                }
            }

            Spacer()

            Menu {
                Button {
                    vm.studioImagePickerPurpose = .editDonor
                    vm.showStudioImagePickerSheet = true
                } label: {
                    Label("From Studio...", systemImage: "photo.stack")
                }

                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png, .jpeg, .tiff]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        vm.addEditDonorReference(from: url)
                    }
                } label: {
                    Label("From File...", systemImage: "folder")
                }
            } label: {
                Label("Add Donor", systemImage: "plus")
                    .font(.caption2)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Explicitly attach an optional donor image (e.g. a costume or object from another photo) to this edit")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
    }

    @ViewBuilder
    private var sendingModeChip: some View {
        if session.editMode == .lockOutside {
            if session.shapes.isEmpty {
                Text("Draw a shaded mask on Before to lock outside")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            } else {
                let recipe = vm.activeProject?.draft.recipe
                let lockText = (recipe?.preserveOriginalAfterInpaint ?? true) ? "outside frozen" : "soft blend"
                let countText = session.shapes.count == 1 ? "1 region" : "\(session.shapes.count) regions"
                let usesZoomCrop = vm.isActiveModelKontextCapable && MaskCropStitcher.willZoomCrop(
                    shapes: session.shapes,
                    invertMask: session.invertMask,
                    canvasWidth: recipe?.width ?? 1024,
                    canvasHeight: recipe?.height ?? 1024,
                    maskOutset: recipe?.maskBlurOutset ?? 0
                )
                let maskLabel: String = {
                    if !vm.isActiveModelKontextCapable { return "Protective Mask" }
                    return usesZoomCrop ? "Zoom Crop & Stitch" : "Native Per-Step Mask"
                }()
                Text("Clean Image + \(maskLabel) (\(countText) · \(lockText))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
        } else {
            if session.shapes.isEmpty {
                Text("Whole image (no box)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            } else {
                let label: String = {
                    if session.shapes.count == 1, let first = session.shapes.first {
                        return "1 \(first.qwenReferencePhrase) drawn on image"
                    }
                    return "\(session.shapes.count) outlines drawn on image"
                }()
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    // MARK: - Aligned Static Overlay (for Split Wipe)
    @ViewBuilder
    private func staticRegionOverlay(shapes: [EditMarkupShape], size: CGSize) -> some View {
        let isMaskOnly = (session.editMode == .lockOutside)
        ZStack(alignment: .topLeading) {
            ForEach(shapes) { shape in
                let bx = CGFloat(shape.x) * size.width
                let by = CGFloat(shape.y) * size.height
                let bw = max(8, CGFloat(shape.width) * size.width)
                let bh = max(8, CGFloat(shape.height) * size.height)
                let strokeW = max(2.0, CGFloat(shape.strokeWidthFraction) * min(size.width, size.height))
                let col = isMaskOnly ? Color.purple : swiftUIColor(for: shape.color)

                Group {
                    switch shape.kind {
                    case .rectangle:
                        ZStack {
                            if isMaskOnly {
                                Rectangle().fill(Color.purple.opacity(0.24))
                                Rectangle().strokeBorder(col, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            } else {
                                Rectangle().strokeBorder(col, lineWidth: strokeW)
                            }
                        }
                    case .ellipse:
                        ZStack {
                            if isMaskOnly {
                                Ellipse().fill(Color.purple.opacity(0.24))
                                Ellipse().strokeBorder(col, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            } else {
                                Ellipse().strokeBorder(col, lineWidth: strokeW)
                            }
                        }
                    }
                }
                .frame(width: bw, height: bh)
                .offset(x: bx, y: by)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func stepEditZoom(zoomIn: Bool) {
        let stops: [CGFloat] = [1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]
        if zoomIn {
            if let next = stops.first(where: { $0 > editZoomScale + 0.01 }) {
                editZoomScale = next
            } else {
                editZoomScale = 5.0
            }
        } else {
            if let prev = stops.last(where: { $0 < editZoomScale - 0.01 }) {
                editZoomScale = prev
            } else {
                editZoomScale = 1.0
            }
        }
    }

    private func swiftUIColor(for color: EditMarkupColor) -> Color {
        let rgb = color.rgb
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}
