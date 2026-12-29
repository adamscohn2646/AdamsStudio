import AppKit
import StudioCore
import StudioEngine
import SwiftUI
import UniformTypeIdentifiers

public struct InspectorPanelsView: View {
    @Bindable var vm: StudioViewModel
    @State private var newTagText = ""

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            InspectorRibbonBar(selection: $vm.inspectorTab)
                .frame(height: 44)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color(nsColor: .windowBackgroundColor))
                .zIndex(20)

            Divider()

            Group {
                switch vm.inspectorTab {
                case .generate:
                    generateSettingsPanel
                case .inspect:
                    inspectAndAnnotatePanel
                case .specVerify:
                    SpecVerificationPanel(vm: vm)
                case .poseStudio:
                    PoseStudioPanel(vm: vm)
                case .layoutStudio:
                    LayoutStudioPanel(vm: vm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }

    // MARK: - Tab 1: Generate Settings
    private var generateSettingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Model Picker + Sticky Profile
                GroupBox("Model") {
                    VStack(alignment: .leading, spacing: 8) {
                        if vm.modelCatalog.models.isEmpty {
                            Text("No models found in \(vm.settings.modelsDirectoryPath)")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Button("Configure Models Folder...") {
                                vm.showSettingsSheet = true
                            }
                            .controlSize(.small)
                        } else {
                            Picker("Checkpoint", selection: Binding(
                                get: { vm.activeProject?.draft.recipe.modelFile ?? "" },
                                set: { file in
                                    if let model = vm.modelCatalog.models.first(where: { $0.file == file }) {
                                        vm.selectModel(model, applyProfileDefaults: true)
                                    }
                                }
                            )) {
                                ForEach(vm.modelCatalog.models) { model in
                                    Text(model.name).tag(model.file)
                                }
                            }
                            .labelsHidden()

                            HStack {
                                Button("Save as Model Default") {
                                    vm.saveCurrentSettingsAsModelDefault()
                                }
                                .controlSize(.small)
                                Spacer()
                                Button {
                                    Task { await vm.refreshHealthAndServices() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .buttonStyle(.borderless)
                                .help("Rescan models directory")
                            }
                        }
                    }
                    .padding(4)
                }

                // LoRA Stack
                GroupBox("LoRAs") {
                    VStack(alignment: .leading, spacing: 8) {
                        let activeLoRAs = vm.activeProject?.draft.recipe.loras ?? []
                        if activeLoRAs.isEmpty {
                            Text("No LoRAs active")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(activeLoRAs) { lora in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(lora.file)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%.2f", lora.weight))
                                            .font(.caption.monospacedDigit())
                                        Button {
                                            vm.mutateActiveProject { p in
                                                p.draft.recipe.loras.removeAll { $0.id == lora.id }
                                            }
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                    Slider(
                                        value: Binding(
                                            get: { lora.weight },
                                            set: { val in
                                                vm.mutateActiveProject { p in
                                                    if let idx = p.draft.recipe.loras.firstIndex(where: { $0.id == lora.id }) {
                                                        p.draft.recipe.loras[idx].weight = val
                                                    }
                                                }
                                            }
                                        ),
                                        in: -1.0...2.5,
                                        step: 0.05
                                    )
                                }
                                .padding(6)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }

                        if !vm.modelCatalog.loras.isEmpty {
                            Menu("Add LoRA") {
                                ForEach(vm.modelCatalog.loras) { desc in
                                    Button(desc.name) {
                                        vm.mutateActiveProject { p in
                                            p.draft.recipe.loras.append(
                                                LoRAConfig(file: desc.file, weight: 1.0, mode: "all", version: desc.version)
                                            )
                                        }
                                    }
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(4)
                }

                // ControlNet Stack (available via gRPC Engine Server)
                if !vm.modelCatalog.controlNets.isEmpty || !(vm.activeProject?.draft.recipe.controls.isEmpty ?? true) {
                    GroupBox("ControlNets") {
                        VStack(alignment: .leading, spacing: 8) {
                            let activeControls = vm.activeProject?.draft.recipe.controls ?? []
                            if activeControls.isEmpty {
                                Text("No ControlNets active")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(activeControls) { ctrl in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(ctrl.file)
                                                .font(.caption.weight(.medium))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(String(format: "%.2f", ctrl.weight))
                                                .font(.caption.monospacedDigit())
                                            Button {
                                                vm.mutateActiveProject { p in
                                                    p.draft.recipe.controls.removeAll { $0.id == ctrl.id }
                                                }
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption2)
                                            }
                                            .buttonStyle(.borderless)
                                        }
                                        Slider(
                                            value: Binding(
                                                get: { ctrl.weight },
                                                set: { val in
                                                    vm.mutateActiveProject { p in
                                                        if let idx = p.draft.recipe.controls.firstIndex(where: { $0.id == ctrl.id }) {
                                                            p.draft.recipe.controls[idx].weight = val
                                                        }
                                                    }
                                                }
                                            ),
                                            in: 0.0...2.0,
                                            step: 0.05
                                        )
                                    }
                                    .padding(6)
                                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }

                            if !vm.modelCatalog.controlNets.isEmpty {
                                Menu("Add ControlNet") {
                                    ForEach(vm.modelCatalog.controlNets) { desc in
                                        Button(desc.name) {
                                            vm.mutateActiveProject { p in
                                                p.draft.recipe.controls.append(
                                                    ControlNetConfig(file: desc.file, weight: 1.0)
                                                )
                                            }
                                        }
                                    }
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(4)
                    }
                }

                // Dimensions & Presets
                GroupBox("Dimensions") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            dimensionStepper("W", value: Binding(
                                get: { vm.activeProject?.draft.recipe.width ?? 1024 },
                                set: { v in vm.mutateActiveProject { $0.draft.recipe.width = max(64, min(4096, v)) } }
                            ))
                            dimensionStepper("H", value: Binding(
                                get: { vm.activeProject?.draft.recipe.height ?? 1024 },
                                set: { v in vm.mutateActiveProject { $0.draft.recipe.height = max(64, min(4096, v)) } }
                            ))
                        }
                        HStack(spacing: 5) {
                            aspectButton("1:1", 1024, 1024)
                            aspectButton("4:3", 1152, 896)
                            aspectButton("3:4", 896, 1152)
                            aspectButton("16:9", 1344, 768)
                            aspectButton("512", 512, 512)
                        }
                    }
                    .padding(4)
                }

                // Sampling Parameters
                GroupBox("Sampling") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Sampler", selection: Binding(
                            get: { vm.activeProject?.draft.recipe.sampler ?? SamplerOption.dpmpp2mAys.rawValue },
                            set: { s in vm.mutateActiveProject { $0.draft.recipe.sampler = s } }
                        )) {
                            ForEach(SamplerOption.allCases) { opt in
                                Text(opt.rawValue).tag(opt.rawValue)
                            }
                        }

                        Picker("Seed Mode", selection: Binding(
                            get: { vm.activeProject?.draft.recipe.seedMode ?? SeedModeOption.scaleAlike.rawValue },
                            set: { s in vm.mutateActiveProject { $0.draft.recipe.seedMode = s } }
                        )) {
                            ForEach(SeedModeOption.allCases) { opt in
                                Text(opt.rawValue).tag(opt.rawValue)
                            }
                        }

                        labeledSlider("Steps", value: Binding(
                            get: { Double(vm.activeProject?.draft.recipe.steps ?? 8) },
                            set: { v in vm.mutateActiveProject { $0.draft.recipe.steps = Int(v) } }
                        ), range: 1...60, step: 1, format: "%.0f")

                        labeledSlider("CFG Scale", value: Binding(
                            get: { vm.activeProject?.draft.recipe.guidanceScale ?? 1.0 },
                            set: { v in vm.mutateActiveProject { $0.draft.recipe.guidanceScale = v } }
                        ), range: 1.0...15.0, step: 0.5, format: "%.1f")

                        labeledSlider("Guidance Embed", value: Binding(
                            get: { vm.activeProject?.draft.recipe.guidanceEmbed ?? 3.5 },
                            set: { v in vm.mutateActiveProject { $0.draft.recipe.guidanceEmbed = v } }
                        ), range: 0.0...10.0, step: 0.5, format: "%.1f")

                        labeledSlider("Shift", value: Binding(
                            get: { vm.activeProject?.draft.recipe.shift ?? 3.0 },
                            set: { v in vm.mutateActiveProject { $0.draft.recipe.shift = v } }
                        ), range: 0.5...10.0, step: 0.5, format: "%.1f")

                        labeledSlider("Strength", value: Binding(
                            get: { vm.activeProject?.draft.recipe.strength ?? 1.0 },
                            set: { v in vm.mutateActiveProject { $0.draft.recipe.strength = v } }
                        ), range: 0.05...1.0, step: 0.05, format: "%.2f")
                    }
                    .padding(4)
                }

                // Inpaint Mask Tuning (hidden in Edit mode since Edit Studio has the dedicated Mask Options popover)
                if vm.centerMode != .edit {
                    GroupBox("Inpaint Mask") {
                        VStack(alignment: .leading, spacing: 8) {
                            labeledSlider("Mask Blur", value: Binding(
                                get: { vm.activeProject?.draft.recipe.maskBlur ?? 1.5 },
                                set: { v in vm.mutateActiveProject { $0.draft.recipe.maskBlur = v } }
                            ), range: 0.0...16.0, step: 0.5, format: "%.1f")

                            Stepper(
                                "Mask Outset: \(vm.activeProject?.draft.recipe.maskBlurOutset ?? 0) px",
                                value: Binding(
                                    get: { vm.activeProject?.draft.recipe.maskBlurOutset ?? 0 },
                                    set: { v in vm.mutateActiveProject { $0.draft.recipe.maskBlurOutset = v } }
                                ),
                                in: 0...32,
                                step: 2
                            )
                            .font(.caption)

                            Toggle("Preserve Original Outside Mask", isOn: Binding(
                                get: { vm.activeProject?.draft.recipe.preserveOriginalAfterInpaint ?? true },
                                set: { v in vm.mutateActiveProject { $0.draft.recipe.preserveOriginalAfterInpaint = v } }
                            ))
                            .font(.caption)
                        }
                        .padding(4)
                    }
                }

                // Engine Status Footer
                if let health = vm.backendHealth {
                    GroupBox("Standalone Engine") {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(health.isReady ? "Ready" : "Needs Setup", systemImage: health.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(health.isReady ? .green : .orange)
                            Text("Mode: \(vm.settings.engineBackendMode.rawValue)")
                                .font(.caption2)
                            Text("Version: \(health.engineVersion)")
                                .font(.caption2.monospaced())
                            if let commit = health.upstreamCommit {
                                Text("Upstream: \(commit.prefix(10))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                Button("Engine & Model Settings...") {
                                    vm.showSettingsSheet = true
                                }
                                .controlSize(.small)
                                if vm.settings.engineBackendMode == .grpcServer {
                                    Button("Restart") {
                                        vm.restartEngineServer()
                                    }
                                    .controlSize(.small)
                                    .help("Restart local gRPC engine server and clear cached GPU weights")
                                }
                            }
                            .padding(.top, 2)
                        }
                        .padding(4)
                    }
                }
            }
            .padding(12)
        }
    }

    // MARK: - Tab 2: Inspect, Annotate, Recipe & Interrogate
    private var inspectAndAnnotatePanel: some View {
        ScrollView {
            if let record = vm.selectedGeneration {
                VStack(alignment: .leading, spacing: 14) {
                    // Editable Annotations (strictly isolated from immutable recipe)
                    GroupBox("Name & Annotations") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(record.sequenceCode)
                                    .font(.caption.monospaced().weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (record.annotation.isRejected ? Color.red : Color.accentColor).opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 4)
                                    )
                                TextField("Optional custom label (e.g. Style Pivot)", text: Binding(
                                    get: { record.annotation.title },
                                    set: { val in vm.updateAnnotation(for: record.id) { $0.title = val } }
                                ))
                                .textFieldStyle(.roundedBorder)
                            }

                            HStack {
                                Text("Rating:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ForEach(1...5, id: \.self) { star in
                                    Button {
                                        vm.updateAnnotation(for: record.id) {
                                            $0.rating = ($0.rating == star ? 0 : star)
                                        }
                                    } label: {
                                        Image(systemName: star <= record.annotation.rating ? "star.fill" : "star")
                                            .foregroundStyle(star <= record.annotation.rating ? .orange : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer()
                                let isBest = (vm.activeProject?.currentBestGenerationId == record.id)
                                Button {
                                    vm.toggleCurrentBest(record)
                                } label: {
                                    Label(
                                        isBest ? "Best" : "Best",
                                        systemImage: isBest ? "crown.fill" : "crown"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(isBest ? .yellow : .secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(isBest ? "Current Best for this project — click to clear" : "Set as Current Best for this project")

                                Button {
                                    vm.toggleRejection(for: record.id)
                                } label: {
                                    Label(
                                        record.annotation.isRejected ? "Rejected" : "Reject",
                                        systemImage: record.annotation.isRejected ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(record.annotation.isRejected ? .red : .secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("Flag as unacceptable (thumbs down) for prompt failure analysis")

                                Button {
                                    vm.toggleFavorite(for: record.id)
                                } label: {
                                    Label(
                                        record.annotation.isFavorite ? "Fav" : "Fav",
                                        systemImage: record.annotation.isFavorite ? "heart.fill" : "heart"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(record.annotation.isFavorite ? .pink : .secondary)
                                }
                                .buttonStyle(.borderless)
                            }

                            // Quick Failure Comment & Defect Tags when flagged thumbs-down
                            if record.annotation.isRejected {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Label("Unacceptable / Failure Note", systemImage: "hand.thumbsdown.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.red)
                                        Spacer()
                                        Button("Export Failures (JSONL)") {
                                            vm.exportAllProjectFailuresJSONL()
                                        }
                                        .controlSize(.mini)
                                    }

                                    TextField("What went wrong? (e.g. hair clipping outside bubble)", text: Binding(
                                        get: { record.annotation.rejectionReason },
                                        set: { val in vm.updateAnnotation(for: record.id) { $0.rejectionReason = val } }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)

                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112))], alignment: .leading, spacing: 4) {
                                        ForEach(GenerationAnnotation.commonRejectionTags, id: \.self) { tag in
                                            let active = record.annotation.rejectionTags.contains(tag)
                                            Button(tag) {
                                                vm.updateAnnotation(for: record.id) { ann in
                                                    if active {
                                                        ann.rejectionTags.removeAll { $0 == tag }
                                                    } else {
                                                        ann.rejectionTags.append(tag)
                                                    }
                                                }
                                            }
                                            .font(.caption2)
                                            .buttonStyle(.bordered)
                                            .tint(active ? .red : .secondary)
                                            .controlSize(.mini)
                                        }
                                    }
                                }
                                .padding(8)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.red.opacity(0.28)))
                            }

                            Text("Notes:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            SafePromptTextView(
                                text: Binding(
                                    get: { record.annotation.notes },
                                    set: { val in vm.updateAnnotation(for: record.id) { $0.notes = val } }
                                ),
                                placeholder: "Add notes about what worked or needs fixing...",
                                font: .systemFont(ofSize: 12)
                            )
                            .id("notes-\(record.id.uuidString)")
                            .frame(height: 68)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))

                            // Tags
                            HStack {
                                TextField("Add tag...", text: $newTagText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .onSubmit { addTag(to: record.id) }
                                Button("Add") { addTag(to: record.id) }
                                    .controlSize(.small)
                            }
                            if !record.annotation.tags.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 4) {
                                        ForEach(record.annotation.tags, id: \.self) { tag in
                                            HStack(spacing: 3) {
                                                Text("#\(tag)").font(.caption2)
                                                Button {
                                                    vm.updateAnnotation(for: record.id) {
                                                        $0.tags.removeAll { $0 == tag }
                                                    }
                                                } label: {
                                                    Image(systemName: "xmark").font(.system(size: 8))
                                                }
                                                .buttonStyle(.plain)
                                            }
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                                        }
                                    }
                                }
                            }
                        }
                        .padding(4)
                    }

                    // Immutable Reproducibility Recipe Card (Fixes Bugs 1a, 1c, 1f)
                    GroupBox("Immutable Recipe (Provenance)") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                recipeRow("Seed", "\(String(record.recipe.seed)) (\(record.recipe.seedMode))")
                                Button {
                                    vm.copySeed(record.recipe.seed)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .help("Copy Seed")
                            }
                            recipeRow("Model", record.recipe.modelFile)
                            recipeRow("Sampler", "\(record.recipe.sampler) · \(record.recipe.steps) steps")
                            recipeRow("Size", "\(record.recipe.width)×\(record.recipe.height)")
                            recipeRow("Guidance", String(format: "CFG %.1f · Embed %.1f · Shift %.1f", record.recipe.guidanceScale, record.recipe.guidanceEmbed, record.recipe.shift))
                            if !record.recipe.loras.isEmpty {
                                recipeRow("LoRAs", record.recipe.loras.map { "\($0.file) @ \(String(format: "%.2f", $0.weight))" }.joined(separator: ", "))
                            }

                            Text("Exact Prompt Used:")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                            Text(record.recipe.prompt)
                                .font(.caption2)
                                .textSelection(.enabled)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))

                            HStack(spacing: 6) {
                                Button("Edit in Qwen Studio") {
                                    vm.openInEditStudio(record)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("Recreate Exact") {
                                    vm.loadRecipe(record.recipe, lockSeed: true, sourceBaselineId: record.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("Remix Baseline") {
                                    vm.loadRecipe(record.recipe, lockSeed: false, sourceBaselineId: record.id)
                                }
                                .controlSize(.small)
                            }
                            .padding(.top, 2)

                            HStack(spacing: 6) {
                                Button("Copy Recipe JSON") {
                                    vm.copyRecipeJSON(record.recipe)
                                }
                                .controlSize(.small)

                                Button("Split / Fork from Here…") {
                                    vm.presentSplitProjectSheet(
                                        sourceProjectId: record.projectId,
                                        anchorGenerationId: record.id
                                    )
                                }
                                .controlSize(.small)

                                Button("Reveal in Finder") {
                                    vm.revealInFinder(record: record)
                                }
                                .controlSize(.small)
                            }

                            HStack(spacing: 6) {
                                Button("Export PNG + Recipe") {
                                    vm.exportPNGWithRecipe(record: record)
                                }
                                .controlSize(.small)

                                Button("Export Clean PNG") {
                                    vm.exportCleanPNG(record: record)
                                }
                                .controlSize(.small)
                                .help("Export PNG with all embedded recipe and text metadata removed")
                            }
                        }
                        .padding(4)
                    }

                    // Configurable VLM Image Interrogation (Requirement 1g)
                    GroupBox("Image Interrogation (Vision LLM)") {
                        VStack(alignment: .leading, spacing: 8) {
                            let cachedModels = vm.cachedVLMModels
                            Picker("VLM Model", selection: Binding(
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
                            .font(.caption)

                            Picker("Preset", selection: $vm.selectedInterrogationPresetId) {
                                ForEach(InterrogationPreset.defaults) { preset in
                                    Text(preset.name).tag(preset.id)
                                }
                            }
                            .font(.caption)
                            .onChange(of: vm.selectedInterrogationPresetId) { _, newId in
                                if let found = InterrogationPreset.defaults.first(where: { $0.id == newId }) {
                                    vm.customInterrogationPrompt = found.prompt
                                }
                            }

                            SafePromptTextView(
                                text: $vm.customInterrogationPrompt,
                                placeholder: "Question or instruction for the Vision LLM...",
                                font: .systemFont(ofSize: 11.5)
                            )
                            .frame(height: 58)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))

                            HStack {
                                Button {
                                    vm.interrogateSelected()
                                } label: {
                                    if vm.isInterrogating {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Label("Interrogate Image", systemImage: "eye")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(vm.isInterrogating)

                                Spacer()
                                Button("VLM Settings") {
                                    vm.showSettingsSheet = true
                                }
                                .controlSize(.mini)
                            }

                            if let latest = record.interrogations.first {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(latest.modelID.components(separatedBy: "/").last ?? latest.modelID)
                                            .font(.caption2.weight(.semibold))
                                        Spacer()
                                        Text(String(format: "%.1fs", latest.durationSeconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(latest.outputText)
                                        .font(.caption)
                                        .textSelection(.enabled)
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                                    HStack {
                                        Button("Use as Draft Prompt") {
                                            vm.mutateActiveProject { $0.draft.recipe.prompt = latest.outputText }
                                            vm.showStatus("Loaded interrogation text into prompt")
                                        }
                                        .controlSize(.mini)
                                        Button("Copy Text") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(latest.outputText, forType: .string)
                                        }
                                        .controlSize(.mini)
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(4)
                    }
                }
                .padding(12)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("Select a generation to inspect its immutable recipe, add titles & notes, or run VLM interrogation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    HStack {
                        Button("Import Recipe JSON...") { vm.showImportRecipeSheet = true }
                            .controlSize(.small)
                        Button("Load Recipe from PNG...") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.png]
                            if panel.runModal() == .OK, let url = panel.url {
                                vm.importRecipeFromPNG(url: url)
                            }
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func addTag(to recordId: UUID) {
        let cleaned = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        vm.updateAnnotation(for: recordId) { ann in
            if !ann.tags.contains(cleaned) {
                ann.tags.append(cleaned)
            }
        }
        newTagText = ""
    }

    private func dimensionStepper(_ label: String, value: Binding<Int>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption.weight(.semibold))
            TextField(label, value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospacedDigit())
                .frame(width: 58)
            Stepper("", value: value, in: 256...2048, step: 64)
                .labelsHidden()
        }
    }

    private func aspectButton(_ label: String, _ w: Int, _ h: Int) -> some View {
        Button(label) {
            vm.mutateActiveProject {
                $0.draft.recipe.width = w
                $0.draft.recipe.height = h
            }
        }
        .controlSize(.mini)
    }

    private func labeledSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func recipeRow(_ key: String, _ val: String) -> some View {
        HStack(alignment: .top) {
            Text(key)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(val)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Native AppKit inspector ribbon bar immune to SwiftUI rapid-click focus freezes and
/// `WKWebView`/`NSTextView` hit-test stealing. Accepts first mouse on every click and
/// cleanly resigns stale inspector responders before switching tabs.
public struct InspectorRibbonBar: NSViewRepresentable {
    @Binding public var selection: InspectorTab

    public init(selection: Binding<InspectorTab>) {
        self._selection = selection
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .centerY
        stack.spacing = 3

        for (index, tab) in InspectorTab.allCases.enumerated() {
            let btn = RibbonTabNSButton(tab: tab, tag: index)
            btn.target = context.coordinator
            btn.action = #selector(Coordinator.tabClicked(_:))
            stack.addArrangedSubview(btn)
        }
        updateButtons(in: stack, selected: selection)
        return stack
    }

    public func updateNSView(_ stack: NSStackView, context: Context) {
        context.coordinator.parent = self
        updateButtons(in: stack, selected: selection)
    }

    private func updateButtons(in stack: NSStackView, selected: InspectorTab) {
        for case let btn as RibbonTabNSButton in stack.arrangedSubviews {
            btn.isTabSelected = (btn.tab == selected)
        }
    }

    @MainActor
    public final class Coordinator: NSObject {
        var parent: InspectorRibbonBar

        init(_ parent: InspectorRibbonBar) {
            self.parent = parent
        }

        @objc func tabClicked(_ sender: RibbonTabNSButton) {
            // Resign any active NSTextView / WKWebView inside the outgoing inspector pane so
            // rapid tab transitions never wedge AppKit's responder chain or tracking areas.
            if let window = sender.window, window.firstResponder !== window {
                window.makeFirstResponder(nil)
            }
            if parent.selection != sender.tab {
                parent.selection = sender.tab
            }
        }
    }
}

public final class RibbonTabNSButton: NSButton {
    public let tab: InspectorTab
    public var isTabSelected: Bool = false {
        didSet { updateAppearance() }
    }
    private var isHovered = false {
        didSet { updateAppearance() }
    }

    init(tab: InspectorTab, tag: Int) {
        self.tab = tab
        super.init(frame: .zero)
        self.tag = tag
        self.title = tab.rawValue
        self.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: tab.rawValue)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        self.imagePosition = .imageAbove
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.setButtonType(.momentaryChange)
        self.font = .systemFont(ofSize: 9.5, weight: .medium)
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.translatesAutoresizingMaskIntoConstraints = false
        self.heightAnchor.constraint(equalToConstant: 38).isActive = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    private func updateAppearance() {
        let fg: NSColor = isTabSelected ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        contentTintColor = fg
        attributedTitle = NSAttributedString(
            string: tab.rawValue,
            attributes: [
                .font: NSFont.systemFont(ofSize: 9.5, weight: isTabSelected ? .semibold : .regular),
                .foregroundColor: fg
            ]
        )
        if isTabSelected {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.20).cgColor
        } else if isHovered {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
