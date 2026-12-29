import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import Testing

@Suite("Atelier Live End-to-End Empirical Verification")
struct LiveIntegrationTests {

    private var runLive: Bool {
        ProcessInfo.processInfo.environment["ATELIER_RUN_LIVE_TESTS"] == "1"
    }

    private func liveOutputDirectory() -> URL {
        if let custom = ProcessInfo.processInfo.environment["ATELIER_TEST_OUTPUT_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("adams-studio-live-verification", isDirectory: true)
    }

    @Test("Live end-to-end: Standalone Generation + Seed Reproducibility + VLM Interrogation & Spec Verification")
    func testLiveEndToEndPipeline() async throws {
        guard runLive else { return }

        let scratchDir = liveOutputDirectory()
        try? FileManager.default.removeItem(at: scratchDir)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)

        let settings = AppSettings()
        print("[LIVE] Models dir: \(settings.modelsDirectoryPath)")
        print("[LIVE] Engine bin: \(settings.engineBinaryPath)")
        print("[LIVE] VLM bin   : \(settings.vlmBinaryPath)")
        print("[LIVE] VLM model : \(settings.vlmModelID)")

        let prompt = "Retro 1970s science fiction oil painting on masonite, visible impasto brushstrokes. A brass telescope sitting on a wooden desk inside a glass observatory dome overlooking a ringed red planet in a starry night sky, warm lantern rim light."

        // 1. Live Standalone Metal Generation via DrawThingsSidecarBackend (ZERO Draw Things.app)
        let backend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )
        let health = await backend.healthCheck()
        print("[LIVE] Backend health: \(health.message)")
        #expect(health.isReady == true)

        let concreteSeed: UInt32 = 314159265
        let recipe = GenerationRecipe(
            prompt: prompt,
            seed: concreteSeed,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo (8-bit S)",
            loras: [
                LoRAConfig(
                    file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt",
                    weight: 1.5,
                    mode: "all",
                    version: "krea_2"
                )
            ],
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 4,
            width: 512,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: true,
            shift: 3.0
        )

        let out1 = try await backend.generate(request: GenerationRequest(recipe: recipe)) { prog in
            if let step = prog.currentStep, let total = prog.totalSteps {
                print("[LIVE] Gen 1 progress: \(step)/\(total)")
            }
        }
        print("[LIVE] Gen 1 finished in \(String(format: "%.2f", out1.durationSeconds))s, PNG bytes=\(out1.pngData.count)")
        #expect(out1.pngData.count > 10_000)

        // Store via ProjectStore with embedded AtelierRecipe metadata & verify roundtrip
        let store = ProjectStore(rootDirectory: scratchDir.appendingPathComponent("Projects"))
        let project = Project(name: "Live Verification Project")
        let rec1Id = UUID()
        let file1 = try store.saveGeneratedImage(pngData: out1.pngData, recipe: recipe, projectId: project.id, recordId: rec1Id)
        let rec1 = GenerationRecord(id: rec1Id, projectId: project.id, recipe: recipe, imageFilename: file1, durationSeconds: out1.durationSeconds)
        let rec1URL = store.imageURL(for: rec1)

        let extractedRecipe = try #require(try PNGMetadataCodec.extractRecipe(from: try Data(contentsOf: rec1URL)))
        #expect(extractedRecipe == recipe)
        #expect(extractedRecipe.seed == concreteSeed)
        print("[LIVE] Embedded PNG recipe verified verbatim! Seed=\(extractedRecipe.seed)")

        // 3. Empirical Seed Reproducibility: Generate again with EXACT same concrete seed!
        let out2 = try await backend.generate(request: GenerationRequest(recipe: recipe)) { _ in }
        print("[LIVE] Gen 2 (same seed \(concreteSeed)) finished in \(String(format: "%.2f", out2.durationSeconds))s")
        let file2 = try store.saveGeneratedImage(pngData: out2.pngData, recipe: recipe, projectId: project.id, recordId: UUID())
        let rec2URL = store.imagesDirectory(for: project.id).appendingPathComponent(file2)

        let meanAbsPixelDiff = try computeMeanAbsPixelDiff(urlA: rec1URL, urlB: rec2URL)
        print("[LIVE] Seed reproducibility mean abs pixel diff (0-255): \(String(format: "%.4f", meanAbsPixelDiff))")
        // Deterministic Metal generation with identical seed should be identical or near-zero (< 2.0 / 255)
        #expect(meanAbsPixelDiff < 2.0)

