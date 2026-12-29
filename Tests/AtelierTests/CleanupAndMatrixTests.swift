import AppKit
import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import StudioExtensions
import StudioUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

@Suite("Cleanup, Compare Split-Wipe, Status Bar, and Batch Matrix Verification")
struct CleanupAndMatrixTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidPNG(width: Int = 256, height: Int = 256, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return mutable as Data
    }

    // MARK: - 1. Krea Analyzer Tab Removal & Architecture Simplification

    @Test("InspectorTab and ExtensionRegistry exclude Krea Analyzer cleanly while legacy AppSettings still decode")
    func testKreaAnalyzerRemovedCleanly() throws {
        let tabs = InspectorTab.allCases
        #expect(tabs == [.generate, .inspect, .specVerify, .poseStudio, .layoutStudio])
        #expect(tabs.count == 5)

        let extIds = ExtensionRegistry.builtInExtensions().map(\.metadata.id)
        #expect(!extIds.contains("krea-prompt-analyzer"))
        #expect(extIds.count == 3)

        // Legacy settings.json containing removed Krea Analyzer keys must still decode gracefully
        let legacyJSON = """
        {
          "modelsDirectoryPath": "/tmp/models",
          "kreaAnalyzerBaseURL": "http://127.0.0.1:7861",
          "autoReleaseKreaMPSBeforeGenerate": true
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.modelsDirectoryPath == "/tmp/models")
    }

    // MARK: - 2. Compare Split-Wipe Exact Alignment (Fixes Image 3 Bug)

    @Test("SplitWipeLayout maps slider ratio 1:1 to fitted image width across wide, square, and portrait containers")
    func testSplitWipeExactAlignment() {
        // Reproduces Image 3: wide viewport (1200x400) displaying a centered square (1024x1024) image
        let wideContainer = CGSize(width: 1200, height: 400)
        let squareImg = CGSize(width: 1024, height: 1024)

        for ratio in [CGFloat(0.0), 0.05, 0.25, 0.5, 0.75, 0.95, 1.0] {
            let layout = SplitWipeLayout.compute(
                imageSize: squareImg,
                containerSize: wideContainer,
                padding: 12,
                zoomScale: 1.0,
                splitRatio: ratio
            )
            // Fitted image must be square (height-limited to 400 - 24 = 376), NOT 1200px wide!
            #expect(layout.fittedSize.width == 376)
            #expect(layout.fittedSize.height == 376)
            // Wipe position must match ratio * fittedSize.width (NOT ratio * 1200!)
            #expect(abs(layout.wipeX - layout.fittedSize.width * ratio) < 0.001)
            // Drag roundtrip must recover exact ratio
            let roundtrip = SplitWipeLayout.ratio(forDragX: layout.wipeX, fittedWidth: layout.fittedSize.width)
            #expect(abs(roundtrip - ratio) < 0.001)
        }

        // Portrait image in wide container
        let portraitLayout = SplitWipeLayout.compute(
            imageSize: CGSize(width: 768, height: 1344),
            containerSize: CGSize(width: 1000, height: 500),
            padding: 12,
            zoomScale: 1.5,
            splitRatio: 0.3
        )
        #expect(abs(portraitLayout.wipeX / portraitLayout.fittedSize.width - 0.3) < 0.001)
    }

    // MARK: - 3. Batch Matrix Attribute Sweep (Min / Max / Step & Guards)

    @Test("SweepableAttribute generates exact IEEE-754-safe values and validates bad inputs")
    func testAttributeSweepGenerationAndValidation() throws {
        // Steps: 4..16 step 4 -> [4, 8, 12, 16]
        let stepsRes = SweepableAttribute.steps.generateNumericValues(min: 4, max: 16, step: 4)
        #expect(try stepsRes.get() == [4, 8, 12, 16])

        // CFG: 1.0..5.5 step 1.5 -> [1.0, 2.5, 4.0, 5.5]
        let cfgRes = SweepableAttribute.guidanceScale.generateNumericValues(min: 1.0, max: 5.5, step: 1.5)
        #expect(try cfgRes.get() == [1.0, 2.5, 4.0, 5.5])

        // Strength: 0.4..1.0 step 0.2 -> [0.4, 0.6, 0.8, 1.0] (no floating-point endpoint drop!)
        let strengthRes = SweepableAttribute.strength.generateNumericValues(min: 0.4, max: 1.0, step: 0.2)
        #expect(try strengthRes.get() == [0.4, 0.6, 0.8, 1.0])

        // Width snaps to multiples of 64
        let widthRes = SweepableAttribute.width.generateNumericValues(min: 512, max: 1024, step: 256)
        #expect(try widthRes.get() == [512, 768, 1024])

        // Invalid step / range / cap guards
        if case .failure(.invalidStep) = SweepableAttribute.steps.generateNumericValues(min: 4, max: 12, step: 0) {
            // expected
        } else {
            Issue.record("Expected invalidStep error for step=0")
        }

        if case .failure(.invalidRange) = SweepableAttribute.guidanceScale.generateNumericValues(min: 8.0, max: 2.0, step: 1.0) {
            // expected
        } else {
            Issue.record("Expected invalidRange error for max < min")
        }

        if case .failure(.tooManySteps) = SweepableAttribute.guidanceScale.generateNumericValues(min: 1.0, max: 10.0, step: 0.1) {
            // expected
        } else {
            Issue.record("Expected tooManySteps error for > 24 runs")
        }

        // Verify recipe mutation for CFG sweep preserves locked seed
        let base = GenerationRecipe(prompt: "Vintage spacesuit portrait", seed: 424242, steps: 8, guidanceScale: 1.0)
        let plan = try MatrixSweepBuilder.buildNumericAttributePlan(
            baseRecipe: base,
            attribute: .guidanceScale,
            min: 1.0,
            max: 4.0,
            step: 1.5
        ).get()
        #expect(plan.jobs.count == 3)
        #expect(plan.jobs.map(\.recipe.guidanceScale) == [1.0, 2.5, 4.0])
        #expect(plan.jobs.allSatisfy { $0.recipe.seed == 424242 })
        #expect(plan.jobs.map(\.settingLabel) == ["CFG = 1.0", "CFG = 2.5", "CFG = 4.0"])
    }

    // MARK: - 4. Model Defaults Comparison Sweep (Krea Turbo, Krea Raw, MOSS, Qwen Turbo)

    @Test("Model Defaults sweep runs same prompt & seed across Krea Turbo, Krea Raw, MOSS, and Qwen Turbo with isolated per-model defaults")
    func testModelDefaultsComparisonPlan() throws {
        let models = [
            ModelDescriptor(file: "krea_2_turbo_i8x.ckpt", name: "Krea 2 Turbo (8-bit S)", version: "krea_2"),
            ModelDescriptor(file: "krea_2_raw_q8p.ckpt", name: "Krea 2 Raw", version: "krea_2"),
            ModelDescriptor(file: "moss_image_sft_i8x.ckpt", name: "MOSS Image SFT (8-bit S)", version: "moss_image"),
            ModelDescriptor(file: "qwen_image_2.1_turbo_i8x.ckpt", name: "Qwen Image 2.1 Turbo (8-bit S)", version: "qwen_image_2_1", modifier: "kontext")
        ]
        let loras = [
            LoRADescriptor(file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt", name: "Krea 2 Refusal Reduction", version: "krea_2")
        ]

        // Default selection picks all 4 canonical models
        let defaultFiles = MatrixSweepBuilder.defaultSelectedModelFiles(from: models)
        #expect(defaultFiles == models.map(\.file))

        let base = GenerationRecipe(
            prompt: "Retro 1970s sci-fi oil painting of an orbital lighthouse.",
            negativePrompt: "watermark",
            seed: 987654321,
            modelFile: "krea_2_turbo_i8x.ckpt",
            loras: [LoRAConfig(file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt", weight: 1.5, mode: "all", version: "krea_2")],
            width: 1344,
            height: 768
        )

        let plan = try MatrixSweepBuilder.buildModelDefaultsPlan(
            baseRecipe: base,
            models: models,
            customProfiles: [:],
            availableLoRAs: loras,
            preserveDraftDimensions: true
        ).get()

        #expect(plan.jobs.count == 4)
        #expect(plan.run.fixedSeed == 987654321)

        // All 4 keep identical prompt, negative prompt, seed, and preserved draft dimensions (1344x768)
        for job in plan.jobs {
            #expect(job.recipe.prompt == base.prompt)
            #expect(job.recipe.negativePrompt == base.negativePrompt)
            #expect(job.recipe.seed == 987654321)
            #expect(job.recipe.width == 1344 && job.recipe.height == 768)
            #expect(job.recipe.hasMask == false)
            #expect(job.recipe.strength == 1.0)
        }

        // Krea 2 Turbo defaults
        #expect(plan.jobs[0].recipe.steps == 8)
        #expect(plan.jobs[0].recipe.guidanceScale == 1.0)
        #expect(plan.jobs[0].recipe.loras.count == 1)
        #expect(plan.jobs[0].recipe.loras[0].weight == 1.5)

        // Krea 2 Raw defaults
        #expect(plan.jobs[1].recipe.steps == 40)
        #expect(plan.jobs[1].recipe.guidanceScale == 3.5)
        #expect(plan.jobs[1].recipe.loras.count == 1)
        #expect(plan.jobs[1].recipe.loras[0].weight == 1.0)

        // MOSS Image SFT defaults (ZERO Krea LoRA leakage!)
        #expect(plan.jobs[2].recipe.steps == 25)
        #expect(plan.jobs[2].recipe.guidanceScale == 3.0)
        #expect(plan.jobs[2].recipe.shift == 5.0)
        #expect(plan.jobs[2].recipe.sampler == SamplerOption.ddimTrailing.rawValue)
        #expect(plan.jobs[2].recipe.loras.isEmpty)

        // Qwen Image 2.1 Turbo defaults (ZERO Krea LoRA leakage!)
        #expect(plan.jobs[3].recipe.steps == 8)
        #expect(plan.jobs[3].recipe.guidanceScale == 1.0)
        #expect(plan.jobs[3].recipe.shift == 6.5)
        #expect(plan.jobs[3].recipe.sampler == SamplerOption.ddimTrailing.rawValue)
        #expect(plan.jobs[3].recipe.loras.isEmpty)
    }

    // MARK: - 5. On-Demand Sweep Filmstrip Rendering & Persistence

    @Test("SweepFilmstripRenderer produces valid labeled contact-sheet PNG and sweepRuns persist cleanly")
    func testSweepFilmstripRenderingAndPersistence() throws {
        let tmp = try makeTempDir("atelier-filmstrip-test")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        var project = Project(name: "Filmstrip Proof")

        let colors: [(UInt8, UInt8, UInt8, String, String)] = [
            (210, 80, 60, "Krea 2 Turbo (8-bit S)", "DPM++ 2M AYS · 8 st · CFG 1.0 · Sh 3.0"),
            (60, 145, 220, "Krea 2 Raw", "DPM++ 2M AYS · 40 st · CFG 3.5 · Sh 3.0"),
            (85, 190, 115, "MOSS Image SFT (8-bit S)", "DDIM Trailing · 25 st · CFG 3.0 · Sh 5.0"),
            (180, 110, 225, "Qwen Image 2.1 Turbo (8-bit S)", "DDIM Trailing · 8 st · CFG 1.0 · Sh 6.5")
        ]

        var items: [MatrixSweepItem] = []
        var frames: [SweepFilmstripRenderer.Frame] = []
        for (idx, c) in colors.enumerated() {
            let recId = UUID()
            let recipe = GenerationRecipe(prompt: "Sci-fi lighthouse on a misty cliff", seed: 777777, width: 256, height: 256)
            let png = try makeSolidPNG(width: 256, height: 256, r: c.0, g: c.1, b: c.2)
            let filename = try store.saveGeneratedImage(pngData: png, recipe: recipe, projectId: project.id, recordId: recId)
            let seq = project.allocateSequenceNumber()
            let rec = GenerationRecord(
                id: recId,
                projectId: project.id,
                recipe: recipe,
                imageFilename: filename,
                durationSeconds: Double(idx + 2) * 1.4,
                sequenceNumber: seq
            )
            project.generations.append(rec)
            items.append(MatrixSweepItem(generationId: recId, settingLabel: c.3, detailSubtitle: c.4))
            frames.append(SweepFilmstripRenderer.Frame(
                sequenceCode: rec.sequenceCode,
                settingLabel: c.3,
                detailSubtitle: c.4,
                durationSeconds: rec.durationSeconds,
                imageURL: store.imageURL(for: rec)
            ))
        }

        let run = MatrixSweepRun(
            title: "Model Defaults (4 models)",
            sweepKindSummary: MatrixSweepKind.modelDefaults.rawValue,
            sweptAttributeLabel: "Model",
            basePrompt: "Sci-fi lighthouse on a misty cliff",
            fixedSeed: 777777,
            commonSettingsSummary: "Seed 777777 · 256×256 · Same Prompt",
            items: items
        )
        project.draft.sweepRuns = [run]
        try store.save(project)

        // Verify persistence roundtrip
        let reloaded = try store.loadAllProjects()
        #expect(reloaded.count == 1)
        #expect(reloaded[0].draft.sweepRuns.count == 1)
        #expect(reloaded[0].draft.sweepRuns[0].items.count == 4)

        // Render on-demand filmstrip PNG & verify valid PNG dimensions
        let renderedPNG = try #require(SweepFilmstripRenderer.renderPNG(run: run, frames: frames))
        #expect(renderedPNG.count > 10_000)
        let imgSrc = try #require(CGImageSourceCreateWithData(renderedPNG as CFData, nil))
        let cgImg = try #require(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        #expect(cgImg.width > 1200)
        #expect(cgImg.height > 400)

        if let dumpDir = ProcessInfo.processInfo.environment["ATELIER_DUMP_VISUAL_PROOF_DIR"] {
            let dirURL = URL(fileURLWithPath: dumpDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? renderedPNG.write(to: dirURL.appendingPathComponent("filmstrip_model_defaults.png"))
        }
    }

    // MARK: - 6. Bottom Status Bar Auto-Dismiss & UI Hosting Smoke Test

    @MainActor
    @Test("StudioViewModel status message auto-dismisses and StudioRootView + BatchMatrixView + SplitWipe mount cleanly")
    func testStatusAutoDismissAndUIHosting() async throws {
        _ = NSApplication.shared
        let tmp = try makeTempDir("atelier-ui-smoke")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(modelsDirectoryPath: tmp.path, engineBinaryPath: "/nonexistent")
        let vm = StudioViewModel(projectStore: store, settings: settings)

        // Auto-dismiss verification
        vm.showStatus("Settings saved", autoDismissAfter: 0.15)
        #expect(vm.statusBannerMessage == "Settings saved")
        for _ in 0..<40 {
            if vm.statusBannerMessage == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(vm.statusBannerMessage == nil)

        // Mount full StudioRootView across Canvas, Compare, and Batch Matrix modes
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: StudioRootView(vm: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 820)
        window.contentView = hosting

        for mode in CenterWorkspaceMode.allCases {
            vm.centerMode = mode
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(vm.centerMode == .matrix)

        // Populate two distinct images & a sweep run for visual proof if requested
        guard let projId = vm.activeProjectId else { Issue.record("Missing active project"); return }
        let recAId = UUID()
        let recBId = UUID()
        let pngA = try makeSolidPNG(width: 256, height: 256, r: 215, g: 95, b: 60)
        let pngB = try makeSolidPNG(width: 256, height: 256, r: 55, g: 145, b: 220)
        let fnameA = try store.saveGeneratedImage(pngData: pngA, recipe: GenerationRecipe(prompt: "Retro sci-fi observatory", seed: 111111, steps: 4, width: 256, height: 256), projectId: projId, recordId: recAId)
        let fnameB = try store.saveGeneratedImage(pngData: pngB, recipe: GenerationRecipe(prompt: "Retro sci-fi observatory", seed: 111111, steps: 12, width: 256, height: 256), projectId: projId, recordId: recBId)
        let recA = GenerationRecord(id: recAId, projectId: projId, recipe: GenerationRecipe(prompt: "Retro sci-fi observatory", seed: 111111, steps: 4, width: 256, height: 256), imageFilename: fnameA, durationSeconds: 2.1, sequenceNumber: 1)
        let recB = GenerationRecord(id: recBId, projectId: projId, recipe: GenerationRecipe(prompt: "Retro sci-fi observatory", seed: 111111, steps: 12, width: 256, height: 256), imageFilename: fnameB, durationSeconds: 5.4, sequenceNumber: 2)
        let sweepRun = MatrixSweepRun(
            title: "Steps Sweep (4 → 12, step 8)",
            sweepKindSummary: "Attribute: Steps",
            sweptAttributeLabel: "Steps",
            basePrompt: "Retro sci-fi observatory",
            fixedSeed: 111111,
            commonSettingsSummary: "Krea 2 Turbo · Seed 111111 · 256×256",
            items: [
                MatrixSweepItem(generationId: recAId, settingLabel: "Steps = 4", detailSubtitle: "DPM++ 2M AYS · CFG 1.0 · Sh 3.0"),
                MatrixSweepItem(generationId: recBId, settingLabel: "Steps = 12", detailSubtitle: "DPM++ 2M AYS · CFG 1.0 · Sh 3.0")
            ]
        )
        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [recB, recA]
            p.draft.selectedGenerationId = recBId
            p.draft.baselineGenerationId = recAId
            p.draft.comparisonGenerationId = recBId
            p.draft.sweepRuns = [sweepRun]
        }
        vm.selectedSweepRunId = sweepRun.id
        vm.renderedFilmstripRunIds.insert(sweepRun.id)

        if let dumpDir = ProcessInfo.processInfo.environment["ATELIER_DUMP_VISUAL_PROOF_DIR"] {
            let dirURL = URL(fileURLWithPath: dumpDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

            func snapshot(_ view: NSView, name: String) {
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: dirURL.appendingPathComponent(name))
                }
            }

            // 1. Batch Matrix Attribute Sweep + On-Demand Filmstrip + Bottom Status Bar + 5-Tab Inspector
            vm.centerMode = .matrix
            vm.matrixSweepKind = .attribute
            vm.showStatus("Settings saved", autoDismissAfter: 60)
            try await Task.sleep(for: .milliseconds(120))
            snapshot(hosting, name: "ui_matrix_attribute_and_statusbar.png")

            // 2. Standalone SplitWipeComparisonView at splitRatio = 0.20 in wide 960x420 viewport
            let imgA = try #require(NSImage(data: pngA))
            let imgB = try #require(NSImage(data: pngB))
            let wipeHost = NSHostingView(rootView: SplitWipeComparisonView(
                leftImage: imgA,
                rightImage: imgB,
                leftLabel: "A · img00001",
                rightLabel: "B · img00002",
                splitRatio: .constant(0.20)
            ).background(Color(nsColor: .underPageBackgroundColor)))
            wipeHost.frame = NSRect(x: 0, y: 0, width: 960, height: 420)
            window.contentView = wipeHost
            try await Task.sleep(for: .milliseconds(80))
            snapshot(wipeHost, name: "ui_compare_split_wipe_20pct.png")
            window.contentView = hosting
        }

        // Deleting a generation prunes it from sweepRuns cleanly
        #expect(vm.activeSweepRuns.count == 1)
        vm.deleteGeneration(recA)
        #expect(vm.activeSweepRuns.first?.items.count == 1)
        vm.deleteGeneration(recB)
        #expect(vm.activeSweepRuns.isEmpty)
    }
}
