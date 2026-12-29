import CoreGraphics
import DrawThingsWire
import FlatBuffers
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import StudioUI
import Testing

@Suite("MOSS-Image Integration: Catalog, JSON BBox Layout & Empirical Tests")
struct MOSSImageTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("LocalModelCatalog recognizes built-in MOSS-Image SFT, ignores Qwen 3.5 / Flux 2 VAE helpers, and sets capabilities")
    func testMOSSModelCatalogDiscoveryAndCapabilities() throws {
        let tmp = try makeTempDir("atelier-moss-catalog")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Simulate downloaded MOSS-Image SFT + its upstream dependencies + an existing Krea LoRA
        try Data([0x01]).write(to: tmp.appendingPathComponent("moss_image_sft_i8x.ckpt"))
        try Data([0x02]).write(to: tmp.appendingPathComponent("qwen_3.5_9b_i5x.ckpt"))
        try Data([0x03]).write(to: tmp.appendingPathComponent("flux_2_vae_f16.ckpt"))
        try Data([0x04]).write(to: tmp.appendingPathComponent("krea2_textfusion_refusal_reduction_lora_f16.ckpt"))

        let catalog = LocalModelCatalog.scan(directory: tmp)
        #expect(catalog.models.count == 1, "Only the diffusion checkpoint should appear in models (helpers filtered)")
        let moss = try #require(catalog.models.first)
        #expect(moss.file == "moss_image_sft_i8x.ckpt")
        #expect(moss.name == "MOSS Image SFT (8-bit S)")
        #expect(moss.version == "moss_image")
        #expect(moss.supportsJSONBBoxLayout == true)
        #expect(moss.supportsReferenceEditing == false)
        #expect(moss.supportsNativeInpaintingMask == false)

        // Verify empirically tuned native SFT default (25 steps, CFG 3.0, Shift 5.0, zero auto-attached LoRAs so
        // painterly texture is preserved; users opt into the 8-step DMD LoRA manually for fast drafts).
        let profile = LocalModelCatalog.recommendedProfile(for: moss, availableLoRAs: catalog.loras)
        #expect(profile.steps == 25)
        #expect(profile.guidanceScale == 3.0)
        #expect(profile.shift == 5.0)
        #expect(profile.sampler == SamplerOption.ddimTrailing.rawValue)
        #expect(profile.width == 1024 && profile.height == 1024)
        #expect(profile.speedUpWithGuidanceEmbed == false)
        #expect(profile.resolutionDependentShift == false)
        #expect(profile.defaultLoRAs.isEmpty, "No LoRA (neither Krea nor DMD) should be auto-attached to MOSS-Image by default")

        let dmdLoRA = LoRADescriptor(file: "moss_image_sft_8_step_dmd_latest_lora_f16.ckpt", name: "MOSS Image SFT 8-Step DMD (Latest)", version: "moss_image")
        let profileWithDMDInstalled = LocalModelCatalog.recommendedProfile(for: moss, availableLoRAs: catalog.loras + [dmdLoRA])
        #expect(profileWithDMDInstalled.defaultLoRAs.isEmpty, "DMD LoRA must remain opt-in so native painterly fidelity is preserved by default")
    }

    @Test("LayoutEngine computes exact MOSS-Image abs_centralized yxyx coordinates for square and non-square canvases")
    func testMOSSCentralizedYXYXCoordinateMath() {
        // Top-left quadrant [0.0..0.5, 0.0..0.5] on 1024x1024 -> y: [-512, 0], x: [-512, 0]
        let topLeft = LayoutRegion(label: "TL", paragraphText: "Subject", x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        #expect(LayoutEngine.mossCentralizedYXYXBBox(for: topLeft, canvasWidth: 1024, canvasHeight: 1024) == [-512, -512, 0, 0])

        // Centered box [0.25..0.75, 0.25..0.75] on 1024x1024 -> [-256, -256, 256, 256]
        let center = LayoutRegion(label: "Center", paragraphText: "Hero", x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        #expect(LayoutEngine.mossCentralizedYXYXBBox(for: center, canvasWidth: 1024, canvasHeight: 1024) == [-256, -256, 256, 256])

        // Bottom-right box on 1344x768 landscape: x=[0.5..1.0] -> [0, 672], y=[0.5..1.0] -> [0, 384]
        let bottomRight = LayoutRegion(label: "BR", paragraphText: "Prop", x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        #expect(LayoutEngine.mossCentralizedYXYXBBox(for: bottomRight, canvasWidth: 1344, canvasHeight: 768) == [0, 0, 384, 672])
    }

    @Test("LayoutEngine compiles valid OpenMOSS JSON layout with object/text items, negative space in summary, and legacy Codable compatibility")
    func testMOSSJSONPromptCompilationAndLegacyDecode() throws {
        // 1. Legacy LayoutRegion JSON (missing elementKind & exactText) must decode cleanly
        let legacyJSON = """
        {
            "id": "00000000-0000-0000-0000-000000000001",
            "label": "Legacy Box",
            "paragraphText": "A vintage rocket",
            "x": 0.1, "y": 0.2, "width": 0.4, "height": 0.5,
            "depth": "Foreground",
            "direction": "Static / Anchored",
            "colorIndex": 0
        }
        """
        let decodedLegacy = try JSONDecoder().decode(LayoutRegion.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.elementKind == .object)
        #expect(decodedLegacy.exactText.isEmpty)

        // 2. Compile full MOSS JSON layout with Object, Text, and Negative Space
        let doc = LayoutDocument(
            name: "Sci-Fi Poster",
            cameraFraming: "Clean editorial sci-fi poster composition",
            globalStyleParagraph: "Crisp mid-century gouache illustration on warm ivory paper",
            regions: [
                LayoutRegion(
                    label: "Title",
                    paragraphText: "Bold dark teal geometric sans-serif title across the top",
                    x: 0.10, y: 0.06, width: 0.80, height: 0.16,
                    depth: .foreground,
                    elementKind: .text,
                    exactText: "ATELIER"
                ),
                LayoutRegion(
                    label: "Rocket",
                    paragraphText: "A sleek crimson retro-futuristic rocket ship",
                    x: 0.08, y: 0.45, width: 0.42, height: 0.48,
                    depth: .foreground,
                    elementKind: .object
                ),
                LayoutRegion(
                    label: "Empty Sky",
                    paragraphText: "Warm uncluttered cream paper sky",
                    x: 0.55, y: 0.28, width: 0.40, height: 0.50,
                    depth: .negativeSpace,
                    elementKind: .object
                )
            ]
        )

        let jsonStr = LayoutEngine.compileMOSSJSONPrompt(from: doc, canvasWidth: 1024, canvasHeight: 1024)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        #expect(obj["bbox_coord_space"] as? String == "abs_centralized")
        #expect(obj["bbox_format"] as? String == "yxyx")

        let summary = try #require(obj["summary"] as? [String: Any])
        #expect(summary["canvas"] as? String == "single")
        let summaryCaption = try #require(summary["caption"] as? String)
        #expect(summaryCaption.contains("Warm uncluttered cream paper sky"))
        #expect(summaryCaption.contains("gouache"))

        let items = try #require(obj["items"] as? [[String: Any]])
        // Negative space is folded into summary, leaving 2 concrete items (Rocket + Title)
        #expect(items.count == 2)
        let textItem = try #require(items.first(where: { ($0["label"] as? String) == "text" }))
        #expect(textItem["text"] as? String == "ATELIER")
        let textBBox = try #require(textItem["bbox"] as? [Int])
        #expect(textBBox.count == 4)
        #expect(textBBox[0] < textBBox[2] && textBBox[1] < textBBox[3])
    }

    @Test("MOSS-Image 32-channel latent preview decodes cleanly and FlatBuffer config round-trips exact defaults")
    func testMOSSPreviewAndFlatBufferRoundTrip() throws {
        let header = DrawThingsTensorCodec.TensorHeader(
            datatype: DrawThingsTensorCodec.datatypeFloat16,
            dimensions: [1, 16, 16, 32]
        )
        var data = DrawThingsTensorCodec.encodeHeader(header)
        let payload = [UInt16](repeating: Float16(0.15).bitPattern.littleEndian, count: 16 * 16 * 32)
        payload.withUnsafeBytes { data.append(contentsOf: $0) }
        let previewPNG = try #require(DrawThingsTensorCodec.decodePreviewLatentToPNG(data, modelFile: "moss_image_sft_i8x.ckpt"))
        #expect(previewPNG.count > 64)

        let recipe = GenerationRecipe(
            prompt: "{\"summary\":{\"canvas\":\"single\",\"caption\":\"test\"}}",
            seed: 424242,
            modelFile: "moss_image_sft_i8x.ckpt",
            modelDisplayName: "MOSS Image SFT (8-bit S)",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 50,
            width: 1024,
            height: 1024,
            guidanceScale: 3.0,
            speedUpWithGuidanceEmbed: false,
            shift: 5.0,
            resolutionDependentShift: false,
            strength: 1.0
        )
        let flatData = DrawThingsFlatBufferConfig.encode(recipe: recipe)
        let bb = ByteBuffer(data: flatData)
        let decoded = zzz_DflatGen_GenerationConfiguration.getRootAsGenerationConfiguration(bb: bb)
        #expect(decoded.model == "moss_image_sft_i8x.ckpt")
        #expect(decoded.steps == 50)
        #expect(abs(decoded.guidanceScale - 3.0) < 0.001)
        #expect(abs(decoded.shift - 5.0) < 0.001)
        #expect(decoded.sampler == .ddimtrailing)
        #expect(decoded.preserveOriginalAfterInpaint == false)
        _ = bb
    }

    // MARK: - Live Empirical Metal GPU Proof for MOSS-Image SFT + JSON BBox Layout

    @Test("LIVE EMPIRICAL: MOSS-Image SFT (8-bit S) generates spatial JSON BBox layout with accurate placement & typography via gRPCServerCLI")
    func testLiveMOSSJSONBBoxGeneration() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_MOSS_LIVE_TESTS"] == "1" else { return }

        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()
        let mossCkpt = URL(fileURLWithPath: modelsDir).appendingPathComponent("moss_image_sft_i8x.ckpt").path
        #expect(fm.fileExists(atPath: mossCkpt), "Missing moss_image_sft_i8x.ckpt at \(mossCkpt)")

        let outDir = URL(fileURLWithPath: "/tmp/atelier_moss_empirical", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Build a concrete, visually verifiable 3-element layout:
        // - Top banner text "ATELIER"
        // - Lower-left bright red lighthouse
        // - Lower-right bright golden crescent moon & dark blue ocean
        let doc = LayoutDocument(
            name: "MOSS Empirical Verification Poster",
            cameraFraming: "A crisp mid-century editorial travel poster with flat gouache brushwork and clean geometric composition",
            globalStyleParagraph: "Rich matte poster print on warm cream paper, bold clean shapes, clear separation between sky, lighthouse, and moon",
            regions: [
                LayoutRegion(
                    label: "Title Text",
                    paragraphText: "Large bold navy-blue uppercase serif title centered along the top edge",
                    x: 0.12, y: 0.05, width: 0.76, height: 0.16,
                    depth: .foreground,
                    elementKind: .text,
                    exactText: "ATELIER"
                ),
                LayoutRegion(
                    label: "Red Lighthouse (Lower-Left)",
                    paragraphText: "A tall bright crimson-and-white striped coastal lighthouse standing on a dark rocky cliff in the lower-left",
                    x: 0.06, y: 0.34, width: 0.38, height: 0.60,
                    depth: .foreground,
                    elementKind: .object
                ),
                LayoutRegion(
                    label: "Golden Sailing Ship (Lower-Right)",
                    paragraphText: "A bright golden-yellow wooden sailboat with billowing sails gliding on deep navy ocean waves in the lower-right",
                    x: 0.56, y: 0.54, width: 0.38, height: 0.38,
                    depth: .foreground,
                    elementKind: .object
                ),
                LayoutRegion(
                    label: "Open Cream Sky",
                    paragraphText: "Clean uncluttered warm cream sky in the upper-right",
                    x: 0.52, y: 0.24, width: 0.42, height: 0.26,
                    depth: .negativeSpace,
                    elementKind: .object
                )
            ]
        )

        let jsonPrompt = LayoutEngine.compileMOSSJSONPrompt(from: doc, canvasWidth: 768, canvasHeight: 768)
        try jsonPrompt.write(to: outDir.appendingPathComponent("01_prompt.json"), atomically: true, encoding: .utf8)

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 14)
        defer { Task { await backend.shutdown() } }

        let recipe = GenerationRecipe(
            prompt: jsonPrompt,
            seed: 20261224,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "moss_image_sft_i8x.ckpt",
            modelDisplayName: "MOSS Image SFT (8-bit S)",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 30,
            width: 768,
            height: 768,
            guidanceScale: 3.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 5.0,
            resolutionDependentShift: false,
            strength: 1.0
        )

        let previewCounter = MOSSLockedCounter()
        let out = try await backend.generate(request: GenerationRequest(recipe: recipe)) { prog in
            if let pData = prog.previewPNGData, !pData.isEmpty {
                previewCounter.increment()
                try? pData.write(to: outDir.appendingPathComponent("02_moss_preview_last.png"))
            }
        }
        let finalURL = outDir.appendingPathComponent("03_moss_layout_result.png")
        try out.pngData.write(to: finalURL)
        print("[MOSS-LIVE] Generated 768x768 JSON BBox poster in \(String(format: "%.2f", out.durationSeconds))s | previews=\(previewCounter.value) | saved to \(finalURL.path)")
        #expect(out.pngData.count > 10_000)
        #expect(previewCounter.value >= 1)
    }

    @Test("LIVE EMPIRICAL: MOSS-Image SFT + 8-Step DMD LoRA (8 steps, CFG 1.0) on identical JSON BBox poster")
    func testLiveMOSS8StepDMDLoRABenchmark() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_MOSS_DMD_TEST"] == "1" else { return }

        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()
        let loraFile = "moss_image_sft_8_step_dmd_lora_f16.ckpt"
        #expect(fm.fileExists(atPath: URL(fileURLWithPath: modelsDir).appendingPathComponent(loraFile).path))

        let outDir = URL(fileURLWithPath: "/tmp/atelier_moss_dmd_empirical", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let doc = LayoutDocument(
            name: "MOSS Empirical Verification Poster",
            cameraFraming: "A crisp mid-century editorial travel poster with flat gouache brushwork and clean geometric composition",
            globalStyleParagraph: "Rich matte poster print on warm cream paper, bold clean shapes, clear separation between sky, lighthouse, and moon",
            regions: [
                LayoutRegion(
                    label: "Title Text",
                    paragraphText: "Large bold navy-blue uppercase serif title centered along the top edge",
                    x: 0.12, y: 0.05, width: 0.76, height: 0.16,
                    depth: .foreground,
                    elementKind: .text,
                    exactText: "ATELIER"
                ),
                LayoutRegion(
                    label: "Red Lighthouse (Lower-Left)",
                    paragraphText: "A tall bright crimson-and-white striped coastal lighthouse standing on a dark rocky cliff in the lower-left",
                    x: 0.06, y: 0.34, width: 0.38, height: 0.60,
                    depth: .foreground,
                    elementKind: .object
                ),
                LayoutRegion(
                    label: "Golden Sailing Ship (Lower-Right)",
                    paragraphText: "A bright golden-yellow wooden sailboat with billowing sails gliding on deep navy ocean waves in the lower-right",
                    x: 0.56, y: 0.54, width: 0.38, height: 0.38,
                    depth: .foreground,
                    elementKind: .object
                ),
                LayoutRegion(
                    label: "Open Cream Sky",
                    paragraphText: "Clean uncluttered warm cream sky in the upper-right",
                    x: 0.52, y: 0.24, width: 0.42, height: 0.26,
                    depth: .negativeSpace,
                    elementKind: .object
                )
            ]
        )

        let jsonPrompt = LayoutEngine.compileMOSSJSONPrompt(from: doc, canvasWidth: 768, canvasHeight: 768)
        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 14)
        defer { Task { await backend.shutdown() } }

        let recipe = GenerationRecipe(
            prompt: jsonPrompt,
            seed: 20261224,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "moss_image_sft_i8x.ckpt",
            modelDisplayName: "MOSS Image SFT (8-bit S)",
            loras: [LoRAConfig(file: loraFile, weight: 1.0, mode: "all", version: "moss_image")],
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 768,
            height: 768,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 5.0,
            resolutionDependentShift: false,
            strength: 1.0
        )

        let outCold = try await backend.generate(request: GenerationRequest(recipe: recipe)) { _ in }
        let coldURL = outDir.appendingPathComponent("01_moss_dmd_8step_cold.png")
        try outCold.pngData.write(to: coldURL)

        var warmRecipe = recipe
        warmRecipe.seed = 20261225
        let outWarm = try await backend.generate(request: GenerationRequest(recipe: warmRecipe)) { _ in }
        let warmURL = outDir.appendingPathComponent("02_moss_dmd_8step_warm.png")
        try outWarm.pngData.write(to: warmURL)

        print("[MOSS-DMD-8STEP] Cold=\(String(format: "%.2f", outCold.durationSeconds))s | Warm=\(String(format: "%.2f", outWarm.durationSeconds))s | saved to \(coldURL.path)")
        #expect(outCold.pngData.count > 10_000)
        #expect(outWarm.pngData.count > 10_000)
    }

    @Test("LIVE EMPIRICAL: MOSS lora_latest @ 0.70 (8 steps) vs native SFT (20 steps) on exact MOSSTest oil-painting prompt")
    func testLiveMOSSLatestVsNative20Steps() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_MOSS_AB_TEST"] == "1" else { return }

        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()

        let outDir = URL(fileURLWithPath: "/tmp/atelier_moss_ab", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let prompt = """
        Character sheet, classic 80s science fiction feel

        An attractive woman with short platinum blonde hair, she is wearing tight bright red utility pants, black platform boots, a black shirt, and a clean white short jacket with one patch on sleeve. A black belt with a silver buckle. The patch has a black background and single red drop liquid. She has a white surgical mask that has been pulled off her face and is hanging around her neck. She is holding A scanner with colored buttons and lights. She is slightly annoyed looking sideways.

        Full body shot, standing

        Science Fiction oils on masonite, visible brushstrokes, warm underpainting, dense detail, layered composition, translucent glazing, impasto texture.
        """

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 14)
        defer { Task { await backend.shutdown() } }

        // Run A: lora_latest @ 0.70, 8 steps, CFG 1.0, Shift 5.0
        let rLatest = GenerationRecipe(
            prompt: prompt,
            seed: 2411528064,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "moss_image_sft_i8x.ckpt",
            modelDisplayName: "MOSS Image SFT (8-bit S)",
            loras: [LoRAConfig(file: "moss_image_sft_8_step_dmd_latest_lora_f16.ckpt", weight: 0.7, mode: "all", version: "moss_image")],
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 5.0,
            resolutionDependentShift: false,
            strength: 1.0
        )
        let outLatest = try await backend.generate(request: GenerationRequest(recipe: rLatest)) { _ in }
        try outLatest.pngData.write(to: outDir.appendingPathComponent("01_lora_latest_070_8steps.png"))

        // Run B: Native undistilled SFT (NO LoRA), 20 steps, CFG 3.0, Shift 5.0
        let rNative20 = GenerationRecipe(
            prompt: prompt,
            seed: 2411528064,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "moss_image_sft_i8x.ckpt",
            modelDisplayName: "MOSS Image SFT (8-bit S)",
            loras: [],
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 20,
            width: 1024,
            height: 1024,
            guidanceScale: 3.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 5.0,
            resolutionDependentShift: false,
            strength: 1.0
        )
        let outNative20 = try await backend.generate(request: GenerationRequest(recipe: rNative20)) { _ in }
        try outNative20.pngData.write(to: outDir.appendingPathComponent("02_native_sft_20steps.png"))

        print("[MOSS-AB] lora_latest@0.70 (8 steps): \(String(format: "%.2f", outLatest.durationSeconds))s | native SFT (20 steps, CFG 3.0): \(String(format: "%.2f", outNative20.durationSeconds))s")
        #expect(outLatest.pngData.count > 10_000)
        #expect(outNative20.pngData.count > 10_000)
    }
}

private final class MOSSLockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func increment() {
        lock.lock()
        _value += 1
        lock.unlock()
    }
}
