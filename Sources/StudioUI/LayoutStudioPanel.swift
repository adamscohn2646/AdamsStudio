import AppKit
import StudioCore
import StudioExtensions
import SwiftUI

public struct LayoutStudioPanel: View {
    @Bindable var vm: StudioViewModel
    @State private var selectedRegionId: UUID?
    @State private var dragStartOrigin: (x: Double, y: Double)? = nil
    @State private var resizeStartSize: (w: Double, h: Double)? = nil
    @State private var draggedVPId: UUID? = nil
    @State private var showGlobalStyleSection = false
    @State private var promptTarget: LayoutPromptTarget = .kreaSpatialProse

    private static let palette: [Color] = [
        .orange, .cyan, .purple, .mint, .pink, .yellow
    ]

    private static func paletteColor(for index: Int) -> Color {
        let count = palette.count
        let safeIndex = ((index % count) + count) % count
        return palette[safeIndex]
    }

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Header & Quick Actions
                HStack(spacing: 6) {
                    Label("Layout Studio", systemImage: "square.grid.2x2")
                        .font(.headline)
                    Spacer()
                    Button("Import Prompt") {
                        vm.importDraftPromptIntoLayout()
                        selectedRegionId = vm.activeProject?.draft.layoutDocument.regions.first?.id
                    }
                    .controlSize(.small)
                    .help("Split your current draft prompt paragraphs into placeable grid boxes")

                    Menu("Templates") {
                        ForEach(LayoutEngine.templates) { tpl in
                            Button(tpl.name) {
                                vm.mutateActiveProject { $0.draft.layoutDocument = tpl.document }
                                selectedRegionId = tpl.document.regions.first?.id
                            }
                        }
                        Divider()
                        Button("+ Add Empty Region") {
                            let nextIdx = (vm.activeProject?.draft.layoutDocument.regions.count ?? 0)
                            let region = LayoutRegion(
                                label: "Element \(nextIdx + 1)",
                                paragraphText: "",
                                x: 0.25, y: 0.25, width: 0.44, height: 0.44,
                                depth: .foreground,
                                colorIndex: nextIdx % 6
                            )
                            vm.mutateActiveProject { $0.draft.layoutDocument.regions.append(region) }
                            selectedRegionId = region.id
                        }
                    }
                    .controlSize(.small)
                }

