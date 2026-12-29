import Foundation
import StudioCore

public struct GenerationRequest: Sendable {
    public let jobId: UUID
    /// Frozen, immutable recipe captured BEFORE dispatch.
    public let recipe: GenerationRecipe
    /// Optional ordered reference image URLs (first canvas image if present, then moodboard images).
    public let referenceImageURLs: [URL]
    /// Optional binary mask PNG URL.
    public let maskImageURL: URL?
    /// When true and a Canvas reference is provided, passes `--crop` so `draw-things-cli` keeps the
    /// first image as the img2img Canvas even when output width/height aspect ratio differs.
    public let cropCanvasToFit: Bool

    public init(
        jobId: UUID = UUID(),
        recipe: GenerationRecipe,
        referenceImageURLs: [URL] = [],
        maskImageURL: URL? = nil,
        cropCanvasToFit: Bool = true
    ) {
        self.jobId = jobId
        self.recipe = recipe
        self.referenceImageURLs = referenceImageURLs
        self.maskImageURL = maskImageURL
        self.cropCanvasToFit = cropCanvasToFit
    }
}

public struct GenerationProgress: Sendable, Equatable {
    public let stage: String
    public let currentStep: Int?
    public let totalSteps: Int?
    public let fraction: Double?
    public let logLine: String
    /// Optional live denoising preview PNG decoded from intermediate latent tensors (supported by gRPC server).
    public let previewPNGData: Data?

    public init(
        stage: String,
        currentStep: Int? = nil,
        totalSteps: Int? = nil,
        fraction: Double? = nil,
        logLine: String = "",
        previewPNGData: Data? = nil
    ) {
        self.stage = stage
        self.currentStep = currentStep
        self.totalSteps = totalSteps
        self.fraction = fraction
        self.logLine = logLine
        self.previewPNGData = previewPNGData
    }
}

public struct GenerationOutput: Sendable {
    public let pngData: Data
    public let durationSeconds: Double
    public let engineVersion: String
    public let logs: [String]

    public init(pngData: Data, durationSeconds: Double, engineVersion: String, logs: [String]) {
        self.pngData = pngData
        self.durationSeconds = durationSeconds
        self.engineVersion = engineVersion
        self.logs = logs
    }
}

public struct EngineManifest: Codable, Equatable, Sendable {
    public var repository: String
    public var upstreamCommit: String
    public var syncedAt: String
    public var binaryPath: String

    public init(repository: String, upstreamCommit: String, syncedAt: String, binaryPath: String) {
        self.repository = repository
        self.upstreamCommit = upstreamCommit
        self.syncedAt = syncedAt
        self.binaryPath = binaryPath
    }
}

public struct BackendHealthStatus: Sendable, Equatable {
    public let isReady: Bool
    public let engineName: String
    public let engineVersion: String
    public let binaryPath: String
    public let modelsDirectory: String
    public let modelCount: Int
    public let upstreamCommit: String?
    public let lastSyncedAt: String?
    public let message: String

    public init(
        isReady: Bool,
        engineName: String,
        engineVersion: String,
        binaryPath: String,
        modelsDirectory: String,
        modelCount: Int,
        upstreamCommit: String? = nil,
        lastSyncedAt: String? = nil,
        message: String
    ) {
        self.isReady = isReady
        self.engineName = engineName
        self.engineVersion = engineVersion
        self.binaryPath = binaryPath
        self.modelsDirectory = modelsDirectory
        self.modelCount = modelCount
        self.upstreamCommit = upstreamCommit
        self.lastSyncedAt = lastSyncedAt
        self.message = message
    }
}

public enum EngineError: Error, LocalizedError, Sendable {
    case binaryNotFound(String)
    case modelsDirectoryNotFound(String)
    case processFailed(exitCode: Int32, stderr: String)
    case outputMissing
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "Standalone engine binary not found or not executable at: \(path)"
        case .modelsDirectoryNotFound(let path):
            return "Models directory not found at: \(path)"
        case .processFailed(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Engine exited with status \(code). \(trimmed.isEmpty ? "" : trimmed)"
        case .outputMissing:
            return "Engine finished without producing an output PNG."
        case .cancelled:
            return "Generation was cancelled."
        }
    }
}

/// Pluggable local/remote image generation backend protocol.
public protocol GenerationBackend: Sendable {
    var identifier: String { get }
    func healthCheck() async -> BackendHealthStatus
    func generate(
        request: GenerationRequest,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) async throws -> GenerationOutput
    func cancel(jobId: UUID) async
}
