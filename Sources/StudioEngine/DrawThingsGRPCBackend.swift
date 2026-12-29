import CryptoKit
import DrawThingsWire
import Foundation
import GRPC
import NIO
import StudioCore

/// Standalone Apple Silicon Metal backend talking directly to Atelier's managed open-source `gRPCServerCLI`
/// process over loopback (`127.0.0.1`).
///
/// Unlocks full open-source Draw Things engine capabilities with zero reliance on the closed-source app:
/// - True pixel-level inpainting masks (`ImageGenerationRequest.mask`)
/// - Explicit Canvas vs. Moodboard references with individual weights
/// - ControlNet hint tensors (Pose, Depth, Canny, Scribble, Custom)
/// - Live step-by-step denoising previews decoded from streamed latent tensors
/// - Warm weights cache across back-to-back generations
/// - Process-level crash isolation with automatic server restart
public actor DrawThingsGRPCBackend: GenerationBackend {
    public nonisolated let identifier = "draw-things-grpc"

    private let serverManager: GRPCServerProcessManager
    private var activeCalls: [UUID: ServerStreamingCall<ImageGenerationRequest, ImageGenerationResponse>] = [:]

    public init(
        binaryPath: String,
        modelsDirectoryPath: String,
        weightsCacheGB: Int = 8
    ) {
        self.serverManager = GRPCServerProcessManager(
            binaryPath: binaryPath,
            modelsDirectoryPath: modelsDirectoryPath,
            weightsCacheGB: weightsCacheGB
        )
    }

    public func updateConfiguration(
        binaryPath: String,
        modelsDirectoryPath: String,
        weightsCacheGB: Int
    ) async {
        await serverManager.updateConfiguration(
            binaryPath: binaryPath,
            modelsDirectoryPath: modelsDirectoryPath,
            weightsCacheGB: weightsCacheGB
        )
    }

    public func restartServer() async throws -> GRPCServerProcessManager.EndpointInfo {
        try await serverManager.restart()
    }

    public func shutdown() async {
        for (_, call) in activeCalls {
            call.cancel(promise: nil)
        }
        activeCalls.removeAll()
        await serverManager.shutdown()
    }

    public func serverEndpoint() async -> GRPCServerProcessManager.EndpointInfo? {
        await serverManager.activeEndpoint()
    }

    public func healthCheck() async -> BackendHealthStatus {
        let cfg = await serverManager.currentConfiguration()
        let fm = FileManager.default
        let binExists = fm.isExecutableFile(atPath: cfg.binaryPath)
        let modelsExists = fm.fileExists(atPath: cfg.modelsDirectoryPath)
        let catalog = LocalModelCatalog.scan(directory: URL(fileURLWithPath: cfg.modelsDirectoryPath))
        let manifest = loadManifest(binaryPath: cfg.binaryPath)

        guard binExists else {
            return BackendHealthStatus(
                isReady: false,
                engineName: "Draw Things Open-Source gRPC Engine",
                engineVersion: "unavailable",
                binaryPath: cfg.binaryPath,
                modelsDirectory: cfg.modelsDirectoryPath,
                modelCount: catalog.models.count,
                upstreamCommit: manifest?.upstreamCommit,
                lastSyncedAt: manifest?.syncedAt,
                message: "gRPCServerCLI binary missing at \(cfg.binaryPath). Run scripts/sync-engine.sh."
            )
        }
        guard modelsExists else {
            return BackendHealthStatus(
                isReady: false,
                engineName: "Draw Things Open-Source gRPC Engine",
                engineVersion: "unavailable",
                binaryPath: cfg.binaryPath,
                modelsDirectory: cfg.modelsDirectoryPath,
                modelCount: 0,
                upstreamCommit: manifest?.upstreamCommit,
                lastSyncedAt: manifest?.syncedAt,
                message: "Models directory missing at \(cfg.modelsDirectoryPath)."
            )
        }
        guard !catalog.models.isEmpty else {
            return BackendHealthStatus(
                isReady: false,
                engineName: "Draw Things Open-Source gRPC Engine",
                engineVersion: "ready-no-models",
                binaryPath: cfg.binaryPath,
                modelsDirectory: cfg.modelsDirectoryPath,
                modelCount: 0,
                upstreamCommit: manifest?.upstreamCommit,
                lastSyncedAt: manifest?.syncedAt,
                message: "No .ckpt diffusion models found in \(cfg.modelsDirectoryPath)."
            )
        }

        // Report live status if already running, or ready-to-launch (lazy start avoids holding GPU memory idle until needed,
        // or starts immediately on first health check / generation).
        if let ep = await serverManager.activeEndpoint() {
            return BackendHealthStatus(
                isReady: true,
                engineName: "Draw Things Open-Source gRPC Engine (127.0.0.1:\(ep.port))",
                engineVersion: "gRPC-local",
                binaryPath: cfg.binaryPath,
                modelsDirectory: cfg.modelsDirectoryPath,
                modelCount: catalog.models.count,
                upstreamCommit: manifest?.upstreamCommit,
                lastSyncedAt: manifest?.syncedAt,
                message: "Local gRPC engine running (PID \(ep.pid), \(catalog.models.count) models, \(catalog.loras.count) LoRAs, \(cfg.weightsCacheGB) GB cache)."
            )
        }

        return BackendHealthStatus(
            isReady: true,
            engineName: "Draw Things Open-Source gRPC Engine",
            engineVersion: "gRPC-local",
            binaryPath: cfg.binaryPath,
            modelsDirectory: cfg.modelsDirectoryPath,
            modelCount: catalog.models.count,
            upstreamCommit: manifest?.upstreamCommit,
            lastSyncedAt: manifest?.syncedAt,
            message: "Local gRPC engine ready (\(catalog.models.count) models, \(catalog.loras.count) LoRAs, \(cfg.weightsCacheGB) GB cache)."
        )
    }

    public func cancel(jobId: UUID) async {
        if let call = activeCalls.removeValue(forKey: jobId) {
            call.cancel(promise: nil)
        }
    }

    public func generate(
        request: GenerationRequest,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) async throws -> GenerationOutput {
        let start = Date()
        let cfg = await serverManager.currentConfiguration()
        let totalSteps = max(1, request.recipe.steps)

        onProgress(GenerationProgress(
            stage: "Connecting to local Metal gRPC engine",
            currentStep: 0,
            totalSteps: totalSteps,
            fraction: 0.02,
            logLine: "Model: \(request.recipe.modelFile) | Seed: \(request.recipe.seed) | Steps: \(totalSteps)"
        ))

        let modelsDirURL = URL(fileURLWithPath: cfg.modelsDirectoryPath)
        let cropStitchPlan = try prepareCropAndStitchPlanIfApplicable(
            for: request,
            modelsDirectory: modelsDirURL
        )

        if let plan = cropStitchPlan {
            let desc = String(
                format: "Crop & Stitch: zoomed %d×%d mask context → %d×%d (%.1f×)",
                Int(plan.cropRect.width), Int(plan.cropRect.height),
                plan.width, plan.height, plan.zoomFactor
            )
            onProgress(GenerationProgress(
                stage: "Preparing zoomed mask crop",
                currentStep: 0,
                totalSteps: totalSteps,
                fraction: 0.03,
                logLine: desc
            ))
        }

        let grpcRequest = try buildGRPCRequest(
            from: request,
            modelsDirectory: modelsDirURL,
            cropStitchOverride: cropStitchPlan
        )

        let maxAttempts = 2
        var lastError: Error?

        for attempt in 1...maxAttempts {
            if Task.isCancelled {
                throw EngineError.cancelled
            }

            let (client, endpoint) = try await serverManager.ensureClient()
            let state = StreamAccumulator(modelFile: request.recipe.modelFile, totalSteps: totalSteps)

            do {
                let rawPNGData = try await executeStreamingCall(
                    jobId: request.jobId,
                    client: client,
                    grpcRequest: grpcRequest,
                    state: state,
                    onProgress: onProgress
                )

                let pngData: Data
                var stitchLog: String? = nil
                if let plan = cropStitchPlan {
                    onProgress(GenerationProgress(
                        stage: "Stitching edited mask",
                        currentStep: totalSteps,
                        totalSteps: totalSteps,
                        fraction: 0.98,
                        logLine: "Blending \(Int(plan.cropRect.width))×\(Int(plan.cropRect.height)) edit seamlessly into \(plan.width)×\(plan.height) canvas"
                    ))
                    pngData = try MaskCropStitcher.stitch(generatedPNGData: rawPNGData, plan: plan)
                    stitchLog = String(
                        format: "Crop & Stitch: %d×%d @ (%d,%d) zoomed %.1f× → stitched back with %.1fpx feather",
                        Int(plan.cropRect.width), Int(plan.cropRect.height),
                        Int(plan.cropRect.minX), Int(plan.cropRect.minY),
                        plan.zoomFactor, plan.maskBlur
                    )
                } else {
                    pngData = rawPNGData
                }

                let elapsed = Date().timeIntervalSince(start)
                onProgress(GenerationProgress(
                    stage: "Complete",
                    currentStep: totalSteps,
                    totalSteps: totalSteps,
                    fraction: 1.0,
                    logLine: String(format: "Generated via local gRPC (port %d) in %.1fs", endpoint.port, elapsed)
                ))

                var logs = state.snapshotLogs() + [
                    "Backend: draw-things-grpc (127.0.0.1:\(endpoint.port), PID \(endpoint.pid))"
                ]
                if let stitchLog { logs.append(stitchLog) }
                return GenerationOutput(
                    pngData: pngData,
                    durationSeconds: elapsed,
                    engineVersion: "gRPC-local",
                    logs: logs
                )
            } catch EngineError.cancelled {
                throw EngineError.cancelled
            } catch {
                lastError = error
                // If server crashed before sampling began, auto-restart once and retry cleanly.
                let serverStillAlive = await serverManager.isRunning()
                if (!serverStillAlive || !state.sawSampling) && attempt < maxAttempts {
                    onProgress(GenerationProgress(
                        stage: "Restarting local Metal engine (attempt 2/2)...",
                        currentStep: 0,
                        totalSteps: totalSteps,
                        fraction: 0.02,
                        logLine: "Engine server interrupted before sampling — restarting cleanly..."
                    ))
                    await serverManager.shutdown()
                    try? await Task.sleep(for: .milliseconds(800))
                    continue
                }
                throw error
            }
        }

        throw lastError ?? EngineError.outputMissing
    }

    // MARK: - Crop & Stitch Eligibility (VLM / Kontext Models)

    /// Determines whether a masked request targets a VLM / Kontext instruction-editing model
    /// (e.g. Qwen Image 2.1) that benefits from Crop & Stitch + feathered post-mask compositing
    /// instead of Draw Things' external per-step latent clamping.
    public nonisolated static func shouldUseCropAndStitch(
        modelFile: String,
        modelsDirectory: URL
    ) -> Bool {
        let catalog = LocalModelCatalog.scan(directory: modelsDirectory)
        if let desc = catalog.models.first(where: { $0.file == modelFile }) {
            return desc.usesCropAndStitchMasking
        }
        let lower = modelFile.lowercased()
        if lower.contains("inpaint") || lower.contains("fill") { return false }
        return lower.contains("qwen") || lower.contains("kontext")
    }

    public func prepareCropAndStitchPlanIfApplicable(
        for request: GenerationRequest,
        modelsDirectory: URL
    ) throws -> MaskCropStitcher.Plan? {
        let fm = FileManager.default
        guard let maskURL = request.maskImageURL,
              fm.fileExists(atPath: maskURL.path),
              Self.shouldUseCropAndStitch(modelFile: request.recipe.modelFile, modelsDirectory: modelsDirectory) else {
            return nil
        }

        let orderedRefs = request.recipe.orderedReferenceImages
        let pairedRefs: [(ref: ReferenceImageRef, url: URL)] = zip(orderedRefs, request.referenceImageURLs)
            .filter { fm.fileExists(atPath: $0.1.path) }
        guard !pairedRefs.isEmpty else { return nil }

        let canvasIdx = pairedRefs.firstIndex(where: { $0.ref.role == .canvas }) ?? 0
        let sourceData = try Data(contentsOf: pairedRefs[canvasIdx].url)
        let maskData = try Data(contentsOf: maskURL)

        guard let plan = try MaskCropStitcher.preparePlan(
            sourceImageData: sourceData,
            maskImageData: maskData,
            targetWidth: request.recipe.width,
            targetHeight: request.recipe.height,
            cropCanvasToFit: request.cropCanvasToFit,
            maskBlur: request.recipe.maskBlur,
            maskOutset: request.recipe.maskBlurOutset,
            preserveOriginalOutside: request.recipe.preserveOriginalAfterInpaint
        ), plan.isZoomCropped else {
            // Wide, multi-region spanning, or inverted masks stay full-frame (`isZoomCropped == false`)
            // and MUST route through Draw Things' native per-step latent mask (`grpcReq.mask` +
            // `preserveOriginalAfterInpaint`). Running full-frame Qwen completely unmasked and
            // post-cutting along a wide mask lets camera/scale shifts slice subjects in half along
            // the mask boundary.
            return nil
        }

        return plan
    }

    // MARK: - Build ImageGenerationRequest

    public func buildGRPCRequest(
        from request: GenerationRequest,
        modelsDirectory: URL,
        cropStitchOverride: MaskCropStitcher.Plan? = nil
    ) throws -> ImageGenerationRequest {
        let recipe = request.recipe
        let fm = FileManager.default
        let isQwen2_1 = recipe.modelFile.lowercased().contains("qwen_image_2.1")

        var grpcReq = ImageGenerationRequest()
        grpcReq.prompt = recipe.prompt
        grpcReq.negativePrompt = recipe.negativePrompt
        grpcReq.scaleFactor = 1
        grpcReq.user = "Atelier"
        grpcReq.device = .laptop
        grpcReq.chunked = true

        // Pass local custom.json / custom_lora.json / custom_controlnet.json in MetadataOverride
        // so custom checkpoints always resolve cleanly.
        var overrideProto = MetadataOverride()
        if let modelsData = try? Data(contentsOf: modelsDirectory.appendingPathComponent("custom.json")) {
            overrideProto.models = modelsData
        }
        if let lorasData = try? Data(contentsOf: modelsDirectory.appendingPathComponent("custom_lora.json")) {
            overrideProto.loras = lorasData
        }
        if let cnData = try? Data(contentsOf: modelsDirectory.appendingPathComponent("custom_controlnet.json")) {
            overrideProto.controlNets = cnData
        }
        grpcReq.override = overrideProto

        // Content-addressable tensor store keyed by SHA-256 (exact protocol expected by ImageGenerationServiceImpl).
        var contentOrder: [Data] = []
        var contentsByHash: [Data: Data] = [:]

        func storeTensor(_ tensorData: Data) -> Data {
            let hash = Data(SHA256.hash(data: tensorData))
            if contentsByHash[hash] == nil {
                contentsByHash[hash] = tensorData
                contentOrder.append(hash)
            }
            return hash
        }

        // Pair ordered reference metadata with resolved file URLs.
        let orderedRefs = recipe.orderedReferenceImages
        let pairedRefs: [(ref: ReferenceImageRef, url: URL)] = zip(orderedRefs, request.referenceImageURLs)
            .filter { fm.fileExists(atPath: $0.1.path) }

        // 1. Optional Inpainting Mask (`request.maskImageURL`)
        //    When `cropStitchOverride != nil`, we intentionally run Qwen/Kontext natively UNMASKED
        //    on the cropped/clean canvas so Draw Things' per-step latent clamping never suppresses
        //    small-mask or removal edits, and `MaskCropStitcher.stitch` freezes outside pixels post-decode.
        var hasEffectiveMask = false
        if cropStitchOverride == nil,
           let maskURL = request.maskImageURL,
           fm.fileExists(atPath: maskURL.path),
           let maskData = try? Data(contentsOf: maskURL) {
            let maskTensor = try DrawThingsTensorCodec.encodeMaskTensor(
                maskImageData: maskData,
                width: recipe.width,
                height: recipe.height
            )
            grpcReq.mask = storeTensor(maskTensor)
            hasEffectiveMask = true
        }

        // 2. Explicit Canvas vs. Moodboard / ControlNet Hints!
        //    - Only `.canvas` references go into `grpcReq.image` (unless an inpaint mask / Crop & Stitch
        //      is active and the user only attached a Moodboard image, in which case the first reference
        //      serves as the canvas).
        //    - `.moodboard` references go explicitly into `hints` under `"shuffle"` with their exact `ref.weight`.
        //    - `.poseGuide`, `.depth`, `.canny`, `.scribble`, `.custom` go into `hints` under their exact hintType!
        var canvasRefIndex: Int? = pairedRefs.firstIndex(where: { $0.ref.role == .canvas })
        if (hasEffectiveMask || cropStitchOverride != nil) && canvasRefIndex == nil && !pairedRefs.isEmpty {
            canvasRefIndex = 0
        }

        var hintsByType: [String: [(hash: Data, weight: Float)]] = [:]
        var hintTypeOrder: [String] = []

        for (idx, pair) in pairedRefs.enumerated() {
            let rawImageData: Data
            if idx == canvasRefIndex, let plan = cropStitchOverride {
                rawImageData = plan.modelInputPNG
            } else {
                rawImageData = try Data(contentsOf: pair.url)
            }

            if idx == canvasRefIndex {
                // Upstream `LocalImageGenerator.imageWithMask` (used whenever `preserveOriginalAfterInpaint`
                // is enabled) and ControlNet input preprocessors ALWAYS assume `grpcReq.image` is a 3-channel
                // `[1, H, W, 3]` RGB tensor (reading channels 0, 1, 2 directly as R, G, B).
                // Sending 4-channel `[A, R, G, B]` here causes `imageWithMask` to copy Alpha (1.0) into Red,
                // Red into Green, and Green into Blue everywhere outside the mask (turning the unmasked image
                // bright red!). `FirstStage.encode` for Qwen 2.1 automatically fills opaque alpha = 1.0 for
                // 3-channel RGB canvas inputs, matching upstream `MediaGenerationExecutionUtilities`.
                let canvasTensor = try DrawThingsTensorCodec.encodeImageTensor(
                    imageData: rawImageData,
                    targetSize: (width: recipe.width, height: recipe.height),
                    cropToFit: request.cropCanvasToFit,
                    preserveAlpha: false
                )
                grpcReq.image = storeTensor(canvasTensor)
            } else {
                let hintKey = pair.ref.role.grpcHintType ?? "shuffle"
                let hintTensor: Data
                if hintKey == "shuffle" {
                    // Moodboard: scale without cropping (preserves full composition & aspect ratio)
                    hintTensor = try DrawThingsTensorCodec.encodeImageTensor(
                        imageData: rawImageData,
                        targetSize: (width: recipe.width, height: recipe.height),
                        cropToFit: false,
                        preserveAlpha: isQwen2_1
                    )
                } else {
                    // ControlNet spatial hint (pose, depth, canny, scribble, custom): match canvas geometry
                    hintTensor = try DrawThingsTensorCodec.encodeImageTensor(
                        imageData: rawImageData,
                        targetSize: (width: recipe.width, height: recipe.height),
                        cropToFit: true,
                        preserveAlpha: false
                    )
                }
                let hash = storeTensor(hintTensor)
                if hintsByType[hintKey] == nil {
                    hintTypeOrder.append(hintKey)
                    hintsByType[hintKey] = []
                }
                hintsByType[hintKey]?.append((hash: hash, weight: Float(pair.ref.weight)))
            }
        }

        for hintKey in hintTypeOrder {
            guard let items = hintsByType[hintKey], !items.isEmpty else { continue }
            var proto = HintProto()
            proto.hintType = hintKey
            proto.tensors = items.map { item in
                var tw = TensorAndWeight()
                tw.tensor = item.hash
                tw.weight = item.weight
                return tw
            }
            grpcReq.hints.append(proto)
        }

        // 3. FlatBuffer GenerationConfiguration (ensure hasMask reflects whether a mask tensor was actually attached)
        var effectiveRecipe = recipe
        effectiveRecipe.hasMask = hasEffectiveMask
        if cropStitchOverride != nil {
            // VLM/Kontext models running unmasked Crop & Stitch require full strength (1.0)
            // and preserveOriginalAfterInpaint = false (handled by post-decode MaskCropStitcher.stitch).
            effectiveRecipe.strength = 1.0
            effectiveRecipe.preserveOriginalAfterInpaint = false
        }
        grpcReq.configuration = DrawThingsFlatBufferConfig.encode(recipe: effectiveRecipe)

        // 4. Attach unique content blobs
        grpcReq.contents = contentOrder.compactMap { contentsByHash[$0] }

        return grpcReq
    }

    // MARK: - Streaming RPC Execution

    private func executeStreamingCall(
        jobId: UUID,
        client: ImageGenerationServiceNIOClient,
        grpcRequest: ImageGenerationRequest,
        state: StreamAccumulator,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) async throws -> Data {
        let call = client.generateImage(grpcRequest) { response in
            state.handle(response: response, onProgress: onProgress)
        }
        activeCalls[jobId] = call
        defer { activeCalls.removeValue(forKey: jobId) }

        return try await withTaskCancellationHandler {
            let status = try await call.status.get()

            if Task.isCancelled || status.code == .cancelled {
                throw EngineError.cancelled
            }
            guard status.code == .ok else {
                let serverTail = await serverManager.recentServerLogs().suffix(6).joined(separator: "\n")
                let detail = [status.message, serverTail]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                throw EngineError.processFailed(
                    exitCode: Int32(status.code.rawValue),
                    stderr: detail.isEmpty ? "gRPC status: \(status.code)" : detail
                )
            }

            guard let rawTensor = state.firstFinishedImageTensor() else {
                throw EngineError.outputMissing
            }
            return try DrawThingsTensorCodec.decodeImageTensorToPNG(rawTensor)
        } onCancel: {
            Task { await self.cancel(jobId: jobId) }
        }
    }

    private func loadManifest(binaryPath: String) -> EngineManifest? {
        let fm = FileManager.default
        let candidates: [URL] = [
            URL(fileURLWithPath: binaryPath).deletingLastPathComponent().appendingPathComponent("engine-manifest.json"),
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Atelier/engine-manifest.json")
        ]
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let manifest = try? JSONDecoder().decode(EngineManifest.self, from: data) {
                return manifest
            }
        }
        return nil
    }
}

