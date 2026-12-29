import Foundation
import StudioCore

/// Unified backend router that delegates generation to either:
/// - `DrawThingsGRPCBackend` (default — full open-source `gRPCServerCLI` with masks, ControlNet hints,
///   explicit Moodboard/Canvas, live previews, and warm weights cache), or
/// - `DrawThingsSidecarBackend` (legacy `draw-things-cli` fallback for A/B comparison).
public actor SwitchableGenerationBackend: GenerationBackend {
    public nonisolated let identifier = "atelier-engine"

    private var mode: EngineBackendMode
    private let grpcBackend: DrawThingsGRPCBackend
    private let cliBackend: DrawThingsSidecarBackend

    public init(settings: AppSettings) {
        self.mode = settings.engineBackendMode
        self.grpcBackend = DrawThingsGRPCBackend(
            binaryPath: settings.grpcServerBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath,
            weightsCacheGB: settings.weightsCacheGB
        )
        self.cliBackend = DrawThingsSidecarBackend(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )
    }

    public func activeBackendIdentifier() -> String {
        switch mode {
        case .grpcServer: return grpcBackend.identifier
        case .legacyCLI: return cliBackend.identifier
        }
    }

    public func updateConfiguration(settings: AppSettings) async {
        let oldMode = self.mode
        self.mode = settings.engineBackendMode
        await grpcBackend.updateConfiguration(
            binaryPath: settings.grpcServerBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath,
            weightsCacheGB: settings.weightsCacheGB
        )
        await cliBackend.updateConfiguration(
            binaryPath: settings.engineBinaryPath,
            modelsDirectoryPath: settings.modelsDirectoryPath
        )
        if oldMode == .grpcServer && settings.engineBackendMode != .grpcServer {
            await grpcBackend.shutdown()
        }
    }

    public func restartGRPCServer() async throws -> GRPCServerProcessManager.EndpointInfo {
        try await grpcBackend.restartServer()
    }

    public func shutdown() async {
        await grpcBackend.shutdown()
    }

    public func healthCheck() async -> BackendHealthStatus {
        switch mode {
        case .grpcServer:
            return await grpcBackend.healthCheck()
        case .legacyCLI:
            return await cliBackend.healthCheck()
        }
    }

    public func generate(
        request: GenerationRequest,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) async throws -> GenerationOutput {
        switch mode {
        case .grpcServer:
            return try await grpcBackend.generate(request: request, onProgress: onProgress)
        case .legacyCLI:
            return try await cliBackend.generate(request: request, onProgress: onProgress)
        }
    }

    public func cancel(jobId: UUID) async {
        await grpcBackend.cancel(jobId: jobId)
        await cliBackend.cancel(jobId: jobId)
    }
}
