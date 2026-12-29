import Foundation
import StudioCore

/// Standalone Apple Silicon Metal backend powered by `draw-things-cli` (from `drawthingsai/draw-things-community`).
/// Runs completely independently of the Draw Things macOS app using `--local --offline --models-dir`.
public actor DrawThingsSidecarBackend: GenerationBackend {
    public nonisolated let identifier = "draw-things-cli"

    private var binaryPath: String
    private var modelsDirectoryPath: String
    private var activeProcesses: [UUID: Process] = [:]

    public init(binaryPath: String, modelsDirectoryPath: String) {
        self.binaryPath = binaryPath
        self.modelsDirectoryPath = modelsDirectoryPath
    }

    public func updateConfiguration(binaryPath: String, modelsDirectoryPath: String) {
        self.binaryPath = binaryPath
        self.modelsDirectoryPath = modelsDirectoryPath
    }

    public func healthCheck() async -> BackendHealthStatus {
        let fm = FileManager.default
        let binExists = fm.isExecutableFile(atPath: binaryPath)
        let modelsExists = fm.fileExists(atPath: modelsDirectoryPath)
        let catalog = LocalModelCatalog.scan(directory: URL(fileURLWithPath: modelsDirectoryPath))
        let manifest = loadManifest()

        var version = "unavailable"
        if binExists {
            version = (try? await readVersion(binary: binaryPath)) ?? "dev"
        }

        let isReady = binExists && modelsExists && !catalog.models.isEmpty
        let message: String
        if !binExists {
            message = "Engine binary missing at \(binaryPath). Run scripts/sync-engine.sh or configure path in Settings."
        } else if !modelsExists {
            message = "Models directory missing at \(modelsDirectoryPath)."
        } else if catalog.models.isEmpty {
            message = "No .ckpt diffusion models found in \(modelsDirectoryPath)."
        } else {
            message = "Standalone Metal engine ready (\(catalog.models.count) models, \(catalog.loras.count) LoRAs)."
        }

        return BackendHealthStatus(
            isReady: isReady,
            engineName: "Draw Things Community CLI (Standalone Metal)",
            engineVersion: version,
            binaryPath: binaryPath,
            modelsDirectory: modelsDirectoryPath,
            modelCount: catalog.models.count,
            upstreamCommit: manifest?.upstreamCommit,
            lastSyncedAt: manifest?.syncedAt,
            message: message
        )
    }

    public func cancel(jobId: UUID) async {
        if let proc = activeProcesses[jobId], proc.isRunning {
            proc.terminate()
        }
        activeProcesses.removeValue(forKey: jobId)
    }

    public func generate(
        request: GenerationRequest,
        onProgress: @escaping @Sendable (GenerationProgress) -> Void
    ) async throws -> GenerationOutput {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryPath) else {
            throw EngineError.binaryNotFound(binaryPath)
        }
        guard fm.fileExists(atPath: modelsDirectoryPath) else {
            throw EngineError.modelsDirectoryNotFound(modelsDirectoryPath)
        }

        let start = Date()
        let tempDir = fm.temporaryDirectory.appendingPathComponent("atelier-job-\(request.jobId.uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // 1. Write prompt verbatim to UTF-8 file (never shell-escaped or truncated).
        let promptFile = tempDir.appendingPathComponent("prompt.txt")
        try request.recipe.prompt.write(to: promptFile, atomically: true, encoding: .utf8)

        let negativePromptFile = tempDir.appendingPathComponent("negative_prompt.txt")
        let hasNegative = !request.recipe.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasNegative {
            try request.recipe.negativePrompt.write(to: negativePromptFile, atomically: true, encoding: .utf8)
        }

        // 2. Write JSGenerationConfiguration JSON override with exact concrete seed & LoRAs.
        let configFile = tempDir.appendingPathComponent("config.json")
        let configData = try request.recipe.toDrawThingsConfigJSON()
        try configData.write(to: configFile, options: .atomic)

        let outputFile = tempDir.appendingPathComponent("output.png")

        // 3. Construct exact CLI arguments (always --local --offline --no-download-missing).
        var args: [String] = [
            "generate",
            "--local",
            "--offline",
            "--no-download-missing",
            "--disable-preview",
            "--models-dir", modelsDirectoryPath,
            "--model", request.recipe.modelFile,
            "--prompt-file", promptFile.path,
            "--config-file", configFile.path,
            "--width", String(request.recipe.width),
            "--height", String(request.recipe.height),
            "--steps", String(request.recipe.steps),
            "--cfg", String(request.recipe.guidanceScale),
            "--strength", String(request.recipe.strength),
            "--seed", String(request.recipe.seed),
            "--output", outputFile.path
        ]

        if hasNegative {
            args.append(contentsOf: ["--negative-prompt-file", negativePromptFile.path])
        }

        let existingRefs = request.referenceImageURLs.filter { fm.fileExists(atPath: $0.path) }
        for refURL in existingRefs {
            args.append(contentsOf: ["--image", refURL.path])
        }
        let hasCanvasRole = request.recipe.referenceImages.contains { $0.role == .canvas }
        if request.cropCanvasToFit && hasCanvasRole && !existingRefs.isEmpty {
            args.append("--crop")
        }

        onProgress(GenerationProgress(
            stage: "Launching Metal engine",
            currentStep: 0,
            totalSteps: request.recipe.steps,
            fraction: 0.02,
            logLine: "Model: \(request.recipe.modelFile) | Seed: \(request.recipe.seed) | Steps: \(request.recipe.steps)"
        ))

        let version = (try? await readVersion(binary: binaryPath)) ?? "dev"
        let maxAttempts = 2
        var lastLogs: [String] = []
        var lastExitCode: Int32 = 0

        for attempt in 1...maxAttempts {
            let logBox = LockedLogBuffer()
            let sawSampling = LockedFlag()
            let totalSteps = request.recipe.steps

            let emitLine: @Sendable (String) -> Void = { rawLine in
                let stripped = Self.stripANSIEscapes(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stripped.isEmpty else { return }
                logBox.append(stripped)
                let parsed = Self.parseProgress(from: stripped, fallbackTotalSteps: totalSteps)
                if parsed.currentStep != nil {
                    sawSampling.setTrue()
                }
                onProgress(parsed)
            }

            if Task.isCancelled {
                throw EngineError.cancelled
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: binaryPath)
            process.arguments = args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            activeProcesses[request.jobId] = process

            let exitCode: Int32 = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(throwing: EngineError.cancelled)
                        return
                    }

                    let drainGroup = DispatchGroup()
                    let stdoutReader = PipeLineBuffer(onLine: emitLine)
                    let stderrReader = PipeLineBuffer(onLine: emitLine)
                    let outHandle = stdoutPipe.fileHandleForReading
                    let errHandle = stderrPipe.fileHandleForReading

                    drainGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { drainGroup.leave() }
                        while true {
                            let chunk = outHandle.availableData
                            if chunk.isEmpty { break }
                            stdoutReader.append(chunk)
                        }
                        stdoutReader.flush()
                        try? outHandle.close()
                    }

                    drainGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { drainGroup.leave() }
                        while true {
                            let chunk = errHandle.availableData
                            if chunk.isEmpty { break }
                            stderrReader.append(chunk)
                        }
                        stderrReader.flush()
                        try? errHandle.close()
                    }

                    process.terminationHandler = { proc in
                        drainGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                            continuation.resume(returning: proc.terminationStatus)
                        }
                    }
                    do {
                        try process.run()
                        try? stdoutPipe.fileHandleForWriting.close()
                        try? stderrPipe.fileHandleForWriting.close()
                    } catch {
                        try? stdoutPipe.fileHandleForWriting.close()
                        try? stderrPipe.fileHandleForWriting.close()
                        try? outHandle.close()
                        try? errHandle.close()
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: {
                if process.isRunning {
                    process.terminate()
                }
                Task { await self.cancel(jobId: request.jobId) }
            }

            activeProcesses.removeValue(forKey: request.jobId)

            if Task.isCancelled {
                throw EngineError.cancelled
            }

            lastLogs = logBox.snapshot()
            lastExitCode = exitCode

            if exitCode == 0 {
                break
            }
            if exitCode == 15 || exitCode == 2 {
                throw EngineError.cancelled
            }

            // Upstream draw-things-cli (ccv_nnc_mps.m mpmemmap) can transiently abort with SIGABRT (status 6)
            // during initial model weight mmap under Metal/VM pressure. Pause briefly and retry once automatically.
            if exitCode == 6 && !sawSampling.value && attempt < maxAttempts {
                onProgress(GenerationProgress(
                    stage: "Retrying after Metal memory-map abort (attempt 2/2)...",
                    currentStep: 0,
                    totalSteps: totalSteps,
                    fraction: 0.02,
                    logLine: "Engine hit transient SIGABRT during model load — retrying..."
                ))
                try? await Task.sleep(for: .milliseconds(1200))
                continue
            }
            break
        }

        let logs = lastLogs
        guard lastExitCode == 0 else {
            let tail = logs.suffix(8).joined(separator: "\n")
            if lastExitCode == 6 {
                let hint = "Metal engine aborted (SIGABRT) while memory-mapping model weights — usually caused by transient unified GPU memory pressure (e.g. Xcode Simulator, other AI/GPU apps). Try generating again or closing memory-heavy apps."
                let detail = tail.isEmpty ? hint : "\(hint)\n\(tail)"
                throw EngineError.processFailed(exitCode: lastExitCode, stderr: detail)
            }
            throw EngineError.processFailed(exitCode: lastExitCode, stderr: tail)
        }

        guard fm.fileExists(atPath: outputFile.path) else {
            throw EngineError.outputMissing
        }

        let pngData = try Data(contentsOf: outputFile)
        let elapsed = Date().timeIntervalSince(start)

        let totalSteps = request.recipe.steps
        onProgress(GenerationProgress(
            stage: "Complete",
            currentStep: totalSteps,
            totalSteps: totalSteps,
            fraction: 1.0,
            logLine: String(format: "Generated in %.1fs", elapsed)
        ))

        return GenerationOutput(
            pngData: pngData,
            durationSeconds: elapsed,
            engineVersion: version,
            logs: logs
        )
    }

    private func readVersion(binary: String) async throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["--version"]
        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe

        return try await withCheckedThrowingContinuation { continuation in
            let drainGroup = DispatchGroup()
            let box = LockedDataBuffer()
            let outHandle = pipe.fileHandleForReading
            let errHandle = errPipe.fileHandleForReading

            drainGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { drainGroup.leave() }
                while true {
                    let chunk = outHandle.availableData
                    if chunk.isEmpty { break }
                    box.append(chunk)
                }
                try? outHandle.close()
            }

            drainGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { drainGroup.leave() }
                while !errHandle.availableData.isEmpty {}
                try? errHandle.close()
            }

            proc.terminationHandler = { _ in
                drainGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                    let text = String(data: box.snapshot(), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: (text?.isEmpty == false ? text! : "dev"))
                }
            }
            do {
                try proc.run()
                try? pipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
            } catch {
                try? pipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
                try? outHandle.close()
                try? errHandle.close()
                continuation.resume(throwing: error)
            }
        }
    }

    private func loadManifest() -> EngineManifest? {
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

    /// Strips ANSI CSI terminal escape sequences (such as `\u{1B}[1A\u{1B}[K` cursor/clear codes)
    /// emitted by `draw-things-cli` progress bars so logs and errors stay clean in the UI.
    public static func stripANSIEscapes(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[A-Za-z]"#) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// Parses progress lines from `draw-things-cli` (e.g., `Sampling 3/8`, `45%`, `Text encoding`, `Decoding`).
    public static func parseProgress(from line: String, fallbackTotalSteps: Int) -> GenerationProgress {
        let lower = line.lowercased()
        // Pattern: step X/Y
        if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*/\s*(\d+)"#),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let r1 = Range(match.range(at: 1), in: line),
           let r2 = Range(match.range(at: 2), in: line),
           let step = Int(line[r1]),
           let total = Int(line[r2]),
           total > 0 {
            let stage = lower.contains("decod") ? "Decoding image" : "Sampling step \(step)/\(total)"
            return GenerationProgress(
                stage: stage,
                currentStep: step,
                totalSteps: total,
                fraction: min(0.98, max(0.05, Double(step) / Double(total))),
                logLine: line
            )
        }
        // Pattern: NN%
        if let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let r1 = Range(match.range(at: 1), in: line),
           let pct = Int(line[r1]) {
            return GenerationProgress(
                stage: "Generating (\(pct)%)",
                currentStep: nil,
                totalSteps: fallbackTotalSteps,
                fraction: min(0.99, Double(pct) / 100.0),
                logLine: line
            )
        }

        let stage: String
        if lower.contains("text") || lower.contains("encod") {
            stage = "Encoding prompt"
        } else if lower.contains("load") {
            stage = "Loading model weights"
        } else if lower.contains("decod") || lower.contains("vae") {
            stage = "Decoding latent image"
        } else if lower.contains("sav") {
            stage = "Saving PNG"
        } else {
            stage = "Running inference"
        }
        return GenerationProgress(stage: stage, currentStep: nil, totalSteps: fallbackTotalSteps, fraction: nil, logLine: line)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func setTrue() {
        lock.lock()
        _value = true
        lock.unlock()
    }
}

private final class LockedLogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// Buffers raw bytes across pipe read boundaries and emits complete lines separated by `\n` or `\r`,
/// preventing split progress tokens (e.g. `"Sampling 3"` + `"/8\n"`) or split multi-byte UTF-8 sequences.
private final class PipeLineBuffer: @unchecked Sendable {
    private var buffer = Data()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ chunk: Data) {
        buffer.append(chunk)
        while let sepIdx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer[..<sepIdx]
            buffer.removeSubrange(...sepIdx)
            if !lineData.isEmpty {
                let text = String(decoding: lineData, as: UTF8.self)
                onLine(text)
            }
        }
    }

    func flush() {
        guard !buffer.isEmpty else { return }
        let text = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: false)
        onLine(text)
    }
}
