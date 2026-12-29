import Foundation
import StudioCore

public struct InterrogationPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let prompt: String

    public init(id: String, name: String, prompt: String) {
        self.id = id
        self.name = name
        self.prompt = prompt
    }

    public static let defaults: [InterrogationPreset] = [
        InterrogationPreset(
            id: "recreate-prompt",
            name: "Reverse-Engineer Prompt",
            prompt: "Write a detailed, natural-language image generation prompt that would recreate this exact image. Include artistic medium and brushwork, subject appearance, exact body pose and gaze direction, attire and props, setting, lighting, color palette, and camera framing. Output only the prompt."
        ),
        InterrogationPreset(
            id: "visual-audit",
            name: "Visual & Anatomy Critique",
            prompt: "Inspect this generated image carefully. List: (1) What works well visually, (2) Any anatomy, pose, gaze, prop, or physics errors, (3) Specific concrete prompt edits to fix those issues."
        ),
        InterrogationPreset(
            id: "style-lighting",
            name: "Style & Lighting Breakdown",
            prompt: "Analyze the artistic medium, brushwork texture, lighting setup, color palette, lens/camera angle, and composition of this image in concise bullet points."
        ),
        InterrogationPreset(
            id: "concise-caption",
            name: "Concise Caption",
            prompt: "Provide a crisp 2-sentence caption describing the main subject, pose, action, and setting in this image."
        )
    ]
}

public enum InterrogationError: Error, LocalizedError, Sendable {
    case imageNotFound(String)
    case binaryNotFound(String)
    case invalidEndpoint(String)
    case executionFailed(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .imageNotFound(let path): return "Image file not found at \(path)"
        case .binaryNotFound(let path): return "mlx_vlm.generate binary not found at \(path)"
        case .invalidEndpoint(let url): return "Invalid VLM server URL: \(url)"
        case .executionFailed(let msg): return "Vision model failed: \(msg)"
        case .emptyResponse: return "Vision model returned an empty response."
        }
    }
}

public protocol VLMProvider: Sendable {
    var providerName: String { get }
    func query(imageURL: URL, prompt: String, maxTokens: Int) async throws -> String
    func queryText(prompt: String, maxTokens: Int) async throws -> String
}

/// Runs any local Apple Silicon MLX Vision-Language Model (Qwen3-VL, Qwen3.5, Gemma 3, etc.)
/// via `mlx_vlm.generate` without requiring an external server.
public struct MLXVLMProvider: VLMProvider {
    public let providerName = "Local MLX VLM"
    public let binaryPath: String
    public let modelID: String
    public let offlineOnly: Bool

    public init(binaryPath: String, modelID: String, offlineOnly: Bool = true) {
        self.binaryPath = binaryPath
        self.modelID = modelID
        self.offlineOnly = offlineOnly
    }

    public func query(imageURL: URL, prompt: String, maxTokens: Int = 700) async throws -> String {
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw InterrogationError.imageNotFound(imageURL.path)
        }
        return try await runMLXVLM(imagePath: imageURL.path, prompt: prompt, maxTokens: maxTokens)
    }

    public func queryText(prompt: String, maxTokens: Int = 1000) async throws -> String {
        return try await runMLXVLM(imagePath: nil, prompt: prompt, maxTokens: maxTokens)
    }

    private func runMLXVLM(imagePath: String?, prompt: String, maxTokens: Int) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw InterrogationError.binaryNotFound(binaryPath)
        }

        var args = [
            "--model", modelID,
            "--prompt", prompt,
            "--max-tokens", String(maxTokens),
            "--temp", "0.1"
        ]
        if let imagePath {
            args.insert(contentsOf: ["--image", imagePath], at: 2)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        if offlineOnly {
            env["HF_HUB_OFFLINE"] = "1"
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        final class PipeAccumulator: @unchecked Sendable {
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

        let outBox = PipeAccumulator()
        let errBox = PipeAccumulator()

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                // Concurrently drain stdout and stderr until EOF so child processes emitting >64KB
                // NEVER fill the macOS kernel pipe buffer and deadlock.
                let drainGroup = DispatchGroup()
                let outHandle = outPipe.fileHandleForReading
                let errHandle = errPipe.fileHandleForReading

                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { drainGroup.leave() }
                    while true {
                        let chunk = outHandle.availableData
                        if chunk.isEmpty { break }
                        outBox.append(chunk)
                    }
                    try? outHandle.close()
                }

                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { drainGroup.leave() }
                    while true {
                        let chunk = errHandle.availableData
                        if chunk.isEmpty { break }
                        errBox.append(chunk)
                    }
                    try? errHandle.close()
                }

                proc.terminationHandler = { p in
                    drainGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        continuation.resume(returning: p.terminationStatus)
                    }
                }
                do {
                    try proc.run()
                    // Close parent-side write ends so EOF is delivered immediately when child exits.
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                } catch {
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    try? outHandle.close()
                    try? errHandle.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if proc.isRunning {
                proc.terminate()
            }
        }

        if Task.isCancelled {
            throw CancellationError()
        }

        let stdout = String(data: outBox.snapshot(), encoding: .utf8) ?? ""
        let stderr = String(data: errBox.snapshot(), encoding: .utf8) ?? ""

        guard status == 0 else {
            throw InterrogationError.executionFailed(stderr.isEmpty ? stdout : stderr)
        }

        let cleaned = Self.extractAnswer(from: stdout)
        guard !cleaned.isEmpty else {
            throw InterrogationError.emptyResponse
        }
        return cleaned
    }

    /// Strips `mlx_vlm.generate` banner/metrics separators (`==========`) and stats lines.
    public static func extractAnswer(from rawStdout: String) -> String {
        let separator = "=========="
        let parts = rawStdout.components(separatedBy: separator)
        var candidate: String
        if parts.count >= 3 {
            candidate = parts[1]
        } else if parts.count == 2 {
            candidate = parts[1]
        } else {
            candidate = rawStdout
        }

        // Remove common mlx_vlm echoed metadata lines if present
        let filteredLines = candidate.components(separatedBy: .newlines).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Files:") { return false }
            if trimmed.hasPrefix("Prompt:") && trimmed.contains("tokens-per-sec") { return false }
            if trimmed.hasPrefix("Generation:") && trimmed.contains("tokens-per-sec") { return false }
            if trimmed.hasPrefix("Peak memory:") { return false }
            return true
        }

        var text = filteredLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip <think>...</think> blocks if a reasoning VLM emits them
        if let regex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}