/// Thread-safe accumulator for streamed `ImageGenerationResponse` chunks and progress signposts.
private final class StreamAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let modelFile: String
    private let totalSteps: Int

    private var partialChunk = Data()
    private var completedImageTensors: [Data] = []
    private var logs: [String] = []
    private var _sawSampling = false

    init(modelFile: String, totalSteps: Int) {
        self.modelFile = modelFile
        self.totalSteps = max(1, totalSteps)
    }

    var sawSampling: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _sawSampling
    }

    func firstFinishedImageTensor() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return completedImageTensors.first
    }

    func snapshotLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return logs
    }

    func handle(
        response: ImageGenerationResponse,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) {
        // 1. Reassemble chunked generated image payloads
        if !response.generatedImages.isEmpty {
            lock.lock()
            switch response.chunkState {
            case .moreChunks:
                if let first = response.generatedImages.first {
                    partialChunk.append(first)
                }
            case .lastChunk, .UNRECOGNIZED:
                for (i, chunk) in response.generatedImages.enumerated() {
                    if i == 0 && !partialChunk.isEmpty {
                        var combined = partialChunk
                        combined.append(chunk)
                        completedImageTensors.append(combined)
                        partialChunk = Data()
                    } else {
                        completedImageTensors.append(chunk)
                    }
                }
            }
            lock.unlock()
        }

        // 2. Decode progress signpost + optional live latent preview
        if response.hasCurrentSignpost {
            let previewData: Data? = response.hasPreviewImage
                ? DrawThingsTensorCodec.decodePreviewLatentToPNG(response.previewImage, modelFile: modelFile)
                : nil

            let progress = mapSignpost(
                response.currentSignpost,
                totalSteps: totalSteps,
                previewPNGData: previewData
            )

            lock.lock()
            if progress.currentStep != nil {
                _sawSampling = true
            }
            if !progress.logLine.isEmpty {
                logs.append(progress.logLine)
            }
            lock.unlock()

            onProgress(progress)
        }
    }

    private func mapSignpost(
        _ signpost: ImageGenerationSignpostProto,
        totalSteps: Int,
        previewPNGData: Data?
    ) -> GenerationProgress {
        switch signpost.signpost {
        case .textEncoded:
            return GenerationProgress(
                stage: "Encoding prompt",
                currentStep: 0,
                totalSteps: totalSteps,
                fraction: 0.06,
                logLine: "Prompt encoded",
                previewPNGData: previewPNGData
            )
        case .imageEncoded:
            return GenerationProgress(
                stage: "Encoding reference inputs",
                currentStep: 0,
                totalSteps: totalSteps,
                fraction: 0.10,
                logLine: "Reference inputs encoded",
                previewPNGData: previewPNGData
            )
        case .sampling(let sampling):
            let step = min(max(Int(sampling.step) + 1, 1), totalSteps)
            let frac = 0.12 + 0.78 * (Double(step) / Double(totalSteps))
            return GenerationProgress(
                stage: "Sampling step \(step)/\(totalSteps)",
                currentStep: step,
                totalSteps: totalSteps,
                fraction: min(0.92, frac),
                logLine: "Sampling \(step)/\(totalSteps)",
                previewPNGData: previewPNGData
            )
        case .imageDecoded:
            return GenerationProgress(
                stage: "Decoding final image",
                currentStep: totalSteps,
                totalSteps: totalSteps,
                fraction: 0.95,
                logLine: "VAE image decoded",
                previewPNGData: previewPNGData
            )
        case .secondPassImageEncoded, .secondPassSampling, .secondPassImageDecoded:
            return GenerationProgress(
                stage: "Running second pass",
                currentStep: totalSteps,
                totalSteps: totalSteps,
                fraction: 0.94,
                logLine: "Second-pass refinement",
                previewPNGData: previewPNGData
            )
        case .faceRestored:
            return GenerationProgress(
                stage: "Restoring faces",
                currentStep: totalSteps,
                totalSteps: totalSteps,
                fraction: 0.97,
                logLine: "Face restoration",
                previewPNGData: previewPNGData
            )
        case .imageUpscaled:
            return GenerationProgress(
                stage: "Upscaling image",
                currentStep: totalSteps,
                totalSteps: totalSteps,
                fraction: 0.98,
                logLine: "Image upscaled",
                previewPNGData: previewPNGData
            )
        case .none:
            return GenerationProgress(
                stage: "Running Metal inference",
                currentStep: nil,
                totalSteps: totalSteps,
                fraction: nil,
                logLine: "",
                previewPNGData: previewPNGData
            )
        }
    }
}
