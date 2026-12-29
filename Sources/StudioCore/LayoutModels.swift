import Foundation

public enum LayoutGridMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case quadrants2x2 = "2×2 Quadrants"
    case thirds3x3 = "3×3 Rule of Thirds"

    public var id: String { rawValue }
    public var divisions: Int {
        switch self {
        case .quadrants2x2: return 2
        case .thirds3x3: return 3
        }
    }
}

public enum LayoutDepthPlane: String, Codable, CaseIterable, Sendable, Identifiable {
    case foreground = "Foreground"
    case midground = "Midground"
    case background = "Background"
    case negativeSpace = "Negative Space"

    public var id: String { rawValue }

    public var sortRank: Int {
        switch self {
        case .foreground: return 0
        case .midground: return 1
        case .background: return 2
        case .negativeSpace: return 3
        }
    }
}

public enum LayoutDirection: String, Codable, CaseIterable, Sendable, Identifiable {
    case none = "Static / Anchored"
    case extendingRight = "Extending Right →"
    case extendingLeft = "Extending Left ←"
    case extendingUpRight = "Angled Up-Right ↗"
    case extendingDownRight = "Sweeping Down-Right ↘"
    case extendingUpLeft = "Angled Up-Left ↖"
    case recedingIntoDepth = "Receding into Depth"

    public var id: String { rawValue }

    public var spatialPhrase: String? {
        switch self {
        case .none: return nil
        case .extendingRight: return "extending horizontally toward the right side of the frame"
        case .extendingLeft: return "extending horizontally toward the left side of the frame"
        case .extendingUpRight: return "angling dynamically upward and toward the upper-right"
        case .extendingDownRight: return "sweeping diagonally outward across the lower-right"
        case .extendingUpLeft: return "angling dynamically upward and toward the upper-left"
        case .recedingIntoDepth: return "receding far into the deep background distance"
        }
    }
}

public enum LayoutSnapZone: String, CaseIterable, Identifiable, Sendable {
    case upperLeft = "UL"
    case upperRight = "UR"
    case lowerLeft = "LL"
    case lowerRight = "LR"
    case upperHalf = "Top"
    case lowerHalf = "Bottom"
    case leftHalf = "Left"
    case rightHalf = "Right"
    case centerFocal = "Center"
    case fullCanvas = "Full"

    public var id: String { rawValue }

    public var normalizedRect: (x: Double, y: Double, w: Double, h: Double) {
        switch self {
        case .upperLeft:   return (0.02, 0.02, 0.46, 0.46)
        case .upperRight:  return (0.52, 0.02, 0.46, 0.46)
        case .lowerLeft:   return (0.02, 0.52, 0.46, 0.46)
        case .lowerRight:  return (0.52, 0.52, 0.46, 0.46)
        case .upperHalf:   return (0.02, 0.02, 0.96, 0.46)
        case .lowerHalf:   return (0.02, 0.52, 0.96, 0.46)
        case .leftHalf:    return (0.02, 0.02, 0.46, 0.96)
        case .rightHalf:   return (0.52, 0.02, 0.46, 0.96)
        case .centerFocal: return (0.24, 0.24, 0.52, 0.52)
        case .fullCanvas:  return (0.00, 0.00, 1.00, 1.00)
        }
    }
}

public enum LayoutPromptTarget: String, Codable, CaseIterable, Sendable, Identifiable {
    case kreaSpatialProse = "Krea Prose"
    case mossJSONLayout = "MOSS JSON"

    public var id: String { rawValue }
}

public enum LayoutRegionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case object = "Object"
    case text = "Text"

    public var id: String { rawValue }

    /// Official OpenMOSS MOSS-Image JSON `items[].label` value.
    public var mossLabel: String {
        switch self {
        case .object: return "object"
        case .text: return "text"
        }
    }
}