/// Calls any OpenAI-compatible multimodal `/v1/chat/completions` endpoint
/// (e.g., `mlx_vlm.server` on :8080, LM Studio on :1234, Ollama on :11434, or vLLM).
public struct OpenAIVisionProvider: VLMProvider {
    public let providerName = "OpenAI-Compatible VLM"
    public let endpointURL: String
    public let modelID: String
    public let apiKey: String

    public init(endpointURL: String, modelID: String, apiKey: String = "") {
        self.endpointURL = endpointURL
        self.modelID = modelID
        self.apiKey = apiKey
    }

    public func query(imageURL: URL, prompt: String, maxTokens: Int = 900) async throws -> String {
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw InterrogationError.imageNotFound(imageURL.path)
        }
        let base = endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let fullStr = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: fullStr) else {
            throw InterrogationError.invalidEndpoint(fullStr)
        }

        let imageData = try Data(contentsOf: imageURL)
        let ext = imageURL.pathExtension.lowercased()
        let mime = ext == "jpg" || ext == "jpeg" ? "image/jpeg" : "image/png"
        let b64 = imageData.base64EncodedString()

        let payload: [String: Any] = [
            "model": modelID,
            "temperature": 0.1,
            "max_tokens": maxTokens,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(b64)"]]
                    ]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw InterrogationError.executionFailed("HTTP \(http.statusCode): \(body)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw InterrogationError.emptyResponse
        }

        return MLXVLMProvider.extractAnswer(from: content)
    }

    public func queryText(prompt: String, maxTokens: Int = 1000) async throws -> String {
        let base = endpointURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let fullStr = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: fullStr) else {
            throw InterrogationError.invalidEndpoint(fullStr)
        }

        let payload: [String: Any] = [
            "model": modelID,
            "temperature": 0.1,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw InterrogationError.executionFailed("HTTP \(http.statusCode): \(body)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw InterrogationError.emptyResponse
        }

        return MLXVLMProvider.extractAnswer(from: content)
    }
}

public struct InterrogationService: Sendable {
    public init() {}

    public func makeProvider(settings: AppSettings) -> any VLMProvider {
        switch settings.vlmProviderKind {
        case .mlxVLM:
            return MLXVLMProvider(
                binaryPath: settings.vlmBinaryPath,
                modelID: settings.vlmModelID,
                offlineOnly: settings.vlmOfflineOnly
            )
        case .openAICompatible:
            return OpenAIVisionProvider(
                endpointURL: settings.vlmEndpointURL,
                modelID: settings.vlmModelID,
                apiKey: settings.vlmAPIKey
            )
        }
    }

    public func interrogate(
        imageURL: URL,
        prompt: String,
        settings: AppSettings,
        maxTokens: Int = 700
    ) async throws -> InterrogationRecord {
        let start = Date()
        let provider = makeProvider(settings: settings)
        let output = try await provider.query(imageURL: imageURL, prompt: prompt, maxTokens: maxTokens)
        return InterrogationRecord(
            providerName: provider.providerName,
            modelID: settings.vlmModelID,
            promptUsed: prompt,
            outputText: output,
            durationSeconds: Date().timeIntervalSince(start)
        )
    }

    public func generateText(
        prompt: String,
        settings: AppSettings,
        maxTokens: Int = 1000
    ) async throws -> String {
        let provider = makeProvider(settings: settings)
        return try await provider.queryText(prompt: prompt, maxTokens: maxTokens)
    }
}