                if let layout = vm.activeProject?.draft.layoutDocument {
                    let targetW = CGFloat(vm.activeProject?.draft.recipe.width ?? 1024)
                    let targetH = CGFloat(vm.activeProject?.draft.recipe.height ?? 1024)
                    let aspect = max(0.4, min(2.6, targetW / max(1, targetH)))

                    // Grid Mode Picker + Add Box button
                    HStack {
                        Picker("Grid", selection: Binding(
                            get: { layout.gridMode },
                            set: { mode in vm.mutateActiveProject { $0.draft.layoutDocument.gridMode = mode } }
                        )) {
                            ForEach(LayoutGridMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)

                        Button {
                            let nextIdx = layout.regions.count
                            let region = LayoutRegion(
                                label: "Region \(nextIdx + 1)",
                                paragraphText: "",
                                x: 0.26, y: 0.26, width: 0.44, height: 0.44,
                                depth: .foreground,
                                colorIndex: nextIdx % 6
                            )
                            vm.mutateActiveProject { $0.draft.layoutDocument.regions.append(region) }
                            selectedRegionId = region.id
                        } label: {
                            Image(systemName: "plus.rectangle")
                        }
                        .controlSize(.small)
                        .help("Add a new layout region box")
                    }

                    // Optional Perspective / Vanishing Points Bar (0 to 3 VPs, default None)
                    HStack(spacing: 6) {
                        Label("Perspective", systemImage: "perspective")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Menu(layout.vanishingPoints.isEmpty ? "None (Default)" : "\(layout.vanishingPoints.count)-Point") {
                            ForEach(LayoutEngine.perspectivePresets) { preset in
                                Button(preset.name) {
                                    vm.mutateActiveProject { $0.draft.layoutDocument.vanishingPoints = preset.vanishingPoints }
                                }
                            }
                        }
                        .controlSize(.small)

                        Button {
                            guard layout.vanishingPoints.count < 3 else { return }
                            let idx = layout.vanishingPoints.count
                            let defaults: [(Double, Double)] = [(0.50, 0.48), (0.90, 0.48), (0.50, 0.08)]
                            let pt = defaults[idx]
                            let vp = VanishingPoint(label: "VP\(idx + 1)", x: pt.0, y: pt.1)
                            vm.mutateActiveProject { $0.draft.layoutDocument.vanishingPoints.append(vp) }
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(layout.vanishingPoints.count >= 3)
                        .help("Add a vanishing point (up to 3)")

                        if !layout.vanishingPoints.isEmpty {
                            Button("Clear") {
                                vm.mutateActiveProject { $0.draft.layoutDocument.vanishingPoints.removeAll() }
                            }
                            .controlSize(.mini)
                        }
                        Spacer()
                    }

                    // Interactive Aspect-Ratio Spatial Grid Canvas
                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.12))

                            // Grid lines (2x2 or 3x3) + Perspective Horizon & Radiating Rays
                            Canvas { ctx, size in
                                let div = layout.gridMode.divisions
                                for i in 1..<div {
                                    let fx = size.width * CGFloat(i) / CGFloat(div)
                                    let fy = size.height * CGFloat(i) / CGFloat(div)
                                    var vPath = Path()
                                    vPath.move(to: CGPoint(x: fx, y: 0))
                                    vPath.addLine(to: CGPoint(x: fx, y: size.height))
                                    ctx.stroke(vPath, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                                    var hPath = Path()
                                    hPath.move(to: CGPoint(x: 0, y: fy))
                                    hPath.addLine(to: CGPoint(x: size.width, y: fy))
                                    ctx.stroke(hPath, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                }

                                // Draw Perspective Horizon Line & Radiating Guide Rays when 1-3 VPs are active
                                let vps = layout.vanishingPoints
                                if !vps.isEmpty {
                                    // Radiating rays from each VP
                                    let rayCount = 10
                                    let radius = hypot(size.width, size.height)
                                    for vp in vps {
                                        let origin = CGPoint(x: vp.x * size.width, y: vp.y * size.height)
                                        for r in 0..<rayCount {
                                            let angle = (Double(r) / Double(rayCount)) * Double.pi * 2.0
                                            var ray = Path()
                                            ray.move(to: origin)
                                            ray.addLine(to: CGPoint(
                                                x: origin.x + CGFloat(cos(angle)) * radius,
                                                y: origin.y + CGFloat(sin(angle)) * radius
                                            ))
                                            ctx.stroke(ray, with: .color(.yellow.opacity(0.20)), style: StrokeStyle(lineWidth: 0.8))
                                        }
                                    }

                                    // Horizon line
                                    if vps.count == 1 {
                                        let y = vps[0].y * size.height
                                        var hLine = Path()
                                        hLine.move(to: CGPoint(x: 0, y: y))
                                        hLine.addLine(to: CGPoint(x: size.width, y: y))
                                        ctx.stroke(hLine, with: .color(.yellow.opacity(0.65)), style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                                    } else if let (h1, h2) = LayoutEngine.horizonPairAndVertical(from: vps).horizon {
                                        let p1 = CGPoint(x: h1.x * size.width, y: h1.y * size.height)
                                        let p2 = CGPoint(x: h2.x * size.width, y: h2.y * size.height)
                                        let dx = p2.x - p1.x
                                        let dy = p2.y - p1.y
                                        var hLine = Path()
                                        hLine.move(to: CGPoint(x: p1.x - dx * 2, y: p1.y - dy * 2))
                                        hLine.addLine(to: CGPoint(x: p2.x + dx * 2, y: p2.y + dy * 2))
                                        ctx.stroke(hLine, with: .color(.yellow.opacity(0.75)), style: StrokeStyle(lineWidth: 1.4, dash: [6, 4]))
                                    }
                                }
                            }

                            // Quadrant hint labels
                            VStack {
                                HStack {
                                    Text("UL").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.25))
                                    Spacer()
                                    Text("UR").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.25))
                                }
                                Spacer()
                                HStack {
                                    Text("LL").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.25))
                                    Spacer()
                                    Text("LR").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.25))
                                }
                            }
                            .padding(5)

                            // Draggable & Resizable Region Boxes
                            ForEach(layout.regions) { region in
                                regionBoxView(region: region, canvasSize: geo.size)
                            }

                            // Draggable Vanishing Point Crosshairs (rendered on top so always easy to grab)
                            ForEach(Array(layout.vanishingPoints.enumerated()), id: \.element.id) { idx, vp in
                                let pt = CGPoint(x: vp.x * geo.size.width, y: vp.y * geo.size.height)
                                ZStack {
                                    Circle()
                                        .strokeBorder(Color.yellow, lineWidth: 1.8)
                                        .background(Circle().fill(Color.black.opacity(0.7)))
                                        .frame(width: 22, height: 22)
                                    Text("V\(idx + 1)")
                                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.yellow)
                                }
                                .position(pt)
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { val in
                                            draggedVPId = vp.id
                                            let nx = max(0.0, min(1.0, Double(val.location.x / max(1, geo.size.width))))
                                            let ny = max(0.0, min(1.0, Double(val.location.y / max(1, geo.size.height))))
                                            vm.mutateActiveProject { p in
                                                if let vIdx = p.draft.layoutDocument.vanishingPoints.firstIndex(where: { $0.id == vp.id }) {
                                                    p.draft.layoutDocument.vanishingPoints[vIdx].x = nx
                                                    p.draft.layoutDocument.vanishingPoints[vIdx].y = ny
                                                }
                                            }
                                        }
                                        .onEnded { _ in draggedVPId = nil }
                                )
                                .help("Drag Vanishing Point \(idx + 1)")
                            }
                        }
                        .coordinateSpace(name: "layoutCanvas")
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.35)))
                    }
                    .aspectRatio(aspect, contentMode: .fit)

                    // Active Vanishing Points Pills & Compiled Perspective Hint
                    if let perspText = LayoutEngine.compilePerspectivePhrase(from: layout.vanishingPoints) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                ForEach(Array(layout.vanishingPoints.enumerated()), id: \.element.id) { idx, vp in
                                    HStack(spacing: 3) {
                                        Text("VP\(idx + 1) (\(Int(vp.x * 100))%, \(Int(vp.y * 100))%)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                        Button {
                                            vm.mutateActiveProject { p in
                                                p.draft.layoutDocument.vanishingPoints.removeAll { $0.id == vp.id }
                                            }
                                        } label: {
                                            Image(systemName: "xmark").font(.system(size: 8))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.yellow.opacity(0.18), in: Capsule())
                                }
                                Spacer()
                            }
                            Text(perspText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .background(Color.yellow.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }

                    // Resolve active region safely even if selectedRegionId belonged to another project
                    let activeRegion = layout.regions.first(where: { $0.id == selectedRegionId }) ?? layout.regions.first

                    // Region Chips Selector
                    if !layout.regions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(layout.regions) { region in
                                    let isSel = activeRegion?.id == region.id
                                    let color = Self.paletteColor(for: region.colorIndex)
                                    Button {
                                        selectedRegionId = region.id
                                    } label: {
                                        HStack(spacing: 4) {
                                            Circle().fill(color).frame(width: 7, height: 7)
                                            Text(region.label)
                                                .font(.caption2.weight(isSel ? .semibold : .regular))
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(isSel ? color.opacity(0.22) : Color(nsColor: .controlBackgroundColor), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Active Region Editor
                    if let activeRegion {
                        selectedRegionEditor(region: activeRegion)
                    } else {
                        Text("Click \"Import Prompt\" to split your draft prompt into placeable paragraph boxes, or pick a template above.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }

                    // Collapsible Global Framing & Style
                    DisclosureGroup("Global Framing & Style Paragraph", isExpanded: $showGlobalStyleSection) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Camera & Scale Framing").font(.caption2).foregroundStyle(.secondary)
                            TextField("pulled-back wide establishing shot...", text: Binding(
                                get: { layout.cameraFraming },
                                set: { v in vm.mutateActiveProject { $0.draft.layoutDocument.cameraFraming = v } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                            Text("Global Medium / Style / Lighting Paragraph").font(.caption2).foregroundStyle(.secondary)
                            SafePromptTextView(
                                text: Binding(
                                    get: { layout.globalStyleParagraph },
                                    set: { v in vm.mutateActiveProject { $0.draft.layoutDocument.globalStyleParagraph = v } }
                                ),
                                placeholder: "Oil painting on masonite, visible brushwork, dramatic rim light...",
                                font: .systemFont(ofSize: 12)
                            )
                            .id("layout-global-style-\(vm.activeProjectId?.uuidString ?? "none")")
                            .frame(height: 54)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22)))
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                    // Compiled Layout Prompt Preview & Actions (Krea Prose vs Native MOSS JSON BBox)
                    let targetWInt = vm.activeProject?.draft.recipe.width ?? 1024
                    let targetHInt = vm.activeProject?.draft.recipe.height ?? 1024
                    let compiled = promptTarget == .mossJSONLayout
                        ? LayoutEngine.compileMOSSJSONPrompt(from: layout, canvasWidth: targetWInt, canvasHeight: targetHInt)
                        : LayoutEngine.compileKreaPrompt(from: layout)

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("Prompt Target")
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Picker("Target", selection: $promptTarget) {
                                    ForEach(LayoutPromptTarget.allCases) { target in
                                        Text(target.rawValue).tag(target)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .controlSize(.mini)
                                .frame(width: 176)
                            }

                            if promptTarget == .mossJSONLayout && !vm.isActiveModelMOSSJSONCapable {
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.blue)
                                    Text("MOSS JSON BBox requires a MOSS-Image model.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if vm.preferredMOSSModel != nil {
                                        Button("Switch to MOSS") {
                                            vm.switchToMOSSModelForLayout()
                                        }
                                        .controlSize(.mini)
                                        .buttonStyle(.borderedProminent)
                                    }
                                }
                                .padding(6)
                                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            }

                            Text(compiled.isEmpty ? "Add at least one region to compile." : compiled)
                                .font(promptTarget == .mossJSONLayout ? .system(size: 10.5, design: .monospaced) : .caption2)
                                .textSelection(.enabled)
                                .lineLimit(promptTarget == .mossJSONLayout ? 12 : 8)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 6) {
                                Button {
                                    vm.applyCompiledLayoutToPrompt(target: promptTarget)
                                } label: {
                                    Label(
                                        promptTarget == .mossJSONLayout ? "Apply MOSS JSON" : "Apply to Prompt",
                                        systemImage: "text.badge.checkmark"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(compiled.isEmpty)

                                if promptTarget == .kreaSpatialProse {
                                    Button {
                                        vm.polishLayoutPromptWithLLM()
                                    } label: {
                                        if vm.isPolishingLayout {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Label("Polish with LLM", systemImage: "sparkles")
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(compiled.isEmpty || vm.isPolishingLayout)
                                    .help("Uses your local MLX LLM to weave the grid layout into natural Krea 2 prose")
                                }
                            }

                            let hasPlacedImage = layout.regions.contains { $0.placedGenerationId != nil }
                            if hasPlacedImage {
                                Divider()
                                Button {
                                    vm.renderPlacedLayoutCompositeToReferences()
                                } label: {
                                    Label("Send Placed Image Composite to References", systemImage: "photo.on.rectangle.angled")
                                }
                                .controlSize(.small)
                                .help("Renders a feathered full-resolution Canvas PNG placing your pinned image(s) in their exact quadrant(s)")
                            }
                        }
                        .padding(4)
                    }
                }
            }
            .padding(12)
        }
        .onAppear {
            promptTarget = vm.isActiveModelMOSSJSONCapable ? .mossJSONLayout : .kreaSpatialProse
        }
        .onChange(of: vm.activeProject?.draft.recipe.modelFile) { _, _ in
            promptTarget = vm.isActiveModelMOSSJSONCapable ? .mossJSONLayout : .kreaSpatialProse
        }
        .onChange(of: vm.activeProjectId) { _, _ in
            selectedRegionId = nil
            dragStartOrigin = nil
            resizeStartSize = nil
            draggedVPId = nil
            promptTarget = vm.isActiveModelMOSSJSONCapable ? .mossJSONLayout : .kreaSpatialProse
        }
    }

    @ViewBuilder
    private func regionBoxView(region: LayoutRegion, canvasSize: CGSize) -> some View {
        let color = Self.paletteColor(for: region.colorIndex)
        let activeRegionId = vm.activeProject?.draft.layoutDocument.regions.first(where: { $0.id == selectedRegionId })?.id
            ?? vm.activeProject?.draft.layoutDocument.regions.first?.id
        let isSelected = activeRegionId == region.id
        let bx = CGFloat(region.x) * canvasSize.width
        let by = CGFloat(region.y) * canvasSize.height
        let bw = max(36, CGFloat(region.width) * canvasSize.width)
        let bh = max(28, CGFloat(region.height) * canvasSize.height)
        let pct = Int((region.areaFraction * 100).rounded())

        ZStack(alignment: .topLeading) {
            // Optional placed image preview inside the box
            if let placedId = region.placedGenerationId,
               let rec = vm.activeProject?.generations.first(where: { $0.id == placedId }),
               let nsImg = LocalImageCache.shared.fullImage(for: vm.projectStore.imageURL(for: rec)) {
                Image(nsImage: nsImg)
                    .resizable()
                    .scaledToFit()
                    .frame(width: bw, height: bh)
                    .opacity(0.65)
            }

            RoundedRectangle(cornerRadius: 6)
                .fill(color.opacity(region.depth == .negativeSpace ? 0.14 : 0.24))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(
                            color,
                            style: StrokeStyle(
                                lineWidth: isSelected ? 2.2 : 1.2,
                                dash: region.depth == .negativeSpace ? [5, 3] : []
                            )
                        )
                )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(region.label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text("\(pct)%")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                }
                Text(region.depth.rawValue)
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            .padding(4)

            // Bottom-right resize handle
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(color.opacity(0.9), in: RoundedRectangle(cornerRadius: 3))
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .named("layoutCanvas"))
                                .onChanged { val in
                                    selectedRegionId = region.id
                                    if resizeStartSize == nil {
                                        resizeStartSize = (region.width, region.height)
                                    }
                                    let dw = Double(val.translation.width / max(1, canvasSize.width))
                                    let dh = Double(val.translation.height / max(1, canvasSize.height))
                                    let nw = max(0.10, min(1.0 - region.x, (resizeStartSize?.w ?? region.width) + dw))
                                    let nh = max(0.10, min(1.0 - region.y, (resizeStartSize?.h ?? region.height) + dh))
                                    updateRegion(id: region.id) {
                                        $0.width = nw
                                        $0.height = nh
                                    }
                                }
                                .onEnded { _ in resizeStartSize = nil }
                        )
                }
            }
            .padding(2)
        }
        .frame(width: bw, height: bh)
        .offset(x: bx, y: by)
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("layoutCanvas"))
                .onChanged { val in
                    selectedRegionId = region.id
                    if dragStartOrigin == nil {
                        dragStartOrigin = (region.x, region.y)
                    }
                    let dx = Double(val.translation.width / max(1, canvasSize.width))
                    let dy = Double(val.translation.height / max(1, canvasSize.height))
                    let nx = max(0.0, min(1.0 - region.width, (dragStartOrigin?.x ?? region.x) + dx))
                    let ny = max(0.0, min(1.0 - region.height, (dragStartOrigin?.y ?? region.y) + dy))
                    updateRegion(id: region.id) {
                        $0.x = nx
                        $0.y = ny
                    }
                }
                .onEnded { _ in dragStartOrigin = nil }
        )
        .onTapGesture {
            selectedRegionId = region.id
        }
    }

    private func selectedRegionEditor(region: LayoutRegion) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Region label", text: Binding(
                        get: { region.label },
                        set: { v in updateRegion(id: region.id) { $0.label = v } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.weight(.semibold))

                    Button(role: .destructive) {
                        vm.mutateActiveProject { p in
                            p.draft.layoutDocument.regions.removeAll { $0.id == region.id }
                        }
                        selectedRegionId = vm.activeProject?.draft.layoutDocument.regions.first?.id
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                }

                // Quick Quadrant Snap Buttons
                VStack(alignment: .leading, spacing: 3) {
                    Text("Snap Position (\(LayoutEngine.spatialLocationPhrase(for: region))):")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(LayoutSnapZone.allCases) { zone in
                                Button(zone.rawValue) {
                                    updateRegion(id: region.id) { $0.snap(to: zone) }
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Picker("Type", selection: Binding(
                        get: { region.elementKind },
                        set: { k in updateRegion(id: region.id) { $0.elementKind = k } }
                    )) {
                        ForEach(LayoutRegionKind.allCases) { k in
                            Text(k.rawValue).tag(k)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 116)

                    if promptTarget == .mossJSONLayout {
                        let wInt = vm.activeProject?.draft.recipe.width ?? 1024
                        let hInt = vm.activeProject?.draft.recipe.height ?? 1024
                        let bbox = LayoutEngine.mossCentralizedYXYXBBox(for: region, canvasWidth: wInt, canvasHeight: hInt)
                        Text("yxyx \(bbox.description)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }

                if region.elementKind == .text {
                    TextField("Exact text to render in this box (e.g. EXPLORE)", text: Binding(
                        get: { region.exactText },
                        set: { v in updateRegion(id: region.id) { $0.exactText = v } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                }

                HStack(spacing: 6) {
                    Picker("Depth", selection: Binding(
                        get: { region.depth },
                        set: { d in updateRegion(id: region.id) { $0.depth = d } }
                    )) {
                        ForEach(LayoutDepthPlane.allCases) { d in
                            Text(d.rawValue).tag(d)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Picker("Flow", selection: Binding(
                        get: { region.direction },
                        set: { d in updateRegion(id: region.id) { $0.direction = d } }
                    )) {
                        ForEach(LayoutDirection.allCases) { d in
                            Text(d.rawValue).tag(d)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                // Paragraph Content
                Text("Paragraph for this region:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                SafePromptTextView(
                    text: Binding(
                        get: { region.paragraphText },
                        set: { v in updateRegion(id: region.id) { $0.paragraphText = v } }
                    ),
                    placeholder: "Describe what belongs in this region...",
                    font: .systemFont(ofSize: 12)
                )
                .id("layout-region-\(region.id.uuidString)")
                .frame(height: 76)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22)))

                // Optional Pin Existing Generation into this Quadrant Box
                HStack(spacing: 6) {
                    if let placedId = region.placedGenerationId,
                       let rec = vm.activeProject?.generations.first(where: { $0.id == placedId }) {
                        Label("Pinned: \(rec.displayTitle)", systemImage: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                            .lineLimit(1)
                        Spacer()
                        Button("Clear Pin") {
                            updateRegion(id: region.id) { $0.placedGenerationId = nil }
                        }
                        .controlSize(.mini)
                    } else if let sel = vm.selectedGeneration {
                        Button {
                            updateRegion(id: region.id) { $0.placedGenerationId = sel.id }
                        } label: {
                            Label("Pin Selected Image Here", systemImage: "pin")
                        }
                        .controlSize(.mini)
                        .help("Place your currently selected generation inside this quadrant box to render a composite Canvas")
                    }
                }
            }
            .padding(4)
        }
    }

    private func updateRegion(id: UUID, _ body: (inout LayoutRegion) -> Void) {
        vm.mutateActiveProject { p in
            if let idx = p.draft.layoutDocument.regions.firstIndex(where: { $0.id == id }) {
                body(&p.draft.layoutDocument.regions[idx])
            }
        }
    }
}