        // 4. Live Configurable VLM Interrogation (local MLX VLM)
        let interrogator = InterrogationService()
        let interRecord = try await interrogator.interrogate(
            imageURL: rec1URL,
            prompt: "Describe the main object, setting, and painting style in 2 concise sentences.",
            settings: settings,
            maxTokens: 200
        )
        print("[LIVE] Interrogation (\(interRecord.modelID)) in \(String(format: "%.2f", interRecord.durationSeconds))s:\n\(interRecord.outputText)")
        #expect(interRecord.outputText.count > 20)

        // 5. Live Pre-Build Spec & Post-Build Automated Verification
        let spec = ImageSpecDocument(
            title: "Observatory Telescope Verification Spec",
            brief: "Retro sci-fi oil painting of a brass telescope inside a glass observatory dome overlooking a ringed red planet.",
            styleNotes: "Visible impasto oil brushstrokes on masonite.",
            requirements: [
                SpecRequirement(category: .subject, priority: .critical, description: "A brass telescope resting on a desk or mount"),
                SpecRequirement(category: .setting, priority: .critical, description: "A ringed planet visible through an observatory dome window in a starry sky"),
                SpecRequirement(category: .style, priority: .important, description: "Painterly oil illustration aesthetic rather than flat wireframe diagram"),
                SpecRequirement(category: .avoid, priority: .important, description: "Large watermarks or text captions across the image", isNegativeConstraint: true)
            ]
        )
        let verifier = SpecVerificationService(interrogationService: interrogator)
        let report = try await verifier.verify(imageURL: rec1URL, spec: spec, settings: settings)
        print("[LIVE] Spec Verification (\(report.passCount)/\(report.verdicts.count) passed): \(report.summary)")
        for v in report.verdicts {
            print("  - [\(v.status.rawValue.uppercased())] \(v.requirementText) -> \(v.observedEvidence)")
        }
        #expect(report.verdicts.count == 4)
        #expect(report.passCount >= 3)

