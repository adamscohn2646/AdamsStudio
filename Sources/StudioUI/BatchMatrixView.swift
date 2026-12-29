import AppKit
import StudioCore
import SwiftUI

/// Dedicated Batch Matrix workspace:
/// - Sweep any attribute via dropdown with Min / Max / Step (plus discrete Sampler multi-select)
/// - Compare multiple models using each model's verified/custom defaults on the same prompt & seed
/// - Run N Random Seeds or controlled Prompt Token Swaps
/// - On-demand interactive Sweep Filmstrip view + high-res Contact Sheet PNG export
public struct BatchMatrixView: View {
    @Bindable var vm: StudioViewModel
    @State private var filmstripCardWidth: CGFloat = 210
    @State private var previewedFilmstripImage: NSImage? = nil
    @State private var previewedFilmstripRun: MatrixSweepRun? = nil

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                configurationSection
                Divider()
                sweepFilmstripSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: Binding(
            get: { previewedFilmstripImage != nil },
            set: { if !$0 { previewedFilmstripImage = nil; previewedFilmstripRun = nil } }
        )) {
            if let img = previewedFilmstripImage, let run = previewedFilmstripRun {
                FilmstripPNGPreviewSheet(
                    run: run,
                    image: img,
                    onExport: { vm.exportSweepFilmstripPNG(for: run) }
                )
            }
        }
    }

    // MARK: - 1. Matrix Configuration Panel

    private var configurationSection: some View {
        let planResult = vm.buildCurrentMatrixPlan()
        let plannedCount: Int? = {
            if case .success(let plan) = planResult { return plan.jobs.count }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Batch & Controlled Experiment Matrix")
                    .font(.title3.weight(.semibold))
                Text("Sweep any generation attribute with min/max/step, compare model defaults side-by-side on the same prompt, or run seed and prompt-token sweeps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Sweep Type", selection: $vm.matrixSweepKind) {
                ForEach(MatrixSweepKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 660)

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    switch vm.matrixSweepKind {
                    case .randomSeeds:
                        Stepper(
                            "Generate \(vm.matrixSeedCount) images with distinct concrete seeds",
                            value: $vm.matrixSeedCount,
                            in: 2...16
                        )
                        .font(.subheadline)

                    case .attribute:
                        attributeSweepControls

                    case .modelDefaults:
                        modelDefaultsControls

                    case .promptVariants:
                        promptSwapControls
                    }
                }
                .padding(8)
            }
            .frame(maxWidth: 760)

            HStack(spacing: 10) {
                Button {
                    vm.runMatrixSweep()
                } label: {
                    if let count = plannedCount {
                        Label("Run Matrix Batch (\(count) image\(count == 1 ? "" : "s"))", systemImage: "play.fill")
                    } else {
                        Label("Run Matrix Batch", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isGenerating)

                if vm.isGenerating {
                    Button("Cancel Batch", role: .destructive) {
                        vm.cancelGeneration()
                    }
                }

                if case .failure(let err) = planResult, err != .emptyPrompt {
                    Label(err.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
        }
    }

    // MARK: Attribute Sweep (Dropdown + Min / Max / Step)

    private var attributeSweepControls: some View {
        let attr = vm.matrixSweepAttribute
        let activeRecipe = vm.activeProject?.draft.recipe ?? GenerationRecipe()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Attribute", selection: Binding(
                    get: { vm.matrixSweepAttribute },
                    set: { vm.selectMatrixAttribute($0) }
                )) {
                    ForEach(SweepableAttribute.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .frame(maxWidth: 260)

                if !attr.isDiscrete {
                    Text("Current: \(attr.formatValue(attr.currentValue(from: activeRecipe)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button("Defaults") {
                        vm.resetMatrixAttributeDefaults()
                    }
                    .controlSize(.small)
                    .help("Reset Min, Max, and Step to sensible defaults for \(attr.rawValue)")
                } else {
                    Spacer()
                }
            }

            if attr == .loraWeight && activeRecipe.loras.isEmpty {
                Label("No LoRA is attached to the current draft. Add a LoRA in the Generate inspector first.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if attr.isDiscrete {
                Text("Select samplers to compare (uses locked current seed \(String(activeRecipe.seed))):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 165))], alignment: .leading, spacing: 6) {
                    ForEach(SamplerOption.allCases) { opt in
                        let checked = vm.matrixSelectedSamplers.contains(opt)
                        Toggle(opt.rawValue, isOn: Binding(
                            get: { checked },
                            set: { _ in vm.toggleMatrixSamplerSelection(opt) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    numericRangeField("Min", text: $vm.matrixAttrMinText)
                    numericRangeField("Max", text: $vm.matrixAttrMaxText)
                    numericRangeField("Step", text: $vm.matrixAttrStepText)
                    Spacer()
                }

                // Live resolved values preview
                if let minV = Double(vm.matrixAttrMinText.trimmingCharacters(in: .whitespaces)),
                   let maxV = Double(vm.matrixAttrMaxText.trimmingCharacters(in: .whitespaces)),
                   let stepV = Double(vm.matrixAttrStepText.trimmingCharacters(in: .whitespaces)) {
                    switch attr.generateNumericValues(min: minV, max: maxV, step: stepV) {
                    case .success(let vals):
                        HStack(spacing: 6) {
                            Text("Values (\(vals.count)):")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(Array(vals.enumerated()), id: \.offset) { _, val in
                                        Text(attr.formatValue(val))
                                            .font(.caption2.monospacedDigit())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                }
                            }
                            Text("· Seed \(String(activeRecipe.seed))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    case .failure(let err):
                        Text(err.localizedDescription)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func numericRangeField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospacedDigit())
                .frame(width: 96)
        }
    }

    // MARK: Model Defaults Comparison

    private var modelDefaultsControls: some View {
        let models = vm.modelCatalog.models
        let selectedSet = Set(vm.matrixSelectedModelFiles)
        let activeRecipe = vm.activeProject?.draft.recipe ?? GenerationRecipe()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Run your current prompt & seed across each selected model using its own default settings:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Key Models") { vm.selectKeyMatrixModels() }
                    .controlSize(.mini)
                Button("All") { vm.selectAllMatrixModels() }
                    .controlSize(.mini)
                Button("Clear") { vm.clearMatrixModels() }
                    .controlSize(.mini)
            }

            if models.isEmpty {
                Text("No models found in \(vm.settings.modelsDirectoryPath).")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(models) { model in
                        let isSelected = selectedSet.contains(model.file)
                        let hasCustom = vm.settings.customModelProfiles[model.file] != nil
                        let profile = MatrixSweepBuilder.resolvedProfile(
                            for: model,
                            customProfiles: vm.settings.customModelProfiles,
                            availableLoRAs: vm.modelCatalog.loras
                        )
                        let summary = MatrixSweepBuilder.profileSummary(
                            profile,
                            width: vm.matrixPreserveDraftDimensionsForModels ? activeRecipe.width : profile.width,
                            height: vm.matrixPreserveDraftDimensionsForModels ? activeRecipe.height : profile.height
                        )

                        HStack(spacing: 8) {
                            Toggle(isOn: Binding(
                                get: { isSelected },
                                set: { _ in vm.toggleMatrixModelSelection(model.file) }
                            )) {
                                HStack(spacing: 6) {
                                    Text(model.name)
                                        .font(.caption.weight(.semibold))
                                    if hasCustom {
                                        Text("Custom")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)

                            Spacer()

                            Text(summary)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.5)),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                }
            }

            Toggle(
                "Keep current draft dimensions (\(String(activeRecipe.width))×\(String(activeRecipe.height))) across all models",
                isOn: $vm.matrixPreserveDraftDimensionsForModels
            )
            .toggleStyle(.checkbox)
            .font(.caption)
        }
    }

    // MARK: Prompt Token Swap

    private var promptSwapControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Placeholder token in draft prompt (or appended if absent):")
                .font(.caption)
            TextField("{{variant}}", text: $vm.matrixPlaceholderToken)
                .textFieldStyle(.roundedBorder)
            Text("Values (one per line — runs with identical locked seed for controlled A/B comparison):")
                .font(.caption)
            SafePromptTextView(
                text: $vm.matrixVariantValues,
                placeholder: "One variant per line...",
                font: .monospacedSystemFont(ofSize: 12, weight: .regular)
            )
            .frame(height: 110)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
        }
    }

    // MARK: - 2. On-Demand Sweep Filmstrip Section

    private var sweepFilmstripSection: some View {
        let runs = vm.activeSweepRuns

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("Sweep Runs & Filmstrip", systemImage: "film.stack")
                    .font(.headline)
                    .fixedSize()

                if !runs.isEmpty {
                    Picker("Sweep Run", selection: Binding(
                        get: { vm.selectedSweepRun?.id },
                        set: { vm.selectedSweepRunId = $0 }
                    )) {
                        ForEach(runs) { run in
                            Text("\(run.title) (\(run.items.count) img)").tag(Optional(run.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                Spacer()

                if let run = vm.selectedSweepRun {
                    let isShown = vm.renderedFilmstripRunIds.contains(run.id)
                    let frames = vm.resolvedSweepFrames(for: run)

                    Button {
                        if isShown {
                            vm.renderedFilmstripRunIds.remove(run.id)
                        } else {
                            vm.renderedFilmstripRunIds.insert(run.id)
                        }
                    } label: {
                        Label(
                            isShown ? "Hide" : "Show (\(frames.count))",
                            systemImage: isShown ? "eye.slash" : "film"
                        )
                        .font(.caption)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(frames.isEmpty)

                    Button {
                        if let data = vm.renderSweepFilmstripPNG(for: run), let nsImg = NSImage(data: data) {
                            previewedFilmstripRun = run
                            previewedFilmstripImage = nsImg
                        } else {
                            vm.lastErrorMessage = "No completed images available to render filmstrip."
                        }
                    } label: {
                        Label("Preview PNG", systemImage: "photo.on.rectangle")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(frames.isEmpty)
                    .help("Render a high-resolution labeled filmstrip PNG on demand")

                    Button {
                        vm.exportSweepFilmstripPNG(for: run)
                    } label: {
                        Label("Export PNG", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(frames.isEmpty)

                    Button(role: .destructive) {
                        vm.deleteSweepRun(id: run.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this sweep run entry (keeps generated images in the project)")
                }
            }

            if let run = vm.selectedSweepRun {
                let frames = vm.resolvedSweepFrames(for: run)
                let isShown = vm.renderedFilmstripRunIds.contains(run.id)

                HStack(spacing: 10) {
                    Text(run.commonSettingsSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isShown && !frames.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Slider(value: $filmstripCardWidth, in: 140...340, step: 10)
                                .frame(width: 110)
                                .help("Adjust filmstrip frame size")
                        }
                    }
                }

                if frames.isEmpty {
                    Text(vm.isGenerating ? "Waiting for first sweep image to finish…" : "No images remain in this sweep run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else if !isShown {
                    HStack(spacing: 10) {
                        Image(systemName: "film")
                            .foregroundStyle(.secondary)
                        Text("Filmstrip ready for \(frames.count) image\(frames.count == 1 ? "" : "s") — click \"Render Filmstrip\" to load images on demand.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Render Filmstrip") {
                            vm.renderedFilmstripRunIds.insert(run.id)
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(frames, id: \.record.id) { pair in
                                filmstripCard(item: pair.item, record: pair.record)
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 2)
                    }
                }
            } else {
                Text("Run any batch sweep above to capture a sweep run and view or export an annotated filmstrip.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    private func filmstripCard(item: MatrixSweepItem, record: GenerationRecord) -> some View {
        let isSelected = record.id == vm.activeProject?.draft.selectedGenerationId
        let isBaseline = record.id == vm.activeProject?.draft.baselineGenerationId
        let isBest = record.id == vm.activeProject?.currentBestGenerationId
        let imageURL = vm.projectStore.imageURL(for: record)
        let imgHeight = (filmstripCardWidth * CGFloat(record.recipe.height) / max(1, CGFloat(record.recipe.width)))
            .clamped(to: 110...340)

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                FilmstripCardThumbnail(url: imageURL, width: filmstripCardWidth, height: imgHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 4) {
                    Text(record.sequenceCode)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)

                    if isBaseline {
                        Text("A")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.88), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.white)
                    }

                    if isBest {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 9))
                            .padding(3)
                            .background(Color.yellow, in: Circle())
                            .foregroundStyle(.black)
                    }
                }
                .padding(6)
            }
            .onTapGesture {
                vm.selectGeneration(record)
            }

            // Sweep-dependent setting label & detail subtitle
            VStack(alignment: .leading, spacing: 2) {
                Text(item.settingLabel)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)

                Text(item.detailSubtitle + (record.durationSeconds > 0 ? String(format: " · %.1fs", record.durationSeconds) : ""))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Button("Canvas") {
                    vm.selectGeneration(record)
                    vm.centerMode = .canvas
                }
                .controlSize(.mini)

                Button("Set A") {
                    vm.setAsBaseline(record)
                }
                .controlSize(.mini)
                .help("Set as Comparison Baseline (A)")

                Button("Compare") {
                    vm.setForComparison(record)
                }
                .controlSize(.mini)
                .help("Compare against Baseline (A)")

                Spacer()

                Button {
                    vm.toggleCurrentBest(record)
                } label: {
                    Image(systemName: isBest ? "crown.fill" : "crown")
                        .font(.caption2)
                        .foregroundStyle(isBest ? .yellow : .secondary)
                }
                .buttonStyle(.borderless)
                .help(isBest ? "Current Best — click to clear" : "Mark as Current Best")
            }
        }
        .padding(8)
        .frame(width: filmstripCardWidth + 16)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isSelected ? Color.accentColor : Color.secondary.opacity(0.22),
                    lineWidth: isSelected ? 2 : 1
                )
        )
    }
}

private struct FilmstripCardThumbnail: View {
    let url: URL
    let width: CGFloat
    let height: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .frame(width: width, height: height)
        .task(id: url) {
            image = await LocalImageCache.shared.loadThumbnail(url: url, maxPixelSize: 640)
        }
    }
}

private struct FilmstripPNGPreviewSheet: View {
    let run: MatrixSweepRun
    let image: NSImage
    let onExport: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.title)
                        .font(.headline)
                    Text("\(Int(image.size.width))×\(Int(image.size.height)) px · \(run.items.count) frames")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Export PNG…") {
                    onExport()
                }
                .buttonStyle(.borderedProminent)
                Button("Close") {
                    dismiss()
                }
            }

            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: 1100)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(minWidth: 780, minHeight: 520)
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
