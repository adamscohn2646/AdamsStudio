import CoreGraphics
import CryptoKit
import Darwin
import DrawThingsWire
import FlatBuffers
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import StudioExtensions
import StudioUI
import Testing
import UniformTypeIdentifiers

@Suite("gRPC Engine Migration: Unit & Empirical Live Tests")
struct GRPCMigrationTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestPNG(
        width: Int,
        height: Int,
        pixelGenerator: (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)
    ) throws -> Data {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixelGenerator(x, y)
                let idx = (y * width + x) * 4
                rgba[idx] = p.r
                rgba[idx + 1] = p.g
                rgba[idx + 2] = p.b
                rgba[idx + 3] = p.a
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.last.rawValue)
        let data = Data(rgba)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let cgImage = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let mutable = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return mutable as Data
    }

    private func decodeRGBA(from pngData: Data) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let src = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = img.width
        let h = img.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, rgba)
    }

    // MARK: - 1. Tensor Codec Unit Tests

    @Test("Tensor codec encodes 68-byte CCV header and round-trips 3-channel RGB PNG accurately")
    func testTensorCodecRGBRoundTrip() throws {
        let png = try makeTestPNG(width: 16, height: 12) { x, y in
            (UInt8(x * 16), UInt8(y * 20), 180, 255)
        }
        let tensorData = try DrawThingsTensorCodec.encodeImageTensor(
            imageData: png,
            targetSize: nil,
            cropToFit: false,
            preserveAlpha: false
        )

        let header = try DrawThingsTensorCodec.parseHeader(from: tensorData)
        #expect(header.identifier == 0)
        #expect(header.type == DrawThingsTensorCodec.memoryCPU)
        #expect(header.format == DrawThingsTensorCodec.formatNHWC)
        #expect(header.datatype == DrawThingsTensorCodec.datatypeFloat16)
        #expect(header.dimensions == [1, 12, 16, 3])
        #expect(tensorData.count == 68 + 12 * 16 * 3 * 2)

        let decodedPNG = try DrawThingsTensorCodec.decodeImageTensorToPNG(tensorData)
        let decoded = try decodeRGBA(from: decodedPNG)
        #expect(decoded.width == 16)
        #expect(decoded.height == 12)

        // Verify sample pixel (x=10, y=5): expected (160, 100, 180)
        let idx = (5 * 16 + 10) * 4
        #expect(abs(Int(decoded.bytes[idx]) - 160) <= 2)
        #expect(abs(Int(decoded.bytes[idx + 1]) - 100) <= 2)
        #expect(abs(Int(decoded.bytes[idx + 2]) - 180) <= 2)
        #expect(decoded.bytes[idx + 3] == 255)
    }

    @Test("Tensor codec preserves alpha-first [A, R, G, B] layout for Qwen 2.1 RGBA round-trip")
    func testTensorCodecQwenRGBARoundTrip() throws {
        let png = try makeTestPNG(width: 8, height: 8) { x, _ in
            x < 4 ? (240, 40, 20, 255) : (0, 0, 0, 0)
        }
        let tensorData = try DrawThingsTensorCodec.encodeImageTensor(
            imageData: png,
            targetSize: nil,
            cropToFit: false,
            preserveAlpha: true
        )
        let header = try DrawThingsTensorCodec.parseHeader(from: tensorData)
        #expect(header.dimensions == [1, 8, 8, 4])

        let decodedPNG = try DrawThingsTensorCodec.decodeImageTensorToPNG(tensorData)
        let decoded = try decodeRGBA(from: decodedPNG)
        let opaqueIdx = (4 * 8 + 1) * 4
        let transparentIdx = (4 * 8 + 6) * 4
        #expect(decoded.bytes[opaqueIdx + 3] == 255)
        #expect(abs(Int(decoded.bytes[opaqueIdx]) - 240) <= 2)
        #expect(decoded.bytes[transparentIdx + 3] == 0)
    }

    @Test("Mask tensor codec encodes 2D NC(H,W) UInt8 with exact Draw Things 0=retain / 2=inpaint convention")
    func testMaskTensorCodecConvention() throws {
        let shapes = [EditMarkupShape(kind: .rectangle, color: .red, x: 0.25, y: 0.25, width: 0.5, height: 0.5)]
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 64, height: 64, shapes: shapes, invert: false))
        let maskTensor = try DrawThingsTensorCodec.encodeMaskTensor(maskImageData: maskPNG, width: 64, height: 64)

        let header = try DrawThingsTensorCodec.parseHeader(from: maskTensor)
        #expect(header.datatype == DrawThingsTensorCodec.datatypeUInt8)
        #expect(header.dimensions == [64, 64])
        #expect(maskTensor.count == 68 + 64 * 64)

        // Corner (2, 2) is outside box -> must be 0 (retain original)
        let cornerByte = maskTensor[68 + 2 * 64 + 2]
        #expect(cornerByte == 0)

        // Center (32, 32) is inside box -> must be 2 (explicit inpaint mask)
        let centerByte = maskTensor[68 + 32 * 64 + 32]
        #expect(centerByte == 2)

        // Verify inverted mask flips corner and center!
        let invPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 64, height: 64, shapes: shapes, invert: true))
        let invTensor = try DrawThingsTensorCodec.encodeMaskTensor(maskImageData: invPNG, width: 64, height: 64)
        #expect(invTensor[68 + 2 * 64 + 2] == 2)
        #expect(invTensor[68 + 32 * 64 + 32] == 0)
    }

    @Test("Preview latent decoder produces valid PNGs for 64ch (Qwen 2.1), 16ch (Krea 2), 32ch (Flux 2), and 4ch (SDXL)")
    func testPreviewLatentDecoders() throws {
        for (channels, model) in [(64, "qwen_image_2.1_turbo_i8x.ckpt"), (16, "krea_2_turbo_i8x.ckpt"), (32, "flux_2.ckpt"), (4, "sd_xl_turbo.ckpt")] {
            let header = DrawThingsTensorCodec.TensorHeader(
                datatype: DrawThingsTensorCodec.datatypeFloat16,
                dimensions: [1, 16, 16, channels]
            )
            var data = DrawThingsTensorCodec.encodeHeader(header)
            let payload = [UInt16](repeating: Float16(0.25).bitPattern.littleEndian, count: 16 * 16 * channels)
            payload.withUnsafeBytes { data.append(contentsOf: $0) }

            let previewPNG = try #require(DrawThingsTensorCodec.decodePreviewLatentToPNG(data, modelFile: model))
            let decoded = try decodeRGBA(from: previewPNG)
            #expect(decoded.width == 16)
            #expect(decoded.height == 16)
        }
    }

    // MARK: - 2. FlatBuffer Configuration Round-Trip Test

    @Test("FlatBuffer config builder accurately round-trips all generation fields, LoRAs, ControlNets, and mask parameters")
    func testFlatBufferConfigRoundTrip() throws {
        let recipe = GenerationRecipe(
            prompt: "Test prompt",
            negativePrompt: "blurry",
            seed: 3240987607,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            loras: [LoRAConfig(file: "my_lora_f16.ckpt", weight: 1.25, mode: "base")],
            controls: [ControlNetConfig(file: "controlnet_pose_f16.ckpt", weight: 0.85, guidanceStart: 0.1, guidanceEnd: 0.9, controlMode: "control", inputOverride: "pose")],
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1152,
            height: 896,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 0.85,
            clipSkip: 2,
            maskBlur: 4.5,
            maskBlurOutset: 8,
            preserveOriginalAfterInpaint: true,
            hasMask: true
        )

        let flatData = DrawThingsFlatBufferConfig.encode(recipe: recipe)
        let bb = ByteBuffer(data: flatData)
        let decoded = zzz_DflatGen_GenerationConfiguration.getRootAsGenerationConfiguration(bb: bb)

        #expect(decoded.model == "qwen_image_2.1_turbo_i8x.ckpt")
        #expect(decoded.startWidth == 18)   // 1152 / 64
        #expect(decoded.startHeight == 14)  // 896 / 64
        #expect(decoded.seed == 3240987607)
        #expect(decoded.steps == 8)
        #expect(decoded.sampler == .ddimtrailing)
        #expect(decoded.seedMode == .scalealike)
        #expect(abs(decoded.shift - 6.5) < 0.001)
        #expect(abs(decoded.strength - 0.85) < 0.001)
        #expect(decoded.resolutionDependentShift == false)
        #expect(decoded.speedUpWithGuidanceEmbed == false)
        #expect(abs(decoded.maskBlur - 4.5) < 0.001)
        #expect(decoded.maskBlurOutset == 8)
        #expect(decoded.preserveOriginalAfterInpaint == true)
        #expect(decoded.lorasCount == 1)
        #expect(decoded.loras(at: 0)?.file == "my_lora_f16.ckpt")
        #expect(abs((decoded.loras(at: 0)?.weight ?? 0) - 1.25) < 0.001)
        #expect(decoded.loras(at: 0)?.mode == .base)
        #expect(decoded.controlsCount == 1)
        #expect(decoded.controls(at: 0)?.file == "controlnet_pose_f16.ckpt")
        #expect(abs((decoded.controls(at: 0)?.weight ?? 0) - 0.85) < 0.001)
        #expect(decoded.controls(at: 0)?.controlMode == .control)
        #expect(decoded.controls(at: 0)?.inputOverride == .pose)
        _ = bb
    }

    // MARK: - 3. gRPC Request Builder (Explicit Canvas vs Moodboard, Masks, Hints)

    @Test("gRPC backend keeps Moodboard strictly in shuffle hints (not Canvas) and wires masks + ControlNet hints cleanly")
    func testGRPCRequestExplicitRolesAndMask() async throws {
        let tmp = try makeTempDir("atelier-grpc-req")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let imgA = tmp.appendingPathComponent("mood.png")
        let imgB = tmp.appendingPathComponent("pose.png")
        let maskURL = tmp.appendingPathComponent("mask.png")
        try makeTestPNG(width: 64, height: 64) { _, _ in (200, 100, 50, 255) }.write(to: imgA)
        try makeTestPNG(width: 64, height: 64) { _, _ in (20, 220, 80, 255) }.write(to: imgB)
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(
            width: 64,
            height: 64,
            shapes: [EditMarkupShape(x: 0.25, y: 0.25, width: 0.5, height: 0.5)]
        ))
        try maskPNG.write(to: maskURL)

        let backend = DrawThingsGRPCBackend(binaryPath: "/nonexistent", modelsDirectoryPath: tmp.path)

        // Case A: Explicit Moodboard + Pose Guide (NO Canvas, NO Mask) -> grpcReq.hasImage MUST be false!
        let recipeA = GenerationRecipe(
            prompt: "Wide deck with three cannons",
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            width: 64,
            height: 64,
            referenceImages: [
                ReferenceImageRef(filename: "mood.png", label: "Cannon", role: .moodboard, weight: 0.8),
                ReferenceImageRef(filename: "pose.png", label: "Pose", role: .poseGuide, weight: 1.2)
            ]
        )
        let reqA = try await backend.buildGRPCRequest(
            from: GenerationRequest(recipe: recipeA, referenceImageURLs: [imgA, imgB]),
            modelsDirectory: tmp
        )
        #expect(reqA.hasImage == false, "Moodboard-only request must NOT populate canvas image field")
        #expect(reqA.hasMask == false)
        #expect(reqA.hints.count == 2)
        #expect(reqA.hints.first(where: { $0.hintType == "shuffle" })?.tensors.first?.weight == Float(0.8))
        #expect(reqA.hints.first(where: { $0.hintType == "pose" })?.tensors.first?.weight == Float(1.2))
        #expect(reqA.contents.count == 2)

        // Case B: Explicit Canvas + Inpaint Mask -> both request.image and request.mask populated with SHA-256 content hashes!
        let recipeB = GenerationRecipe(
            prompt: "Add red lantern",
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            width: 64,
            height: 64,
            referenceImages: [
                ReferenceImageRef(filename: "mood.png", label: "Base", role: .canvas, weight: 1.0)
            ],
            hasMask: true
        )
        let reqB = try await backend.buildGRPCRequest(
            from: GenerationRequest(recipe: recipeB, referenceImageURLs: [imgA], maskImageURL: maskURL),
            modelsDirectory: tmp
        )
        #expect(reqB.hasImage == true)
        #expect(reqB.hasMask == true)
        #expect(reqB.image.count == 32)
        #expect(reqB.mask.count == 32)
        let hashes = Set(reqB.contents.map { Data(SHA256.hash(data: $0)) })
        #expect(hashes.contains(reqB.image))
        #expect(hashes.contains(reqB.mask))

        // Regression guard for Qwen 2.1 red-tint bug:
        // Canvas (`grpcReq.image`) MUST be 3-channel RGB `[1, H, W, 3]`, NEVER 4-channel `[A, R, G, B]`,
        // because upstream `LocalImageGenerator.imageWithMask` copies original channels 0,1,2 directly into RGB.
        let canvasTensorData = try #require(reqB.contents.first { Data(SHA256.hash(data: $0)) == reqB.image })
        let canvasHeader = try DrawThingsTensorCodec.parseHeader(from: canvasTensorData)
        #expect(canvasHeader.dimensions == [1, 64, 64, 3], "Canvas tensor must be 3-channel RGB, got \(canvasHeader.dimensions)")
    }

    // MARK: - 4. Self-Seed Collision Guard & Inpaint Edit Mode Unit Test

    @MainActor
    @Test("Self-seed collision guard detects same-model/same-seed chaining and Edit Mode renders pixel mask cleanly")
    func testSelfSeedCollisionAndEditInpaintMode() throws {
        let tmp = try makeTempDir("atelier-seed-guard")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ProjectStore(rootDirectory: tmp.appendingPathComponent("Projects"))
        let settings = AppSettings(
            modelsDirectoryPath: tmp.path,
            engineBackendMode: .grpcServer,
            grpcServerBinaryPath: "/nonexistent",
            autoBumpSeedOnSelfCollision: true
        )
        let vm = StudioViewModel(projectStore: store, settings: settings)
        let projectId = try #require(vm.activeProjectId)

        let png = try makeTestPNG(width: 128, height: 128) { _, _ in (50, 100, 200, 255) }
        let recId = UUID()
        let recRecipe = GenerationRecipe(
            prompt: "Original cannon",
            seed: 3240987606,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            width: 128,
            height: 128
        )
        let imgFile = try store.saveGeneratedImage(pngData: png, recipe: recRecipe, projectId: projectId, recordId: recId)
        let record = GenerationRecord(id: recId, projectId: projectId, recipe: recRecipe, imageFilename: imgFile, durationSeconds: 2.0, sequenceNumber: 29)

        vm.mutateActiveProject(immediateSave: true) { p in
            p.generations = [record]
            p.draft.selectedGenerationId = recId
            p.draft.recipe.modelFile = "qwen_image_2.1_turbo_i8x.ckpt"
            p.draft.recipe.seed = 3240987606
            p.draft.seedLocked = true
        }

        // Attach img00029 as Moodboard reference -> MUST detect self-seed collision!
        vm.addGenerationToReferences(record, role: .moodboard)
        #expect(vm.selfSeedCollisionSourceLabel == "img00029")

        // Bumping seed clears the collision!
        vm.bumpSeed()
        #expect(vm.activeProject?.draft.recipe.seed == 3240987607)
        #expect(vm.selfSeedCollisionSourceLabel == nil)

        // Open in Edit Studio while Qwen 2.1 is active -> defaults to `.editWithBox` (visual red box editing) with zero hidden refs
        vm.openInEditStudio(record)
        #expect(vm.activeProject?.draft.editSession.editMode == .editWithBox)
        #expect(vm.editDisplayMode == .sideBySide)

        vm.addEditMarkupShape(EditMarkupShape(kind: .ellipse, color: .red, x: 0.3, y: 0.3, width: 0.4, height: 0.4))

        // In `.editWithBox`, sends NO mask and burns red outline into Moodboard Img 1 (zero hidden refs!)
        var frozenBox = try #require(vm.activeProject?.draft.recipe)
        let boxMask = try vm.prepareEditRecipe(for: try #require(vm.activeProject), recipe: &frozenBox)
        #expect(boxMask == nil)
        #expect(frozenBox.hasMask == false)
        #expect(frozenBox.referenceImages.count == 1)
        #expect(frozenBox.referenceImages.first?.role == .moodboard)

        // Switching to `.lockOutside` sends the CLEAN unmodified source as Canvas + protective pixel mask (NO gray square!)
        let cleanSourceFilename = try #require(vm.activeProject?.draft.editSession.sourceFilename)
        vm.mutateActiveProject { $0.draft.editSession.editMode = .lockOutside }
        var frozenLock = try #require(vm.activeProject?.draft.recipe)
        let maskURL = try vm.prepareEditRecipe(for: try #require(vm.activeProject), recipe: &frozenLock)
        #expect(maskURL != nil)
        #expect(frozenLock.hasMask == true)
        #expect(frozenLock.referenceImages.count == 1, "Zero hidden state: only Edit Source Canvas ref should be sent")
        #expect(frozenLock.referenceImages.first?.role == .canvas)
        #expect(frozenLock.referenceImages.first?.filename == cleanSourceFilename, "Lock Outside MUST send the clean unmodified source image (never a gray-filled copy!)")
        if let mURL = maskURL {
            #expect(FileManager.default.fileExists(atPath: mURL.path))
        }
    }

    // MARK: - 5. LIVE EMPIRICAL INTEGRATION TESTS (Real gRPCServerCLI + Real Models on Metal)

    @Test("LIVE EMPIRICAL: gRPCServerCLI lifecycle, crash auto-restart, T2I + live previews, explicit Qwen Moodboard + warm cache, and pixel-verified Inpainting Mask")
    func testLiveGRPCServerEndToEndEmpiricalSuite() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_GRPC_LIVE_TESTS"] == "1" else {
            return
        }

        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()

        #expect(fm.isExecutableFile(atPath: grpcBinary), "Missing gRPCServerCLI at \(grpcBinary)")
        #expect(fm.fileExists(atPath: modelsDir), "Missing models dir at \(modelsDir)")

        let outDir = URL(fileURLWithPath: "/tmp/atelier_grpc_empirical", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let backend = DrawThingsGRPCBackend(
            binaryPath: grpcBinary,
            modelsDirectoryPath: modelsDir,
            weightsCacheGB: 12
        )

        do {
            try await runLiveSuite(backend: backend, outDir: outDir)
            await backend.shutdown()
        } catch {
            await backend.shutdown()
            throw error
        }
    }

    private func runLiveSuite(backend: DrawThingsGRPCBackend, outDir: URL) async throws {

        // --- TEST A: Health Check + Text-to-Image (Krea 2 Turbo) + Live Step Previews ---
        let healthBefore = await backend.healthCheck()
        #expect(healthBefore.isReady == true)

        let previewCounter = LockedCounter()
        let stepCounter = LockedCounter()
        var kreaRecipe = GenerationRecipe(
            prompt: "A vibrant cobalt blue vintage wooden sailboat on calm turquoise water, sunlit clouds, oil painting",
            seed: 777123,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo",
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 8,
            width: 512,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: true,
            shift: 3.0,
            resolutionDependentShift: false,
            strength: 1.0
        )

        let t2iOut = try await backend.generate(request: GenerationRequest(recipe: kreaRecipe)) { prog in
            if prog.currentStep != nil { stepCounter.increment() }
            if let pData = prog.previewPNGData, !pData.isEmpty {
                previewCounter.increment()
                try? pData.write(to: outDir.appendingPathComponent("01_t2i_preview_last.png"))
            }
        }
        let t2iURL = outDir.appendingPathComponent("01_t2i_krea_512.png")
        try t2iOut.pngData.write(to: t2iURL)
        let t2iDecoded = try decodeRGBA(from: t2iOut.pngData)
        #expect(t2iDecoded.width == 512 && t2iDecoded.height == 512)
        #expect(stepCounter.value >= 1, "Expected live step progress updates")
        #expect(previewCounter.value >= 1, "Expected live intermediate preview PNGs from gRPC server")

        let ep1 = try #require(await backend.serverEndpoint())
        print("[EMPIRICAL-A] Krea T2I: \(String(format: "%.2f", t2iOut.durationSeconds))s | steps=\(stepCounter.value) | livePreviews=\(previewCounter.value) | serverPID=\(ep1.pid) port=\(ep1.port)")

        // --- TEST B: Warm Weights Cache Proof (2nd Krea generation on same warm server) ---
        kreaRecipe.seed = 777124
        let warmOut = try await backend.generate(request: GenerationRequest(recipe: kreaRecipe)) { _ in }
        try warmOut.pngData.write(to: outDir.appendingPathComponent("02_t2i_krea_warm_512.png"))
        print("[EMPIRICAL-B] Krea T2I Warm Run: \(String(format: "%.2f", warmOut.durationSeconds))s vs Cold Run: \(String(format: "%.2f", t2iOut.durationSeconds))s")

        // --- TEST C: True Pixel-Level Inpainting Mask Proof (Preserve Outside, Edit Inside!) ---
        // Mask ONLY a 200x200 center square [0.30..0.70, 0.30..0.70] and paint a bright neon red glowing cube inside!
        let maskShape = EditMarkupShape(kind: .rectangle, color: .red, x: 0.30, y: 0.30, width: 0.40, height: 0.40)
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 512, height: 512, shapes: [maskShape]))
        let maskFileURL = outDir.appendingPathComponent("03_inpaint_mask.png")
        try maskPNG.write(to: maskFileURL)

        let inpaintRecipe = GenerationRecipe(
            prompt: "A giant glowing bright neon red Rubik's cube floating in the middle of the frame, vibrant crimson light",
            seed: 999444,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "krea_2_turbo_i8x.ckpt",
            modelDisplayName: "Krea 2 Turbo",
            sampler: SamplerOption.dpmpp2mAys.rawValue,
            steps: 8,
            width: 512,
            height: 512,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: true,
            shift: 3.0,
            resolutionDependentShift: false,
            strength: 1.0,
            maskBlur: 2.0,
            maskBlurOutset: 0,
            preserveOriginalAfterInpaint: true,
            referenceImages: [
                ReferenceImageRef(filename: "01_t2i_krea_512.png", label: "Base", role: .canvas, weight: 1.0)
            ],
            hasMask: true
        )
        let inpaintOut = try await backend.generate(
            request: GenerationRequest(recipe: inpaintRecipe, referenceImageURLs: [t2iURL], maskImageURL: maskFileURL)
        ) { _ in }
        try inpaintOut.pngData.write(to: outDir.appendingPathComponent("04_inpaint_result.png"))

        let afterDecoded = try decodeRGBA(from: inpaintOut.pngData)
        #expect(afterDecoded.width == 512 && afterDecoded.height == 512)

        // Empirically measure pixel Mean Absolute Error OUTSIDE mask (border 0..<100) vs INSIDE mask (180..<330)
        var outsideDiffSum: Double = 0
        var outsideCount: Double = 0
        var insideDiffSum: Double = 0
        var insideCount: Double = 0

        for y in 0..<512 {
            for x in 0..<512 {
                let idx = (y * 512 + x) * 4
                let dr = abs(Double(t2iDecoded.bytes[idx]) - Double(afterDecoded.bytes[idx]))
                let dg = abs(Double(t2iDecoded.bytes[idx + 1]) - Double(afterDecoded.bytes[idx + 1]))
                let db = abs(Double(t2iDecoded.bytes[idx + 2]) - Double(afterDecoded.bytes[idx + 2]))
                let avg = (dr + dg + db) / 3.0

                if x < 100 || x >= 412 || y < 100 || y >= 412 {
                    outsideDiffSum += avg
                    outsideCount += 1
                } else if x >= 180 && x < 332 && y >= 180 && y < 332 {
                    insideDiffSum += avg
                    insideCount += 1
                }
            }
        }
        let outsideMAE = outsideDiffSum / max(1, outsideCount)
        let insideMAE = insideDiffSum / max(1, insideCount)
        print("[EMPIRICAL-C] True Inpainting Mask Proof: outsideMAE=\(String(format: "%.3f", outsideMAE)) (must be < 2.0) | insideMAE=\(String(format: "%.2f", insideMAE)) (must be > 20.0) | duration=\(String(format: "%.2f", inpaintOut.durationSeconds))s")
        #expect(outsideMAE < 2.0, "Pixels outside mask should be preserved untouched (got MAE=\(outsideMAE))")
        #expect(insideMAE > 20.0, "Pixels inside mask should change substantially (got MAE=\(insideMAE))")

        // --- TEST D: Explicit Qwen 2.1 Pure Moodboard Edit (1:1 Aspect Ratio, NO Canvas!) ---
        let qwenRecipe = GenerationRecipe(
            prompt: "Using the sailboat from <image1>, depict three identical sailboats racing side by side across a sunset ocean.",
            seed: 555333,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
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
                ReferenceImageRef(filename: "01_t2i_krea_512.png", label: "Sailboat", role: .moodboard, weight: 1.0)
            ]
        )
        let qwenPreviewCount = LockedCounter()
        let qwenOut = try await backend.generate(
            request: GenerationRequest(recipe: qwenRecipe, referenceImageURLs: [t2iURL])
        ) { prog in
            if prog.previewPNGData != nil { qwenPreviewCount.increment() }
        }
        try qwenOut.pngData.write(to: outDir.appendingPathComponent("05_qwen_moodboard_512.png"))
        let qwenDecoded = try decodeRGBA(from: qwenOut.pngData)
        #expect(qwenDecoded.width == 512 && qwenDecoded.height == 512)
        print("[EMPIRICAL-D] Qwen 2.1 Pure Moodboard (512x512): \(String(format: "%.2f", qwenOut.durationSeconds))s | livePreviews=\(qwenPreviewCount.value)")

        // --- TEST D2: Qwen 2.1 Masked Inpainting Regression Proof (MUST NOT turn outside red!) ---
        let qwenMaskRecipe = GenerationRecipe(
            prompt: "A bright golden glowing treasure chest floating in the middle of the water",
            seed: 555334,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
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
            maskBlur: 1.5,
            maskBlurOutset: 0,
            preserveOriginalAfterInpaint: true,
            referenceImages: [
                ReferenceImageRef(filename: "01_t2i_krea_512.png", label: "Base", role: .canvas, weight: 1.0)
            ],
            hasMask: true
        )
        let qwenInpaintOut = try await backend.generate(
            request: GenerationRequest(recipe: qwenMaskRecipe, referenceImageURLs: [t2iURL], maskImageURL: maskFileURL)
        ) { _ in }
        try qwenInpaintOut.pngData.write(to: outDir.appendingPathComponent("05b_qwen_inpaint_mask_512.png"))
        let qwenInpaintDecoded = try decodeRGBA(from: qwenInpaintOut.pngData)
        var qOutsideDiff: Double = 0, qOutsideN: Double = 0
        var qInsideDiff: Double = 0, qInsideN: Double = 0
        for y in 0..<512 {
            for x in 0..<512 {
                let idx = (y * 512 + x) * 4
                let dr = abs(Double(t2iDecoded.bytes[idx]) - Double(qwenInpaintDecoded.bytes[idx]))
                let dg = abs(Double(t2iDecoded.bytes[idx + 1]) - Double(qwenInpaintDecoded.bytes[idx + 1]))
                let db = abs(Double(t2iDecoded.bytes[idx + 2]) - Double(qwenInpaintDecoded.bytes[idx + 2]))
                let avg = (dr + dg + db) / 3.0
                if x < 100 || x >= 412 || y < 100 || y >= 412 {
                    qOutsideDiff += avg; qOutsideN += 1
                } else if x >= 180 && x < 332 && y >= 180 && y < 332 {
                    qInsideDiff += avg; qInsideN += 1
                }
            }
        }
        let qOutsideMAE = qOutsideDiff / max(1, qOutsideN)
        let qInsideMAE = qInsideDiff / max(1, qInsideN)
        print("[EMPIRICAL-D2] Qwen 2.1 Masked Inpaint Proof: outsideMAE=\(String(format: "%.3f", qOutsideMAE)) (must be < 2.0, ZERO red tint!) | insideMAE=\(String(format: "%.2f", qInsideMAE)) | duration=\(String(format: "%.2f", qwenInpaintOut.durationSeconds))s")
        #expect(qOutsideMAE < 2.0, "Qwen 2.1 masked inpaint MUST preserve exact original RGB outside mask (got outsideMAE=\(qOutsideMAE))")
        #expect(qInsideMAE > 15.0, "Qwen 2.1 masked inpaint MUST modify masked region (got insideMAE=\(qInsideMAE))")

        // --- TEST E: Crash Isolation & Automatic Server Recovery ---
        let pidBeforeCrash = try #require(await backend.serverEndpoint()?.pid)
        kill(pidBeforeCrash, SIGKILL)
        try await Task.sleep(for: .milliseconds(300))

        kreaRecipe.seed = 777125
        let recoveredOut = try await backend.generate(request: GenerationRequest(recipe: kreaRecipe)) { _ in }
        let pidAfterRecovery = try #require(await backend.serverEndpoint()?.pid)
        #expect(pidAfterRecovery != pidBeforeCrash, "Server must have restarted with a new PID after SIGKILL")
        #expect(!recoveredOut.pngData.isEmpty)
        print("[EMPIRICAL-E] Crash Auto-Recovery: oldPID=\(pidBeforeCrash) -> newPID=\(pidAfterRecovery) | recovered in \(String(format: "%.2f", recoveredOut.durationSeconds))s")
    }

    @Test("LIVE EMPIRICAL: Qwen 2.1 Edit Modes comparison (Visual Markup vs Mask+Markup vs Inpaint Mask) with zero red tint")
    func testLiveQwen21ThreeEditModesOnQwenTest3() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_QWEN_EDIT_MODES_TEST"] == "1" else {
            return
        }
        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()

        guard let sourcePath = ProcessInfo.processInfo.environment["ATELIER_TEST_QWEN_SOURCE_IMAGE"],
              !sourcePath.isEmpty,
              fm.fileExists(atPath: sourcePath) else {
            print("[QWEN-EDIT-MODES] Skipping: set ATELIER_TEST_QWEN_SOURCE_IMAGE to a 1024x1024 PNG")
            return
        }
        let sourceURL = URL(fileURLWithPath: sourcePath)

        let outDir = URL(fileURLWithPath: "/tmp/atelier_qwen_edit_modes", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Exact red box drawn by user in QwenTest3
        let box = EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.5263714,
            y: 0.0315198,
            width: 0.3696156,
            height: 0.3600382,
            strokeWidthFraction: 0.008
        )
        let annotatedData = try #require(EditMarkupRenderer.renderAnnotatedPNG(sourceImageURL: sourceURL, shapes: [box]))
        let annotatedURL = outDir.appendingPathComponent("00_annotated_red_box.png")
        try annotatedData.write(to: annotatedURL)

        let maskData = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 1024, height: 1024, shapes: [box]))
        let maskURL = outDir.appendingPathComponent("00_mask.png")
        try maskData.write(to: maskURL)

        let origDecoded = try decodeRGBA(from: try Data(contentsOf: sourceURL))

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 12)
        defer { Task { await backend.shutdown() } }

        func measureOutsideMAE(_ pngData: Data) throws -> Double {
            let dec = try decodeRGBA(from: pngData)
            var sum: Double = 0, n: Double = 0
            // Bottom-left quadrant (completely outside the top-right box)
            for y in 512..<950 {
                for x in 50..<450 {
                    let idx = (y * 1024 + x) * 4
                    sum += (abs(Double(origDecoded.bytes[idx]) - Double(dec.bytes[idx]))
                          + abs(Double(origDecoded.bytes[idx + 1]) - Double(dec.bytes[idx + 1]))
                          + abs(Double(origDecoded.bytes[idx + 2]) - Double(dec.bytes[idx + 2]))) / 3.0
                    n += 1
                }
            }
            return sum / max(1, n)
        }

        // Mode 1: Visual Markup (Red Box burned on image, Moodboard, NO mask) — user's exact prompt!
        let r1 = GenerationRecipe(
            prompt: "The spaceship in the red box should be flying in the opposite direction. Remove the red box and keep everything else unchanged.",
            seed: 273435846,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            referenceImages: [ReferenceImageRef(filename: "00_annotated_red_box.png", label: "Annotated", role: .moodboard, weight: 1.0)],
            hasMask: false
        )
        let out1 = try await backend.generate(request: GenerationRequest(recipe: r1, referenceImageURLs: [annotatedURL])) { _ in }
        try out1.pngData.write(to: outDir.appendingPathComponent("01_visual_markup.png"))
        print("[QWEN-EDIT-1] Visual Markup: \(String(format: "%.2f", out1.durationSeconds))s | outsideMAE=\(String(format: "%.2f", try measureOutsideMAE(out1.pngData)))")

        // Mode 2: Inpaint Mask (Clean image + pixel mask, FIXED 3-channel RGB, inpaint-appropriate prompt!)
        let r2 = GenerationRecipe(
            prompt: "A detailed metallic sci-fi starfighter spaceship flying downward to the left, engines glowing behind it, matching the painted sci-fi art style",
            seed: 273435846,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            maskBlur: 1.5,
            maskBlurOutset: 0,
            preserveOriginalAfterInpaint: true,
            referenceImages: [ReferenceImageRef(filename: "orig.png", label: "Clean", role: .canvas, weight: 1.0)],
            hasMask: true
        )
        let out2 = try await backend.generate(request: GenerationRequest(recipe: r2, referenceImageURLs: [sourceURL], maskImageURL: maskURL)) { _ in }
        try out2.pngData.write(to: outDir.appendingPathComponent("02_inpaint_mask_fixed.png"))
        let mae2 = try measureOutsideMAE(out2.pngData)
        print("[QWEN-EDIT-2] Inpaint Mask (FIXED): \(String(format: "%.2f", out2.durationSeconds))s | outsideMAE=\(String(format: "%.4f", mae2)) (must be < 1.0!)")
        #expect(mae2 < 1.0, "Inpaint Mask outside pixels MUST be untouched with zero red tint (got MAE=\(mae2))")

        // Mode 3: Mask + Markup (Red box + pixel mask, FIXED 3-channel RGB!)
        let r3 = GenerationRecipe(
            prompt: "The spaceship in the red box should be flying in the opposite direction. Remove the red box.",
            seed: 273435846,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            maskBlur: 1.5,
            maskBlurOutset: 0,
            preserveOriginalAfterInpaint: true,
            referenceImages: [ReferenceImageRef(filename: "00_annotated_red_box.png", label: "Annotated", role: .canvas, weight: 1.0)],
            hasMask: true
        )
        let out3 = try await backend.generate(request: GenerationRequest(recipe: r3, referenceImageURLs: [annotatedURL], maskImageURL: maskURL)) { _ in }
        try out3.pngData.write(to: outDir.appendingPathComponent("03_mask_and_markup.png"))
        let mae3 = try measureOutsideMAE(out3.pngData)
        print("[QWEN-EDIT-3] Mask + Markup (FIXED): \(String(format: "%.2f", out3.durationSeconds))s | outsideMAE=\(String(format: "%.4f", mae3)) (must be < 1.0!)")
        #expect(mae3 < 1.0, "Mask + Markup outside pixels MUST be untouched with zero red tint (got MAE=\(mae3))")
    }

    @Test("LIVE EMPIRICAL: Qwen 2.1 real-image helmet edit on img00064 — Edit with Red Box vs Clean Image + Lock Outside Mask")
    func testLiveQwenHelmetRealImageWorkflows() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_HELMET_VERIFY"] == "1" else { return }
        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()
        guard let sourcePath = ProcessInfo.processInfo.environment["ATELIER_TEST_HELMET_SOURCE_IMAGE"],
              !sourcePath.isEmpty,
              fm.fileExists(atPath: sourcePath) else { return }
        let sourceURL = URL(fileURLWithPath: sourcePath)

        let outDir = URL(fileURLWithPath: "/tmp/atelier_helmet_verify", isDirectory: true)
        try? fm.removeItem(at: outDir)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Exact user box around the purple helmet in img00064
        let box = EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.5948457,
            y: 0.1621340,
            width: 0.2178734,
            height: 0.2285129,
            strokeWidthFraction: 0.008
        )
        let redBoxURL = outDir.appendingPathComponent("00_red_box.png")
        try #require(EditMarkupRenderer.renderAnnotatedPNG(sourceImageURL: sourceURL, shapes: [box])).write(to: redBoxURL)
        let maskURL = outDir.appendingPathComponent("00_mask.png")
        try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 1024, height: 1024, shapes: [box])).write(to: maskURL)

        let origDecoded = try decodeRGBA(from: try Data(contentsOf: sourceURL))
        func outsideMAE(_ png: Data) throws -> Double {
            let dec = try decodeRGBA(from: png)
            var sum = 0.0, n = 0.0
            for y in 520..<950 {
                for x in 50..<450 {
                    let i = (y * 1024 + x) * 4
                    sum += (abs(Double(origDecoded.bytes[i]) - Double(dec.bytes[i]))
                          + abs(Double(origDecoded.bytes[i+1]) - Double(dec.bytes[i+1]))
                          + abs(Double(origDecoded.bytes[i+2]) - Double(dec.bytes[i+2]))) / 3.0
                    n += 1
                }
            }
            return sum / max(1, n)
        }

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 12)
        defer { Task { await backend.shutdown() } }

        // Workflow 1: Edit with Box (Red box on real image, Moodboard, NO mask, action-verb command!)
        let r1 = GenerationRecipe(
            prompt: "Inside the red box, replace the purple helmet with a floating metallic green space helmet tilted three-quarters to the right. Match the oil painting style and lighting, remove the red box, and keep everything outside the red box completely unchanged.",
            seed: 3479528230,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            referenceImages: [ReferenceImageRef(filename: "00_red_box.png", label: "RedBox", role: .moodboard, weight: 1.0)],
            hasMask: false
        )
        let out1 = try await backend.generate(request: GenerationRequest(recipe: r1, referenceImageURLs: [redBoxURL])) { _ in }
        try out1.pngData.write(to: outDir.appendingPathComponent("01_qwen_red_box_helmet.png"))
        print("[HELMET-1] Edit with Red Box: \(String(format: "%.2f", out1.durationSeconds))s | outsideMAE=\(String(format: "%.2f", try outsideMAE(out1.pngData)))")

        // Workflow 2: Lock Outside Mask (CLEAN unmodified img00064 — NO gray box! — + protective mask + action-verb command!)
        let r2 = GenerationRecipe(
            prompt: "Replace the floating purple helmet inside the glass bubble with a floating metallic green space helmet tilted three-quarters to the right. Match the oil painting style and lighting.",
            seed: 3479528230,
            seedMode: SeedModeOption.scaleAlike.rawValue,
            modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
            modelDisplayName: "Qwen Image 2.1 Turbo",
            sampler: SamplerOption.ddimTrailing.rawValue,
            steps: 8,
            width: 1024,
            height: 1024,
            guidanceScale: 1.0,
            guidanceEmbed: 3.5,
            speedUpWithGuidanceEmbed: false,
            shift: 6.5,
            resolutionDependentShift: false,
            strength: 1.0,
            maskBlur: 1.5,
            maskBlurOutset: 0,
            preserveOriginalAfterInpaint: true,
            referenceImages: [ReferenceImageRef(filename: "orig.png", label: "CleanSource", role: .canvas, weight: 1.0)],
            hasMask: true
        )
        let out2 = try await backend.generate(request: GenerationRequest(recipe: r2, referenceImageURLs: [sourceURL], maskImageURL: maskURL)) { _ in }
        try out2.pngData.write(to: outDir.appendingPathComponent("02_qwen_lock_outside_clean_helmet.png"))
        let mae2 = try outsideMAE(out2.pngData)
        print("[HELMET-2] Lock Outside (Clean Image): \(String(format: "%.2f", out2.durationSeconds))s | outsideMAE=\(String(format: "%.4f", mae2))")
        #expect(mae2 < 1.0)
    }

    @Test("Live Empirical Crop & Stitch Proof on Real Medical Bay Eyebrow + Jacket Patch via DrawThingsGRPCBackend")
    func testLiveCropAndStitchMedicalBayEmpiricalProof() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_CROP_STITCH_PROOF"] == "1" else {
            return
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()
        guard let fixtureDirPath = ProcessInfo.processInfo.environment["ATELIER_TEST_CROP_STITCH_DIR"],
              !fixtureDirPath.isEmpty else {
            return
        }
        let projDir = URL(fileURLWithPath: fixtureDirPath, isDirectory: true)
        let eyebrowSrcURL = projDir.appendingPathComponent("eyebrow_source.png")
        let jacketSrcURL = projDir.appendingPathComponent("jacket_source.png")
        let jacketMaskURL = projDir.appendingPathComponent("jacket_mask.png")

        guard FileManager.default.isExecutableFile(atPath: grpcBinary),
              FileManager.default.fileExists(atPath: eyebrowSrcURL.path),
              FileManager.default.fileExists(atPath: jacketSrcURL.path),
              FileManager.default.fileExists(atPath: jacketMaskURL.path) else {
            return
        }

        let outDir = URL(fileURLWithPath: "/tmp/atelier_crop_stitch_proof", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Render exact doctor eyebrow mask matching img00089 (x=641..766, y=80..171)
        let browShape = EditMarkupShape(
            kind: .rectangle, color: .red,
            x: 641.0 / 1024.0, y: 80.0 / 1024.0,
            width: 125.0 / 1024.0, height: 91.0 / 1024.0
        )
        let browMaskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 1024, height: 1024, shapes: [browShape]))
        let browMaskURL = outDir.appendingPathComponent("eyebrow_mask.png")
        try browMaskPNG.write(to: browMaskURL)

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 12)
        do {
            // Case 1: Tiny 15x3px doctor eyebrow mark via production DrawThingsGRPCBackend.generate (auto Crop & Stitch!)
            let rBrow = GenerationRecipe(
                prompt: "Remove the extra small dark curved mark above the man's eyebrow on his forehead, leaving smooth forehead skin with one natural eyebrow",
                seed: 3868269634,
                seedMode: SeedModeOption.scaleAlike.rawValue,
                modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
                modelDisplayName: "Qwen Image 2.1 Turbo",
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 8,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 6.5,
                resolutionDependentShift: false,
                strength: 1.0,
                maskBlur: 2.0,
                maskBlurOutset: 0,
                preserveOriginalAfterInpaint: true,
                referenceImages: [ReferenceImageRef(filename: eyebrowSrcURL.lastPathComponent, label: "Src", role: .canvas)],
                hasMask: true
            )
            let outBrow = try await backend.generate(
                request: GenerationRequest(recipe: rBrow, referenceImageURLs: [eyebrowSrcURL], maskImageURL: browMaskURL)
            ) { _ in }
            try outBrow.pngData.write(to: outDir.appendingPathComponent("01_eyebrow_crop_stitch.png"))
            #expect(outBrow.logs.contains(where: { $0.contains("Crop & Stitch") }))

            let browSrcDec = try decodeRGBA(from: Data(contentsOf: eyebrowSrcURL))
            let browOutDec = try decodeRGBA(from: outBrow.pngData)
            var outSum = 0.0, outN = 0.0
            for y in 0..<1024 {
                for x in 0..<1024 {
                    if x < 625 || x > 782 || y < 64 || y > 187 {
                        let i = (y * 1024 + x) * 4
                        outSum += (abs(Double(browSrcDec.bytes[i]) - Double(browOutDec.bytes[i]))
                                 + abs(Double(browSrcDec.bytes[i + 1]) - Double(browOutDec.bytes[i + 1]))
                                 + abs(Double(browSrcDec.bytes[i + 2]) - Double(browOutDec.bytes[i + 2]))) / 3.0
                        outN += 1
                    }
                }
            }
            let browOutsideMAE = outSum / max(1, outN)
            print("[CROP-STITCH-1] Eyebrow: \(String(format: "%.2f", outBrow.durationSeconds))s | outsideMAE=\(String(format: "%.5f", browOutsideMAE)) | logs=\(outBrow.logs.last ?? "")")
            #expect(browOutsideMAE < 0.01)

            // Case 2: Green jacket chest patch (exact img00085 prompt & seed via production DrawThingsGRPCBackend!)
            let rJacket = GenerationRecipe(
                prompt: "Remove the black and red patch from the green jacket",
                seed: 2791436069,
                seedMode: SeedModeOption.scaleAlike.rawValue,
                modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
                modelDisplayName: "Qwen Image 2.1 Turbo",
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 8,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 6.5,
                resolutionDependentShift: false,
                strength: 1.0,
                maskBlur: 1.5,
                maskBlurOutset: 0,
                preserveOriginalAfterInpaint: true,
                referenceImages: [ReferenceImageRef(filename: jacketSrcURL.lastPathComponent, label: "Src", role: .canvas)],
                hasMask: true
            )
            let outJacket = try await backend.generate(
                request: GenerationRequest(recipe: rJacket, referenceImageURLs: [jacketSrcURL], maskImageURL: jacketMaskURL)
            ) { _ in }
            try outJacket.pngData.write(to: outDir.appendingPathComponent("02_jacket_patch_crop_stitch.png"))
            #expect(outJacket.logs.contains(where: { $0.contains("Crop & Stitch") }))

            let jSrcDec = try decodeRGBA(from: Data(contentsOf: jacketSrcURL))
            let jOutDec = try decodeRGBA(from: outJacket.pngData)
            var jOutSum = 0.0, jOutN = 0.0, patchSum = 0.0, patchN = 0.0
            for y in 0..<1024 {
                for x in 0..<1024 {
                    let i = (y * 1024 + x) * 4
                    let diff = (abs(Double(jSrcDec.bytes[i]) - Double(jOutDec.bytes[i]))
                              + abs(Double(jSrcDec.bytes[i + 1]) - Double(jOutDec.bytes[i + 1]))
                              + abs(Double(jSrcDec.bytes[i + 2]) - Double(jOutDec.bytes[i + 2]))) / 3.0
                    if x >= 215 && x <= 265 && y >= 580 && y <= 625 {
                        patchSum += diff; patchN += 1
                    } else if x < 170 || x > 330 || y < 535 || y > 744 {
                        jOutSum += diff; jOutN += 1
                    }
                }
            }
            let jOutsideMAE = jOutSum / max(1, jOutN)
            let jPatchMAE = patchSum / max(1, patchN)
            print("[CROP-STITCH-2] Jacket Patch: \(String(format: "%.2f", outJacket.durationSeconds))s | outsideMAE=\(String(format: "%.5f", jOutsideMAE)) | patchMAE=\(String(format: "%.2f", jPatchMAE)) | logs=\(outJacket.logs.last ?? "")")
            #expect(jOutsideMAE < 0.01)
            #expect(jPatchMAE > 15.0, "Chest patch should be removed (patchMAE > 15), got \(jPatchMAE)")

            await backend.shutdown()
        } catch {
            await backend.shutdown()
            throw error
        }
    }

    @Test("LIVE EMPIRICAL: Spaceship img00072 wide-mask production regression — routes to native engine mask without slicing ship")
    func testLiveSpaceshipWideMaskDiagnosis() async throws {
        guard ProcessInfo.processInfo.environment["ATELIER_RUN_SPACESHIP_DIAG"] == "1" else { return }
        let fm = FileManager.default
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let grpcBinary = repoRoot.appendingPathComponent("dist/Engine/gRPCServerCLI").path
        let modelsDir = AppSettings.defaultModelsDirectoryPath()

        guard let sourcePath = ProcessInfo.processInfo.environment["ATELIER_TEST_SPACESHIP_SOURCE_IMAGE"],
              !sourcePath.isEmpty,
              fm.fileExists(atPath: sourcePath) else { return }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let img72Name = sourceURL.lastPathComponent

        let outDir = URL(fileURLWithPath: "/tmp/atelier_spaceship_diag", isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let box = EditMarkupShape(
            kind: .rectangle,
            color: .red,
            x: 0.0023600260416666665,
            y: 0.01788556134259259,
            width: 0.7900933159722222,
            height: 0.46078378182870366,
            strokeWidthFraction: 0.008
        )
        let maskURL = outDir.appendingPathComponent("00_mask.png")
        let maskPNG = try #require(EditMarkupRenderer.renderInpaintMaskPNG(width: 1024, height: 1024, shapes: [box]))
        try maskPNG.write(to: maskURL)

        let backend = DrawThingsGRPCBackend(binaryPath: grpcBinary, modelsDirectoryPath: modelsDir, weightsCacheGB: 14)
        do {
            // Production path: backend.generate() MUST automatically route this wide 79% x 46% mask
            // to Draw Things' native per-step latent mask (never full-frame Post-Mask Composite).
            let recipe = GenerationRecipe(
                prompt: "Reduce the size of the gas giant and the moons",
                seed: 3365704182,
                seedMode: SeedModeOption.scaleAlike.rawValue,
                modelFile: "qwen_image_2.1_turbo_i8x.ckpt",
                modelDisplayName: "Qwen Image 2.1 Turbo",
                sampler: SamplerOption.ddimTrailing.rawValue,
                steps: 8,
                width: 1024,
                height: 1024,
                guidanceScale: 1.0,
                guidanceEmbed: 3.5,
                speedUpWithGuidanceEmbed: false,
                shift: 6.5,
                resolutionDependentShift: false,
                strength: 1.0,
                maskBlur: 1.5,
                maskBlurOutset: 0,
                preserveOriginalAfterInpaint: true,
                referenceImages: [ReferenceImageRef(filename: img72Name, label: "Source", role: .canvas, weight: 1.0)],
                hasMask: true
            )
            let out = try await backend.generate(
                request: GenerationRequest(recipe: recipe, referenceImageURLs: [sourceURL], maskImageURL: maskURL)
            ) { _ in }
            let outURL = outDir.appendingPathComponent("production_fixed_wide_mask.png")
            try out.pngData.write(to: outURL)

            #expect(!out.logs.contains(where: { $0.contains("Crop & Stitch") || $0.contains("Post-Mask Composite") }))

            let srcRGBA = try decodeRGBA(from: try Data(contentsOf: sourceURL)).bytes
            let outRGBA = try decodeRGBA(from: out.pngData).bytes
            let maskRGBA = try decodeRGBA(from: maskPNG).bytes

            var outSum = 0.0, outN = 0.0, inSum = 0.0, inN = 0.0
            for y in 0..<1024 {
                for x in 0..<1024 {
                    let i = (y * 1024 + x) * 4
                    let m = maskRGBA[i]
                    let dr = abs(Double(outRGBA[i]) - Double(srcRGBA[i]))
                    let dg = abs(Double(outRGBA[i + 1]) - Double(srcRGBA[i + 1]))
                    let db = abs(Double(outRGBA[i + 2]) - Double(srcRGBA[i + 2]))
                    let diff = (dr + dg + db) / 3.0
                    // Skip a small 16px feather border around the mask when computing strict outside/inside MAE.
                    if m < 10 {
                        let nearX = x < Int(1024 * (box.x + box.width)) + 16
                        let nearY = y < Int(1024 * (box.y + box.height)) + 16
                        if !(nearX && nearY) {
                            outSum += diff; outN += 1
                        }
                    } else if m > 245 {
                        inSum += diff; inN += 1
                    }
                }
            }
            let outsideMAE = outSum / max(1, outN)
            let insideMAE = inSum / max(1, inN)
            print("[SPACESHIP-FIXED] \(String(format: "%.2f", out.durationSeconds))s | outsideMAE=\(String(format: "%.4f", outsideMAE)) | insideMAE=\(String(format: "%.2f", insideMAE)) | lastLog=\(out.logs.last ?? "")")
            #expect(outsideMAE < 1.0, "Unmasked pixels must stay locked (< 1.0 MAE), got \(outsideMAE)")
            #expect(insideMAE > 15.0, "Masked sky/planets must change substantially (> 15.0 MAE), got \(insideMAE)")
            await backend.shutdown()
        } catch {
            await backend.shutdown()
            throw error
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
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
