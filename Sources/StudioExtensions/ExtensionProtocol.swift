import Foundation
import StudioCore
import StudioEngine

public struct StudioExtensionMetadata: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let systemImage: String
    public let summary: String

    public init(id: String, name: String, systemImage: String, summary: String) {
        self.id = id
        self.name = name
        self.systemImage = systemImage
        self.summary = summary
    }
}

/// Extensible plugin protocol for adding tools, pre-generation hooks, and post-generation checks.
public protocol StudioExtension: Sendable {
    var metadata: StudioExtensionMetadata { get }
    func beforeGenerate(recipe: GenerationRecipe, settings: AppSettings) async -> String?
    func afterGenerate(record: GenerationRecord, imageURL: URL, settings: AppSettings) async -> String?
}

public extension StudioExtension {
    func beforeGenerate(recipe: GenerationRecipe, settings: AppSettings) async -> String? { nil }
    func afterGenerate(record: GenerationRecord, imageURL: URL, settings: AppSettings) async -> String? { nil }
}

public struct ExtensionRegistry: Sendable {
    public private(set) var extensions: [any StudioExtension]

    public init(extensions: [any StudioExtension] = ExtensionRegistry.builtInExtensions()) {
        self.extensions = extensions
    }

    public mutating func register(_ ext: any StudioExtension) {
        extensions.removeAll { $0.metadata.id == ext.metadata.id }
        extensions.append(ext)
    }

    public static func builtInExtensions() -> [any StudioExtension] {
        [
            ImageSpecVerificationExtension(),
            PoseControlExtension(),
            LayoutStudioExtension()
        ]
    }
}