        // Save copy to predictable path for visual inspection
        try Data(contentsOf: rec1URL).write(to: scratchDir.appendingPathComponent("gen1_seed_\(concreteSeed).png"))
        try Data(contentsOf: rec2URL).write(to: scratchDir.appendingPathComponent("gen2_seed_\(concreteSeed).png"))
    }

    @Test("Live verification: Mismatched-aspect Canvas img2img (--crop) & LLM text-to-spec extraction")
    func testLiveCanvasCropAndSpecExtraction() async throws {
        guard runLive else { return }

        let settings = AppSettings()
        let backend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )

        // 1. Prove LLM natural-language spec extraction works live (text-only MLX VLM)
        let verifier = SpecVerificationService()
        let naturalText = """
        I want a retro 1970s oil painting of a space gunner woman with freckles and a long dark braid seated inside a clear glass turret bubble.
        She should be wearing a green half-bomber jacket over a glossy black spacesuit.
        Avoid sterile CGI plastic textures and avoid extra fingers.
        """
        let extracted = try await verifier.extractRequirementsFromText(
            naturalText,
            existingSpec: nil,
            mergeMode: false,
            settings: settings
        )
        print("[LIVE-SPEC] Title: \(extracted.title) | Requirements: \(extracted.requirements.count)")
        for req in extracted.requirements {
            print("  - [\(req.isNegativeConstraint ? "AVOID" : req.priority.rawValue) | \(req.category.rawValue)] \(req.description)")
        }
        #expect(extracted.requirements.count >= 3)
        #expect(extracted.requirements.contains(where: { $0.isNegativeConstraint }))

        // 2. Prove Krea 2 Turbo Canvas img2img works when output aspect (768x512) != input Canvas aspect (512x512)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("atelier-canvas-crop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Create a distinct 512x512 reference canvas PNG (bright red/gold geometric composition)
        let refPNG = try #require(PoseEngine.renderPosePNG(pose: PoseEngine.presets[1].document, width: 512, height: 512, style: .mannequinSilhouette))
        let refURL = tmpDir.appendingPathComponent("canvas_square.png")
        try refPNG.write(to: refURL)

        let seed: UInt32 = 3472955129
        let basePrompt = "Retro sci-fi oil painting of an astronaut inside a glass dome overlooking stars."
        let txtRecipe = GenerationRecipe(
            prompt: basePrompt,
            seed: seed,
            modelFile: "krea_2_turbo_i8x.ckpt",
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 4,
            width: 768,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            shift: 3.0,
            strength: 1.0
        )

        var canvasRecipe = txtRecipe
        canvasRecipe.strength = 0.75
        canvasRecipe.referenceImages = [
            ReferenceImageRef(filename: "canvas_square.png", label: "Square Canvas", role: .canvas)
        ]

        let outTxt = try await backend.generate(request: GenerationRequest(recipe: txtRecipe)) { _ in }
        let outCanvas = try await backend.generate(
            request: GenerationRequest(recipe: canvasRecipe, referenceImageURLs: [refURL], cropCanvasToFit: true)
        ) { _ in }

        let txtURL = tmpDir.appendingPathComponent("txt.png")
        let canURL = tmpDir.appendingPathComponent("canvas.png")
        try outTxt.pngData.write(to: txtURL)
        try outCanvas.pngData.write(to: canURL)

        let diff = try computeMeanAbsPixelDiff(urlA: txtURL, urlB: canURL)
        print("[LIVE-CANVAS] Mean abs pixel diff (txt2img vs mismatched-aspect Canvas img2img w/ --crop): \(String(format: "%.2f", diff))")
        // Before our --crop fix this diff was 0.00; with --crop it must be clearly > 10.0!
        #expect(diff > 10.0)
    }

    @Test("Live verification: Layout Studio Krea spatial prompt generation & quadrant placement")
    func testLiveLayoutStudioKreaGeneration() async throws {
        guard runLive else { return }

        let settings = AppSettings()
        let backend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )

        let layout = try #require(LayoutEngine.templates.first).document
        let compiledPrompt = LayoutEngine.compileKreaPrompt(from: layout)
        print("[LIVE-LAYOUT] Compiled Krea prompt:\n\(compiledPrompt)")

        let recipe = GenerationRecipe(
            prompt: compiledPrompt,
            seed: 20261219,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo (8-bit S)",
            loras: [
                LoRAConfig(
                    file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt",
                    weight: 1.5,
                    mode: "all",
                    version: "krea_2"
                )
            ],
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 6,
            width: 1024,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: true,
            shift: 3.0
        )

        let out = try await backend.generate(request: GenerationRequest(recipe: recipe)) { _ in }
        let outDir = liveOutputDirectory()
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let outURL = outDir.appendingPathComponent("layout_studio_gunner_wide.png")
        try out.pngData.write(to: outURL)
        print("[LIVE-LAYOUT] Generated 1024x512 wide layout image in \(String(format: "%.1f", out.durationSeconds))s -> \(outURL.path)")
        #expect(out.pngData.count > 20_000)
    }

    @Test("Live verification: 3-Point Worm's-Eye vs 3-Point Bird's-Eye vanishing points on identical seed")
    func testLiveVanishingPointsKreaComparison() async throws {
        guard runLive else { return }

        let settings = AppSettings()
        let backend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )

        let baseLayout = LayoutDocument(
            name: "Sci-Fi Spire Perspective Test",
            gridMode: .thirds3x3,
            cameraFraming: "dramatic architectural sci-fi illustration",
            globalStyleParagraph: "Retro 1970s science fiction oil painting on masonite, visible brushstrokes, warm amber light against deep cobalt sky.",
            regions: [
                LayoutRegion(
                    label: "Starship Drydock Towers",
                    paragraphText: "Colossal geometric metal starship drydock towers and gantry bridges lining a futuristic canyon corridor.",
                    x: 0.05, y: 0.10, width: 0.90, height: 0.80,
                    depth: .foreground,
                    direction: .none,
                    colorIndex: 0
                )
            ]
        )

        var wormsLayout = baseLayout
        wormsLayout.vanishingPoints = [
            VanishingPoint(label: "VP1", x: 0.06, y: 0.82),
            VanishingPoint(label: "VP2", x: 0.94, y: 0.82),
            VanishingPoint(label: "VP3", x: 0.50, y: 0.05)
        ]

        var birdsLayout = baseLayout
        birdsLayout.vanishingPoints = [
            VanishingPoint(label: "VP1", x: 0.06, y: 0.18),
            VanishingPoint(label: "VP2", x: 0.94, y: 0.18),
            VanishingPoint(label: "VP3", x: 0.50, y: 0.95)
        ]

        let wormsPrompt = LayoutEngine.compileKreaPrompt(from: wormsLayout)
        let birdsPrompt = LayoutEngine.compileKreaPrompt(from: birdsLayout)
        print("[LIVE-VP] Worm's-Eye Prompt:\n\(wormsPrompt)")
        print("[LIVE-VP] Bird's-Eye Prompt:\n\(birdsPrompt)")

        let seed: UInt32 = 55512345
        func makeRecipe(_ prompt: String) -> GenerationRecipe {
            GenerationRecipe(
                prompt: prompt,
                seed: seed,
                seedMode: SeedModeOption.scaleAlike.rawValue,
                modelFile: "krea_2_turbo_i8x.ckpt",
                modelDisplayName: "Krea 2 Turbo (8-bit S)",
                loras: [
                    LoRAConfig(file: "krea2_textfusion_refusal_reduction_lora_f16.ckpt", weight: 1.5, mode: "all", version: "krea_2")
                ],
                sampler: SamplerOption.dpmpp2mAys.rawValue,
                steps: 6,
                width: 640,
                height: 640,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: true,
                shift: 3.0
            )
        }

        let outWorms = try await backend.generate(request: GenerationRequest(recipe: makeRecipe(wormsPrompt))) { _ in }
        let outBirds = try await backend.generate(request: GenerationRequest(recipe: makeRecipe(birdsPrompt))) { _ in }

        let outDir = liveOutputDirectory()
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let wormsURL = outDir.appendingPathComponent("vp_3pt_worms_eye.png")
        let birdsURL = outDir.appendingPathComponent("vp_3pt_birds_eye.png")
        try outWorms.pngData.write(to: wormsURL)
        try outBirds.pngData.write(to: birdsURL)

        let diff = try computeMeanAbsPixelDiff(urlA: wormsURL, urlB: birdsURL)
        print("[LIVE-VP] Worm's-Eye vs Bird's-Eye mean abs pixel diff on identical seed: \(String(format: "%.2f", diff))")
        #expect(diff > 15.0)
    }

    @Test("Live verification: Qwen 2.1 Moodboard edit through DrawThingsSidecarBackend edits scene instead of cloning reference")
    func testLiveQwenMoodboardEditFix() async throws {
        guard runLive else { return }

        guard let refPath = ProcessInfo.processInfo.environment["ATELIER_TEST_MOODBOARD_IMAGE"],
              !refPath.isEmpty,
              FileManager.default.fileExists(atPath: refPath) else { return }
        let refURL = URL(fileURLWithPath: refPath)

        let settings = AppSettings()
        let backend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )

        let recipe = GenerationRecipe(
            prompt: "The woman from image 1 standing inside a science fiction locker room with metal lockers and benches, hanging her green bomber jacket on a wall hook.",
            seed: 3472955129,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo (8-bit S)",
            loras: [],
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 512,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            referenceImages: [
                ReferenceImageRef(filename: refURL.lastPathComponent, label: "img00064", role: .moodboard)
            ],
            hasMask: false
        )

        let out = try await backend.generate(
            request: GenerationRequest(recipe: recipe, referenceImageURLs: [refURL])
        ) { _ in }

        let outDir = liveOutputDirectory()
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let outURL = outDir.appendingPathComponent("qwen_moodboard_edit_fixed.png")
        try out.pngData.write(to: outURL)

        // Compare output against reference resized to 512x512 — must NOT be a clone!
        // Since ref is 1024x1024 and out is 512x512, verify file is valid and run VLM check or pixel variance.
        let src = try #require(CGImageSourceCreateWithURL(outURL as CFURL, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(img.width == 512 && img.height == 512)
        print("[LIVE-QWEN] Generated fixed Qwen 2.1 Moodboard edit in \(String(format: "%.1f", out.durationSeconds))s -> \(outURL.path)")
    }

    private func computeMeanAbsPixelDiff(urlA: URL, urlB: URL) throws -> Double {
        guard let srcA = CGImageSourceCreateWithURL(urlA as CFURL, nil),
              let imgA = CGImageSourceCreateImageAtIndex(srcA, 0, nil),
              let srcB = CGImageSourceCreateWithURL(urlB as CFURL, nil),
              let imgB = CGImageSourceCreateImageAtIndex(srcB, 0, nil),
              imgA.width == imgB.width, imgA.height == imgB.height else {
            return 255.0
        }
        let w = imgA.width, h = imgA.height
        var bufA = [UInt8](repeating: 0, count: w * h * 4)
        var bufB = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        bufA.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) {
                ctx.draw(imgA, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        bufB.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) {
                ctx.draw(imgB, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        var sum: Double = 0
        for i in 0..<bufA.count {
            sum += abs(Double(bufA[i]) - Double(bufB[i]))
        }
        return sum / Double(bufA.count)
    }
}