public struct LayoutRegion: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    public var paragraphText: String
    /// Normalized [0, 1] canvas coordinates (origin top-left).
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var depth: LayoutDepthPlane
    public var direction: LayoutDirection
    public var colorIndex: Int
    /// Optional existing generation placed physically inside this layout box for composite canvas export.
    public var placedGenerationId: UUID?
    /// Element category for native JSON layout models (e.g., MOSS-Image `"object"` vs `"text"`).
    public var elementKind: LayoutRegionKind
    /// Exact literal text to render inside this bounding box when `elementKind == .text`.
    public var exactText: String

    public init(
        id: UUID = UUID(),
        label: String,
        paragraphText: String,
        x: Double = 0.05,
        y: Double = 0.50,
        width: Double = 0.45,
        height: Double = 0.45,
        depth: LayoutDepthPlane = .foreground,
        direction: LayoutDirection = .none,
        colorIndex: Int = 0,
        placedGenerationId: UUID? = nil,
        elementKind: LayoutRegionKind = .object,
        exactText: String = ""
    ) {
        self.id = id
        self.label = label
        self.paragraphText = paragraphText
        let clampedX = max(0.0, min(0.92, x))
        let clampedY = max(0.0, min(0.92, y))
        self.x = clampedX
        self.y = clampedY
        self.width = max(0.08, min(1.0 - clampedX, width))
        self.height = max(0.08, min(1.0 - clampedY, height))
        self.depth = depth
        self.direction = direction
        self.colorIndex = max(0, colorIndex)
        self.placedGenerationId = placedGenerationId
        self.elementKind = elementKind
        self.exactText = exactText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Region"
        self.paragraphText = try c.decodeIfPresent(String.self, forKey: .paragraphText) ?? ""
        let rawX = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.05
        let rawY = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.50
        let rawW = try c.decodeIfPresent(Double.self, forKey: .width) ?? 0.45
        let rawH = try c.decodeIfPresent(Double.self, forKey: .height) ?? 0.45
        let clampedX = max(0.0, min(0.92, rawX))
        let clampedY = max(0.0, min(0.92, rawY))
        self.x = clampedX
        self.y = clampedY
        self.width = max(0.08, min(1.0 - clampedX, rawW))
        self.height = max(0.08, min(1.0 - clampedY, rawH))
        self.depth = try c.decodeIfPresent(LayoutDepthPlane.self, forKey: .depth) ?? .foreground
        self.direction = try c.decodeIfPresent(LayoutDirection.self, forKey: .direction) ?? .none
        self.colorIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0)
        self.placedGenerationId = try c.decodeIfPresent(UUID.self, forKey: .placedGenerationId)
        self.elementKind = try c.decodeIfPresent(LayoutRegionKind.self, forKey: .elementKind) ?? .object
        self.exactText = try c.decodeIfPresent(String.self, forKey: .exactText) ?? ""
    }

    public var centerX: Double { x + width * 0.5 }
    public var centerY: Double { y + height * 0.5 }
    public var areaFraction: Double { min(1.0, width * height) }

    public mutating func snap(to zone: LayoutSnapZone) {
        let r = zone.normalizedRect
        x = r.x
        y = r.y
        width = r.w
        height = r.h
    }
}

public struct VanishingPoint: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    /// Normalized canvas coordinates [0, 1] (origin top-left).
    public var x: Double
    public var y: Double

    public init(id: UUID = UUID(), label: String = "VP", x: Double, y: Double) {
        self.id = id
        self.label = label
        self.x = max(0.0, min(1.0, x))
        self.y = max(0.0, min(1.0, y))
    }
}

public struct LayoutDocument: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var gridMode: LayoutGridMode
    public var cameraFraming: String
    public var globalStyleParagraph: String
    public var regions: [LayoutRegion]
    /// Optional 0 to 3 perspective vanishing points (empty by default).
    public var vanishingPoints: [VanishingPoint]

    public init(
        id: UUID = UUID(),
        name: String = "Quadrant Composition",
        gridMode: LayoutGridMode = .quadrants2x2,
        cameraFraming: String = "pulled-back wide establishing composition with dramatic scale and generous open breathing room",
        globalStyleParagraph: String = "",
        regions: [LayoutRegion] = [],
        vanishingPoints: [VanishingPoint] = []
    ) {
        self.id = id
        self.name = name
        self.gridMode = gridMode
        self.cameraFraming = cameraFraming
        self.globalStyleParagraph = globalStyleParagraph
        self.regions = regions
        self.vanishingPoints = Array(vanishingPoints.prefix(3))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Quadrant Composition"
        self.gridMode = try c.decodeIfPresent(LayoutGridMode.self, forKey: .gridMode) ?? .quadrants2x2
        self.cameraFraming = try c.decodeIfPresent(String.self, forKey: .cameraFraming) ?? ""
        self.globalStyleParagraph = try c.decodeIfPresent(String.self, forKey: .globalStyleParagraph) ?? ""
        self.regions = try c.decodeIfPresent([LayoutRegion].self, forKey: .regions) ?? []
        self.vanishingPoints = Array((try c.decodeIfPresent([VanishingPoint].self, forKey: .vanishingPoints) ?? []).prefix(3))
    }
}
