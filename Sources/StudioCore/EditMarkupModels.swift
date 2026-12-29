import Foundation

public enum EditMarkupShapeKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case rectangle = "Square / Box"
    case ellipse = "Circle / Oval"

    public var id: String { rawValue }

    public var promptNoun: String {
        switch self {
        case .rectangle: return "box"
        case .ellipse: return "circle"
        }
    }

    public var systemImage: String {
        switch self {
        case .rectangle: return "square"
        case .ellipse: return "circle"
        }
    }
}

public enum EditMarkupColor: String, Codable, CaseIterable, Sendable, Identifiable {
    case red = "red"
    case blue = "blue"
    case green = "green"
    case yellow = "yellow"

    public var id: String { rawValue }

    public var displayName: String { rawValue.capitalized }

    /// High-contrast RGB components clearly recognized by Qwen 2.1's vision encoder.
    public var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .red:    return (0.96, 0.12, 0.12)
        case .blue:   return (0.12, 0.48, 0.98)
        case .green:  return (0.10, 0.82, 0.28)
        case .yellow: return (0.98, 0.84, 0.08)
        }
    }
}

/// A non-destructive vector markup shape drawn over an image in normalized `[0, 1]` image coordinates
/// (origin top-left) so Qwen 2.1 visual-prompt edits target exact spatial regions.
public struct EditMarkupShape: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: EditMarkupShapeKind
    public var color: EditMarkupColor
    /// Normalized [0, 1] origin & size relative to the source image bounds (top-left origin).
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Stroke thickness as a fraction of `min(imageWidth, imageHeight)` (default ~0.008 -> ~8px on 1024px image).
    public var strokeWidthFraction: Double
    /// Optional user note describing the intended edit inside this shape (used for prompt clause generation).
    public var note: String

    public init(
        id: UUID = UUID(),
        kind: EditMarkupShapeKind = .rectangle,
        color: EditMarkupColor = .red,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        strokeWidthFraction: Double = 0.008,
        note: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        let cx = max(0.0, min(0.99, x))
        let cy = max(0.0, min(0.99, y))
        self.x = cx
        self.y = cy
        self.width = max(0.01, min(1.0 - cx, width))
        self.height = max(0.01, min(1.0 - cy, height))
        self.strokeWidthFraction = max(0.003, min(0.025, strokeWidthFraction))
        self.note = note
    }

    /// Natural phrase Qwen 2.1 understands (e.g., "red box", "red circle", "blue circle").
    public var qwenReferencePhrase: String {
        "\(color.rawValue) \(kind.promptNoun)"
    }
}

public enum EditApplicationMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case editWithBox = "Edit with Box"
    case lockOutside = "Lock Outside"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case Self.editWithBox.rawValue, "Edit / Transform", "Visual Markup":
            self = .editWithBox
        case Self.lockOutside.rawValue, "Replace Area", "Inpaint Mask", "Mask + Markup":
            self = .lockOutside
        default:
            self = .editWithBox
        }
    }
}

/// Per-project image editing session state persisted inside `ProjectDraftState`.
public struct ImageEditSession: Codable, Equatable, Hashable, Sendable {
    /// Original generation record ID if loaded from a generation in the active project (for Compare baseline syncing).
    public var sourceGenerationId: UUID?
    /// Clean copy of the pre-edit source image stored inside the project's `references/` directory.
    public var sourceFilename: String?
    /// Human-readable label for the source image (e.g. "img00014 · Hero").
    public var sourceLabel: String
    /// Non-destructive vector shapes drawn on top of the source image.
    public var shapes: [EditMarkupShape]
    /// Two clear Qwen 2.1 edit modes: `.editWithBox` (draws optional red outline for visual grounding) or `.lockOutside` (clean image + protective pixel-freeze mask).
    public var editMode: EditApplicationMode
    /// When true (in Lock Outside mode), inverts the mask so pixels INSIDE the shapes stay frozen and outside changes.
    public var invertMask: Bool
    /// Whether drawn shapes should be flattened into the image sent in Edit with Box mode.
    public var applyMarkupOnGenerate: Bool
    /// Optional donor reference images deliberately added INSIDE Edit Studio (never secretly carried over from Canvas).
    public var donorReferences: [ReferenceImageRef]
    /// Newest-first list of post-edit generation IDs created from this edit source.
    public var resultGenerationIds: [UUID]
    /// Currently selected post-edit generation for Before/After comparison.
    public var selectedResultGenerationId: UUID?

    public init(
        sourceGenerationId: UUID? = nil,
        sourceFilename: String? = nil,
        sourceLabel: String = "",
        shapes: [EditMarkupShape] = [],
        editMode: EditApplicationMode = .editWithBox,
        invertMask: Bool = false,
        applyMarkupOnGenerate: Bool = true,
        donorReferences: [ReferenceImageRef] = [],
        resultGenerationIds: [UUID] = [],
        selectedResultGenerationId: UUID? = nil
    ) {
        self.sourceGenerationId = sourceGenerationId
        self.sourceFilename = sourceFilename
        self.sourceLabel = sourceLabel
        self.shapes = shapes
        self.editMode = editMode
        self.invertMask = invertMask
        self.applyMarkupOnGenerate = applyMarkupOnGenerate
        self.donorReferences = donorReferences
        self.resultGenerationIds = resultGenerationIds
        self.selectedResultGenerationId = selectedResultGenerationId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sourceGenerationId = try c.decodeIfPresent(UUID.self, forKey: .sourceGenerationId)
        self.sourceFilename = try c.decodeIfPresent(String.self, forKey: .sourceFilename)
        self.sourceLabel = try c.decodeIfPresent(String.self, forKey: .sourceLabel) ?? ""
        self.shapes = try c.decodeIfPresent([EditMarkupShape].self, forKey: .shapes) ?? []
        self.editMode = try c.decodeIfPresent(EditApplicationMode.self, forKey: .editMode) ?? .editWithBox
        self.invertMask = try c.decodeIfPresent(Bool.self, forKey: .invertMask) ?? false
        self.applyMarkupOnGenerate = try c.decodeIfPresent(Bool.self, forKey: .applyMarkupOnGenerate) ?? true
        self.donorReferences = try c.decodeIfPresent([ReferenceImageRef].self, forKey: .donorReferences) ?? []
        self.resultGenerationIds = try c.decodeIfPresent([UUID].self, forKey: .resultGenerationIds) ?? []
        self.selectedResultGenerationId = try c.decodeIfPresent(UUID.self, forKey: .selectedResultGenerationId)
    }

    public var hasSource: Bool {
        sourceFilename != nil && !(sourceFilename?.isEmpty ?? true)
    }
}
