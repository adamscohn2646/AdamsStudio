import Foundation

public enum EngineBackendMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case grpcServer = "Local Engine Server (gRPC)"
    case legacyCLI = "Legacy CLI (draw-things-cli)"

    public var id: String { rawValue }
}

public enum VLMProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case mlxVLM = "Local MLX VLM"
    case openAICompatible = "OpenAI-Compatible Server (LM Studio / Ollama / vLLM)"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let matched = VLMProviderKind(rawValue: raw) {
            self = matched
        } else if raw.localizedCaseInsensitiveContains("openai") || raw.localizedCaseInsensitiveContains("lm studio") {
            self = .openAICompatible
        } else {
            self = .mlxVLM
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var modelsDirectoryPath: String
    public var engineBackendMode: EngineBackendMode
    public var grpcServerBinaryPath: String
    public var weightsCacheGB: Int
    public var autoBumpSeedOnSelfCollision: Bool
    public var engineBinaryPath: String

    // Pluggable Image Interrogation & Spec Verification VLM config
    public var vlmProviderKind: VLMProviderKind
    public var vlmModelID: String
    public var vlmBinaryPath: String
    public var vlmEndpointURL: String
    public var vlmAPIKey: String
    public var vlmOfflineOnly: Bool
    public var defaultInterrogationPrompt: String

    // Saved per-model sticky defaults keyed by model filename
    public var customModelProfiles: [String: ModelProfile]

    public init(
        modelsDirectoryPath: String = AppSettings.defaultModelsDirectoryPath(),
        engineBackendMode: EngineBackendMode = .grpcServer,
        grpcServerBinaryPath: String = AppSettings.defaultGRPCServerBinaryPath(),
        weightsCacheGB: Int = 8,
        autoBumpSeedOnSelfCollision: Bool = true,
        engineBinaryPath: String = AppSettings.defaultEngineBinaryPath(),
        vlmProviderKind: VLMProviderKind = .mlxVLM,
        vlmModelID: String = AppSettings.defaultVLMModelID(),
        vlmBinaryPath: String = AppSettings.defaultMLXVLMPath(),
        vlmEndpointURL: String = "http://127.0.0.1:8080/v1",
        vlmAPIKey: String = "",
        vlmOfflineOnly: Bool = true,
        defaultInterrogationPrompt: String = "Describe this image in rich, precise visual detail suitable for recreating it with an AI image generator. Cover artistic medium/brushwork, subject identity, exact pose and gaze direction, attire/props, environment, lighting, color palette, and composition.",
        customModelProfiles: [String: ModelProfile] = [:]
    ) {
        self.modelsDirectoryPath = modelsDirectoryPath
        self.engineBackendMode = engineBackendMode
        self.grpcServerBinaryPath = grpcServerBinaryPath
        self.weightsCacheGB = max(0, min(64, weightsCacheGB))
        self.autoBumpSeedOnSelfCollision = autoBumpSeedOnSelfCollision
        self.engineBinaryPath = engineBinaryPath
        self.vlmProviderKind = vlmProviderKind
        self.vlmModelID = vlmModelID
        self.vlmBinaryPath = vlmBinaryPath
        self.vlmEndpointURL = vlmEndpointURL
        self.vlmAPIKey = vlmAPIKey
        self.vlmOfflineOnly = vlmOfflineOnly
        self.defaultInterrogationPrompt = defaultInterrogationPrompt
        self.customModelProfiles = customModelProfiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        self.modelsDirectoryPath = try c.decodeIfPresent(String.self, forKey: .modelsDirectoryPath) ?? defaults.modelsDirectoryPath
        self.engineBackendMode = try c.decodeIfPresent(EngineBackendMode.self, forKey: .engineBackendMode) ?? defaults.engineBackendMode
        let decodedGRPC = try c.decodeIfPresent(String.self, forKey: .grpcServerBinaryPath)
        self.grpcServerBinaryPath = Self.resolveEngineBinaryPath(
            savedPath: decodedGRPC,
            bundledSubpath: "Engine/gRPCServerCLI",
            fallback: { defaults.grpcServerBinaryPath }
        )
        self.weightsCacheGB = max(0, min(64, try c.decodeIfPresent(Int.self, forKey: .weightsCacheGB) ?? defaults.weightsCacheGB))
        self.autoBumpSeedOnSelfCollision = try c.decodeIfPresent(Bool.self, forKey: .autoBumpSeedOnSelfCollision) ?? defaults.autoBumpSeedOnSelfCollision
        let decodedCLI = try c.decodeIfPresent(String.self, forKey: .engineBinaryPath)
        self.engineBinaryPath = Self.resolveEngineBinaryPath(
            savedPath: decodedCLI,
            bundledSubpath: "Engine/draw-things-cli",
            fallback: { defaults.engineBinaryPath }
        )
        self.vlmProviderKind = try c.decodeIfPresent(VLMProviderKind.self, forKey: .vlmProviderKind) ?? defaults.vlmProviderKind
        self.vlmModelID = try c.decodeIfPresent(String.self, forKey: .vlmModelID) ?? defaults.vlmModelID
        self.vlmBinaryPath = try c.decodeIfPresent(String.self, forKey: .vlmBinaryPath) ?? defaults.vlmBinaryPath
        self.vlmEndpointURL = try c.decodeIfPresent(String.self, forKey: .vlmEndpointURL) ?? defaults.vlmEndpointURL
        self.vlmAPIKey = try c.decodeIfPresent(String.self, forKey: .vlmAPIKey) ?? defaults.vlmAPIKey
        self.vlmOfflineOnly = try c.decodeIfPresent(Bool.self, forKey: .vlmOfflineOnly) ?? defaults.vlmOfflineOnly
        self.defaultInterrogationPrompt = try c.decodeIfPresent(String.self, forKey: .defaultInterrogationPrompt) ?? defaults.defaultInterrogationPrompt
        self.customModelProfiles = try c.decodeIfPresent([String: ModelProfile].self, forKey: .customModelProfiles) ?? defaults.customModelProfiles
    }

    public static func defaultModelsDirectoryPath() -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let standalone = "\(home)/AtelierModels"
        if fm.fileExists(atPath: standalone) {
            return standalone
        }
        let existingDT = "\(home)/Library/Containers/com.liuliu.draw-things/Data/Documents/Models"
        if fm.fileExists(atPath: existingDT) {
            return existingDT
        }
        return standalone
    }

    /// Heals stale saved engine paths (e.g., after renaming or moving the `.app` bundle).
    /// Always prefers the currently running app bundle's embedded binary when the saved path
    /// no longer exists or points inside another `.app/Contents/Resources/Engine/` bundle,
    /// while preserving valid custom external binary paths chosen by the user.
    public static func resolveEngineBinaryPath(
        savedPath: String?,
        bundledSubpath: String,
        fallback: () -> String
    ) -> String {
        let fm = FileManager.default
        let bundled = Bundle.main.resourceURL?.appendingPathComponent(bundledSubpath).path
        let hasBundled = bundled.map { fm.isExecutableFile(atPath: $0) } ?? false

        guard let raw = savedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallback()
        }

        let isBundledAppPath = raw.contains(".app/Contents/Resources/Engine/")
        if hasBundled, let bundled, (!fm.isExecutableFile(atPath: raw) || isBundledAppPath) {
            return bundled
        }

        if fm.isExecutableFile(atPath: raw) {
            return raw
        }

        let candidate = fallback()
        return fm.isExecutableFile(atPath: candidate) ? candidate : raw
    }

    public static func defaultGRPCServerBinaryPath() -> String {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Engine/gRPCServerCLI").path,
           fm.isExecutableFile(atPath: bundled) {
            return bundled
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(fm.currentDirectoryPath)/dist/Engine/gRPCServerCLI",
            "\(home)/.local/bin/gRPCServerCLI",
            "/opt/homebrew/bin/gRPCServerCLI",
            "/usr/local/bin/gRPCServerCLI"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return "\(home)/.local/bin/gRPCServerCLI"
    }

    public static func defaultEngineBinaryPath() -> String {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Engine/draw-things-cli").path,
           fm.isExecutableFile(atPath: bundled) {
            return bundled
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/draw-things-cli",
            "/opt/homebrew/bin/draw-things-cli",
            "/usr/local/bin/draw-things-cli"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return "\(home)/.local/bin/draw-things-cli"
    }

    public static func defaultMLXVLMPath() -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = []

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":").map(String.init) where !dir.isEmpty {
                candidates.append("\(dir)/mlx_vlm.generate")
            }
        }

        candidates.append(contentsOf: [
            "\(home)/.local/bin/mlx_vlm.generate",
            "/opt/homebrew/bin/mlx_vlm.generate",
            "/usr/local/bin/mlx_vlm.generate"
        ])

        let pyFrameworks = "/Library/Frameworks/Python.framework/Versions"
        if let versions = try? fm.contentsOfDirectory(atPath: pyFrameworks) {
            for version in versions.sorted().reversed() {
                candidates.append("\(pyFrameworks)/\(version)/bin/mlx_vlm.generate")
            }
        }

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/mlx_vlm.generate"
    }

    /// Auto-discovers cached Hugging Face MLX VLM models on disk so the user can pick better
    /// interrogation models without manual typing.
    public static func discoverCachedVLMModels() -> [String] {
        let fm = FileManager.default
        let hubDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
        guard let entries = try? fm.contentsOfDirectory(atPath: hubDir.path) else {
            return ["mlx-community/Qwen3-VL-4B-Instruct-8bit"]
        }
        let vlmHints = ["vl", "vision", "gemma-3", "qwen3.5", "pixtral", "llava", "moondream", "internvl", "minicpm"]
        let discovered = entries
            .filter { $0.hasPrefix("models--") }
            .compactMap { entry -> String? in
                let stripped = String(entry.dropFirst("models--".count))
                guard let range = stripped.range(of: "--") else { return nil }
                let repo = stripped[..<range.lowerBound] + "/" + stripped[range.upperBound...]
                let lower = repo.lowercased()
                guard vlmHints.contains(where: { lower.contains($0) }) else { return nil }
                return String(repo)
            }
            .sorted { a, b in
                // Prefer Qwen3-VL-4B first for fast interactive interrogation, then Qwen3.5, then Gemma-3
                let score: (String) -> Int = { name in
                    if name.lowercased().contains("qwen3-vl-4b") { return 0 }
                    if name.lowercased().contains("qwen3.5") { return 1 }
                    if name.lowercased().contains("gemma-3") { return 2 }
                    return 5
                }
                let sa = score(a), sb = score(b)
                return sa != sb ? sa < sb : a < b
            }
        return discovered.isEmpty ? ["mlx-community/Qwen3-VL-4B-Instruct-8bit"] : discovered
    }

    public static func defaultVLMModelID() -> String {
        discoverCachedVLMModels().first ?? "mlx-community/Qwen3-VL-4B-Instruct-8bit"
    }

    public static func storageURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Atelier", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("settings.json")
    }

    public static func load(from url: URL = AppSettings.storageURL()) -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func save(to url: URL = AppSettings.storageURL()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
