import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import StudioEngine
import UniformTypeIdentifiers

public struct LayoutTemplate: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let document: LayoutDocument

    public init(id: String, name: String, summary: String, document: LayoutDocument) {
        self.id = id
        self.name = name
        self.summary = summary
        self.document = document
    }
}

public struct PerspectivePreset: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let vanishingPoints: [VanishingPoint]

    public init(id: String, name: String, vanishingPoints: [VanishingPoint]) {
        self.id = id
        self.name = name
        self.vanishingPoints = vanishingPoints
    }
}

/// Spatial composition grid compiler for Krea 2 (Qwen3-VL-4B text encoder) plus
/// feathered multi-region image composite renderer for exact quadrant placement.
public enum LayoutEngine {

    public static let perspectivePresets: [PerspectivePreset] = [
        PerspectivePreset(id: "none", name: "None (Default)", vanishingPoints: []),
        PerspectivePreset(
            id: "1pt-center",
            name: "1-Point Eye-Level Center",
            vanishingPoints: [VanishingPoint(label: "VP1", x: 0.50, y: 0.48)]
        ),
        PerspectivePreset(
            id: "1pt-high-right",
            name: "1-Point Dynamic Upper-Right",
            vanishingPoints: [VanishingPoint(label: "VP1", x: 0.78, y: 0.28)]
        ),
        PerspectivePreset(
            id: "2pt-horizon",
            name: "2-Point Wide Horizon",
            vanishingPoints: [
                VanishingPoint(label: "VP1", x: 0.08, y: 0.52),
                VanishingPoint(label: "VP2", x: 0.92, y: 0.52)
            ]
        ),
        PerspectivePreset(
            id: "2pt-dutch",
            name: "2-Point Action Dutch Tilt",
            vanishingPoints: [
                VanishingPoint(label: "VP1", x: 0.08, y: 0.66),
                VanishingPoint(label: "VP2", x: 0.92, y: 0.34)
            ]
        ),
        PerspectivePreset(
            id: "3pt-worms-eye",
            name: "3-Point Towering (Worm's-Eye)",
            vanishingPoints: [
                VanishingPoint(label: "VP1", x: 0.06, y: 0.80),
                VanishingPoint(label: "VP2", x: 0.94, y: 0.80),
                VanishingPoint(label: "VP3", x: 0.50, y: 0.06)
            ]
        ),
        PerspectivePreset(
            id: "3pt-birds-eye",
            name: "3-Point Plunging (Bird's-Eye)",
            vanishingPoints: [
                VanishingPoint(label: "VP1", x: 0.06, y: 0.20),
                VanishingPoint(label: "VP2", x: 0.94, y: 0.20),
                VanishingPoint(label: "VP3", x: 0.50, y: 0.94)
            ]
        )
    ]

    /// Identifies the two horizon vanishing points (and optional 3rd vertical zenith/nadir VP)
    /// so both the UI horizon line and the Krea perspective prompt stay mathematically consistent.
    public static func horizonPairAndVertical(
        from points: [VanishingPoint]
    ) -> (horizon: (VanishingPoint, VanishingPoint)?, vertical: VanishingPoint?) {
        let clamped = Array(points.prefix(3))
        if clamped.count == 2 {
            let sorted = clamped.sorted { $0.x < $1.x }
            return ((sorted[0], sorted[1]), nil)
        }
        if clamped.count == 3 {
            // Pair with smallest |dy| forms the horizon line; remaining point is the 3rd vertical VP.
            let pairs: [(Int, Int, Int)] = [(0, 1, 2), (0, 2, 1), (1, 2, 0)]
            let best = pairs.min { a, b in
                abs(clamped[a.0].y - clamped[a.1].y) < abs(clamped[b.0].y - clamped[b.1].y)
            }!
            let hPair = [clamped[best.0], clamped[best.1]].sorted { $0.x < $1.x }
            return ((hPair[0], hPair[1]), clamped[best.2])
        }
        return (nil, nil)
    }

    /// Translates 0, 1, 2, or 3 placed vanishing points into Krea-idiomatic linear perspective,
    /// horizon height, lens foreshortening, and Dutch-tilt language. Returns `nil` when 0 VPs are set.
    public static func compilePerspectivePhrase(from points: [VanishingPoint]) -> String? {
        let vps = Array(points.prefix(3))
        guard !vps.isEmpty else { return nil }

        func horizonHeightPhrase(_ y: Double) -> String {
            switch y {
            case ..<0.28:
                return "a high horizon line near the top third (steep high-angle perspective looking down)"
            case 0.28..<0.43:
                return "an elevated horizon line above center (looking slightly downward)"
            case 0.43...0.57:
                return "an eye-level horizon line across the middle of the frame"
            case 0.57...0.72:
                return "a low horizon line below center (heroic upward camera angle)"
            default:
                return "a very low horizon line near the bottom edge (dramatic low-angle perspective looking sharply upward)"
            }
        }

        func pointLocationPhrase(_ p: VanishingPoint) -> String {
            let v = p.y < 0.36 ? "upper" : (p.y > 0.64 ? "lower" : "middle")
            let h = p.x < 0.36 ? "left" : (p.x > 0.64 ? "right" : "center")
            if v == "middle" && h == "center" { return "at the center of the frame" }
            if h == "center" { return "near the \(v)-center of the frame" }
            if v == "middle" { return "along the \(h) edge of the horizon" }
            return "in the \(v)-\(h) region"
        }

        if vps.count == 1 {
            let vp = vps[0]
            return "Strong one-point linear perspective with \(horizonHeightPhrase(vp.y)), all receding structural lines, architecture, and motion trails converging sharply toward a single vanishing point \(pointLocationPhrase(vp))."
        }

        let decomposed = horizonPairAndVertical(from: vps)
        guard let (left, right) = decomposed.horizon else { return nil }
        let midY = (left.y + right.y) * 0.5
        let dx = max(0.05, right.x - left.x)
        let dy = right.y - left.y
        let tiltDeg = atan2(dy, dx) * 180.0 / .pi

        let tiltClause: String
        if abs(tiltDeg) >= 7.0 {
            let dir = tiltDeg > 0 ? "clockwise" : "counter-clockwise"
            tiltClause = " with a dynamic Dutch-angle canted horizon tilted roughly \(Int(abs(tiltDeg).rounded())) degrees \(dir)"
        } else {
            tiltClause = ""
        }

        let spreadClause = dx < 0.48
            ? "tight wide-angle foreshortening and steep diagonal convergence"
            : "sweeping wide-angle convergence toward opposing left and right vanishing points"

        if let third = decomposed.vertical {
            let verticalIsAbove = third.y < midY
            if verticalIsAbove {
                return "Dramatic three-point worm's-eye perspective with \(horizonHeightPhrase(midY))\(tiltClause), \(spreadClause), and vertical edges tapering steeply inward toward an overhead zenith vanishing point \(pointLocationPhrase(third)) so structures tower massively above the viewer."
            } else {
                return "Dramatic three-point bird's-eye perspective with \(horizonHeightPhrase(midY))\(tiltClause), \(spreadClause), and vertical structures plunging and tapering steeply downward toward a deep nadir vanishing point \(pointLocationPhrase(third))."
            }
        }

        return "Crisp two-point linear perspective with \(horizonHeightPhrase(midY))\(tiltClause), featuring \(spreadClause)."
    }

    public static let templates: [LayoutTemplate] = [
        LayoutTemplate(
            id: "lower-left-hero-wide-battle",
            name: "Lower-Left Hero + Right Extension + Upper Space",
            summary: "Hero focal composition in lower-left, sweeping structural extension across lower-right, chaotic distant action & generous empty space above.",
            document: LayoutDocument(
                name: "Lower-Left Hero + Upper Space",
                gridMode: .quadrants2x2,
                cameraFraming: "pulled-back wide establishing composition with vast cosmic scale and generous open negative space",
                globalStyleParagraph: "Science fiction oils on masonite, visible brushstrokes, warm underpainting, layered impasto glazing, dramatic rim lighting and explosive reflections.",
                regions: [
                    LayoutRegion(
                        label: "Focal Subject (Lower-Left)",
                        paragraphText: "A clear glass turret bubble containing the gunner in her mechanical chair, tightly framed and leaning into the controls with intense focus.",
                        x: 0.02, y: 0.50, width: 0.44, height: 0.48,
                        depth: .foreground,
                        direction: .none,
                        colorIndex: 0
                    ),
                    LayoutRegion(
                        label: "Extended Structure (Lower-Right)",
                        paragraphText: "Massive double-barreled metal laser cannons projecting out from the turret housing, firing brilliant glowing laser beams across the lower right.",
                        x: 0.46, y: 0.54, width: 0.52, height: 0.42,
                        depth: .foreground,
                        direction: .extendingRight,
                        colorIndex: 1
                    ),
                    LayoutRegion(
                        label: "Distant Action (Upper Half)",
                        paragraphText: "A chaotic distant space battle with tiny streaking starfighters, scattered glowing laser fire, and drifting fiery plumes far in the distance.",
                        x: 0.04, y: 0.04, width: 0.54, height: 0.40,
                        depth: .background,
                        direction: .recedingIntoDepth,
                        colorIndex: 2
                    ),
                    LayoutRegion(
                        label: "Open Empty Space",
                        paragraphText: "Vast uncluttered deep-indigo starfield and dark cosmic void providing quiet breathing room and stark visual contrast against the glowing action below.",
                        x: 0.54, y: 0.02, width: 0.44, height: 0.46,
                        depth: .negativeSpace,
                        direction: .none,
                        colorIndex: 3
                    )
                ]
            )
        ),
        LayoutTemplate(
            id: "thirds-hero-negative-space",
            name: "Rule-of-Thirds Hero + Open Negative Space",
            summary: "Subject anchored on the left third with generous uncluttered negative space on the right.",
            document: LayoutDocument(
                name: "Thirds Hero + Negative Space",
                gridMode: .thirds3x3,
                cameraFraming: "wide asymmetric rule-of-thirds composition with strong visual balance and generous open negative space",
                globalStyleParagraph: "Hand-painted oil illustration on textured board, warm directional lighting, rich atmospheric depth.",
                regions: [
                    LayoutRegion(
                        label: "Primary Subject",
                        paragraphText: "The focal character positioned cleanly along the left third, strongly lit with crisp detail.",
                        x: 0.04, y: 0.22, width: 0.36, height: 0.72,
                        depth: .foreground,
                        direction: .none,
                        colorIndex: 0
                    ),
                    LayoutRegion(
                        label: "Open Negative Space",
                        paragraphText: "Expansive, uncluttered atmospheric sky and subtle distant horizon creating calm negative space across the right two-thirds.",
                        x: 0.44, y: 0.04, width: 0.54, height: 0.90,
                        depth: .negativeSpace,
                        direction: .none,
                        colorIndex: 3
                    )
                ]
            )
        )
    ]

    /// Splits an existing multi-paragraph draft prompt into a editable `LayoutDocument`.
    public static func importFromDraftPrompt(_ prompt: String, existingMode: LayoutGridMode = .quadrants2x2) -> LayoutDocument {
        let normalized = prompt.replacingOccurrences(of: "\r\n", with: "\n")
        let rawParagraphs = normalized
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !rawParagraphs.isEmpty else {
            return LayoutDocument(gridMode: existingMode)
        }

        var styleParagraph = ""
        var contentParagraphs = rawParagraphs

        // Detect an opening style/medium paragraph (common in the user's Krea prompts!)
        if let first = rawParagraphs.first, rawParagraphs.count > 1 {
            let lower = first.lowercased()
            let styleSignals = ["oil", "masonite", "brushstroke", "impasto", "watercolor", "acrylic", "photograph", "illustration", "35mm", "glazing", "underpainting", "digital art"]
            if styleSignals.contains(where: { lower.contains($0) }) && first.count < 320 {
                styleParagraph = first
                contentParagraphs = Array(rawParagraphs.dropFirst())
            }
        }

        // Default placement order: Lower-Left, Lower-Right, Upper-Left, Upper-Right, then Center
        let defaultZones: [LayoutSnapZone] = [.lowerLeft, .lowerRight, .upperLeft, .upperRight, .centerFocal]
        let regions: [LayoutRegion] = contentParagraphs.enumerated().map { idx, text in
            let zone = defaultZones[idx % defaultZones.count]
            let r = zone.normalizedRect
            let snippet = text.split(separator: " ").prefix(4).joined(separator: " ")
            let label = "P\(idx + 1): \(snippet)\(text.split(separator: " ").count > 4 ? "…" : "")"
            let depth: LayoutDepthPlane = (zone == .upperLeft || zone == .upperRight) ? .background : .foreground
            return LayoutRegion(
                label: label,
                paragraphText: text,
                x: r.x, y: r.y, width: r.w, height: r.h,
                depth: depth,
                direction: .none,
                colorIndex: idx % 6
            )
        }

        return LayoutDocument(
            name: "Imported Prompt Layout",
            gridMode: existingMode,
            cameraFraming: "pulled-back wide establishing composition with clear spatial separation across the frame",
            globalStyleParagraph: styleParagraph,
            regions: regions
        )
    }

    /// Translates normalized rectangle geometry `(x, y, width, height)` into natural spatial language
    /// that Krea 2's Qwen3-VL-4B encoder grounds reliably.
    public static func spatialLocationPhrase(for region: LayoutRegion) -> String {
        let cx = region.centerX
        let cy = region.centerY
        let w = region.width
        let h = region.height

        if w >= 0.80 && h >= 0.80 {
            return "across the entire frame"
        }
        if w >= 0.70 {
            if cy < 0.42 { return "spanning the upper half of the frame" }
            if cy > 0.58 { return "spanning the lower half of the frame" }
            return "stretching horizontally across the middle of the frame"
        }
        if h >= 0.70 {
            if cx < 0.42 { return "along the left side of the frame" }
            if cx > 0.58 { return "along the right side of the frame" }
            return "rising vertically through the center of the frame"
        }

        let vertical: String
        if cy < 0.36 {
            vertical = "upper"
        } else if cy > 0.64 {
            vertical = "lower"
        } else {
            vertical = "middle"
        }

        let horizontal: String
        if cx < 0.36 {
            horizontal = "left"
        } else if cx > 0.64 {
            horizontal = "right"
        } else {
            horizontal = "center"
        }

        if vertical == "middle" && horizontal == "center" {
            return "anchored in the center of the frame"
        }
        if horizontal == "center" {
            return "in the \(vertical)-center of the frame"
        }
        if vertical == "middle" {
            return "along the \(horizontal) side of the frame"
        }
        return "in the \(vertical)-\(horizontal) quadrant"
    }

    /// Describes the region's relative scale based on its box area fraction so Krea doesn't over-zoom the hero.
    public static func scalePhrase(for region: LayoutRegion) -> String {
        let pct = Int((region.areaFraction * 100.0).rounded())
        switch region.areaFraction {
        case ..<0.16:
            return "compactly scaled (roughly \(pct)% of the canvas)"
        case 0.16..<0.33:
            return "contained cleanly within roughly a quarter of the canvas"
        case 0.33..<0.58:
            return "occupying a broad sweep of the composition"
        default:
            return "spanning an expansive portion of the canvas"
        }
    }

    /// Compiles a Krea-2-idiomatic spatial shot-brief prompt directly from the grid layout.
    public static func compileKreaPrompt(from layout: LayoutDocument) -> String {
        let activeRegions = layout.regions.filter {
            !$0.paragraphText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeRegions.isEmpty else {
            return layout.globalStyleParagraph
        }

        // Sort deterministically first using a strict weak ordering (depth -> quantized X column -> bottom-to-top Y -> tie-breakers)
        // so both the opening composition summary and regional paragraphs are 100% permutation-independent.
        let sorted = activeRegions.sorted { a, b in
            if a.depth.sortRank != b.depth.sortRank {
                return a.depth.sortRank < b.depth.sortRank
            }
            let colA = Int((a.centerX * 6.0).rounded(.down))
            let colB = Int((b.centerX * 6.0).rounded(.down))
            if colA != colB {
                return colA < colB
            }
            if a.centerY != b.centerY {
                return a.centerY > b.centerY
            }
            if a.centerX != b.centerX {
                return a.centerX < b.centerX
            }
            if a.label != b.label {
                return a.label < b.label
            }
            return a.id.uuidString < b.id.uuidString
        }

        var paragraphs: [String] = []

        // 1. Opening Composition Blueprint (establishes pulled-back camera scale & spatial balance first!)
        let framing = layout.cameraFraming.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = layout.globalStyleParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNegativeSpace = sorted.contains { $0.depth == .negativeSpace }
        let compactHeroes = sorted.filter { $0.depth == .foreground && $0.areaFraction < 0.35 }

        var openingParts: [String] = []
        if !framing.isEmpty {
            let cap = framing.prefix(1).uppercased() + framing.dropFirst()
            openingParts.append(cap.hasSuffix(".") ? cap : cap + ".")
        }
        if let perspectivePhrase = compilePerspectivePhrase(from: layout.vanishingPoints) {
            openingParts.append(perspectivePhrase)
        }
        if !compactHeroes.isEmpty {
            let heroLocs = compactHeroes.map { spatialLocationPhrase(for: $0) }.joined(separator: " and ")
            openingParts.append("The camera is pulled far back so the primary foreground subject stays compactly grounded \(heroLocs), never filling the entire canvas.")
        }
        if hasNegativeSpace {
            let negZones = sorted
                .filter { $0.depth == .negativeSpace }
                .map { spatialLocationPhrase(for: $0) }
                .joined(separator: " and ")
            openingParts.append("Generous, uncluttered negative space remains open \(negZones) to give the scene dramatic scale and breathing room.")
        }
        if !openingParts.isEmpty {
            paragraphs.append(openingParts.joined(separator: " "))
        }

        // 2. Depth-ordered regional paragraphs (Foreground -> Midground -> Background -> Negative Space)
        for region in sorted {
            let loc = spatialLocationPhrase(for: region)
            let scale = scalePhrase(for: region)
            let body = region.paragraphText.trimmingCharacters(in: .whitespacesAndNewlines)
            let dirPhrase = region.direction.spatialPhrase.map { ", \($0)" } ?? ""

            let leadIn: String
            switch region.depth {
            case .foreground:
                leadIn = "In the sharp foreground, \(loc), \(scale)\(dirPhrase):"
            case .midground:
                leadIn = "Positioned in the midground, \(loc), \(scale)\(dirPhrase):"
            case .background:
                leadIn = "Far in the distant background, \(loc)\(dirPhrase):"
            case .negativeSpace:
                leadIn = "Open negative space \(loc), kept clean and uncluttered:"
            }
            paragraphs.append("\(leadIn) \(body)")
        }

        // 3. Global Medium, Texture & Lighting Paragraph (Krea 2's unifying final pass)
        if !style.isEmpty {
            paragraphs.append(style)
        }

        return paragraphs.joined(separator: "\n\n")
    }

    /// Converts a normalized top-left `[0, 1]` `LayoutRegion` box into MOSS-Image's official
    /// `bbox_format: "yxyx"`, `bbox_coord_space: "abs_centralized"` integer pixel array
    /// `[y_min, x_min, y_max, x_max]` where `(0, 0)` is the canvas center, +X is right, and +Y is down.
    public static func mossCentralizedYXYXBBox(
        for region: LayoutRegion,
        canvasWidth: Int,
        canvasHeight: Int
    ) -> [Int] {
        let w = Double(max(64, canvasWidth))
        let h = Double(max(64, canvasHeight))
        let halfW = w * 0.5
        let halfH = h * 0.5

        let minYBound = -Int(halfH.rounded())
        let maxYBound = Int(halfH.rounded())
        let minXBound = -Int(halfW.rounded())
        let maxXBound = Int(halfW.rounded())

        let yMin = max(minYBound, min(maxYBound, Int((region.y * h - halfH).rounded())))
        let xMin = max(minXBound, min(maxXBound, Int((region.x * w - halfW).rounded())))
        let yMax = max(yMin + 1, min(maxYBound, Int(((region.y + region.height) * h - halfH).rounded())))
        let xMax = max(xMin + 1, min(maxXBound, Int(((region.x + region.width) * w - halfW).rounded())))
        return [yMin, xMin, yMax, xMax]
    }

    /// Compiles a `LayoutDocument` directly into OpenMOSS's official MOSS-Image JSON layout prompt format
    /// (`bbox_coord_space: "abs_centralized"`, `bbox_format: "yxyx"`).
    public static func compileMOSSJSONPrompt(
        from layout: LayoutDocument,
        canvasWidth: Int,
        canvasHeight: Int
    ) -> String {
        let activeRegions = layout.regions.filter { r in
            !r.paragraphText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (r.elementKind == .text && !r.exactText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        guard !activeRegions.isEmpty else {
            return layout.globalStyleParagraph
        }

        // Deterministic ordering: background -> midground -> foreground -> text overlays on top
        let sorted = activeRegions.sorted { a, b in
            let rank: (LayoutRegion) -> Int = { r in
                if r.elementKind == .text { return 10 }
                switch r.depth {
                case .background: return 0
                case .negativeSpace: return 1
                case .midground: return 2
                case .foreground: return 3
                }
            }
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if a.y != b.y { return a.y < b.y }
            if a.x != b.x { return a.x < b.x }
            return a.id.uuidString < b.id.uuidString
        }

        // Build global summary.caption combining framing, perspective, style, and negative-space cues
        var summaryParts: [String] = []
        let framing = layout.cameraFraming.trimmingCharacters(in: .whitespacesAndNewlines)
        if !framing.isEmpty {
            let cap = framing.prefix(1).uppercased() + framing.dropFirst()
            summaryParts.append(cap.hasSuffix(".") ? cap : cap + ".")
        }
        if let perspectivePhrase = compilePerspectivePhrase(from: layout.vanishingPoints) {
            summaryParts.append(perspectivePhrase)
        }
        let negRegions = sorted.filter { $0.depth == .negativeSpace && $0.elementKind != .text }
        for neg in negRegions {
            let loc = spatialLocationPhrase(for: neg)
            let desc = neg.paragraphText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !desc.isEmpty {
                let cleaned = desc.hasSuffix(".") ? desc : desc + "."
                summaryParts.append("Open space \(loc): \(cleaned)")
            }
        }
        let style = layout.globalStyleParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
        if !style.isEmpty {
            summaryParts.append(style.hasSuffix(".") ? style : style + ".")
        }

        // Build MOSS `items` array for concrete objects & typography boxes
        let itemRegions = sorted.filter { $0.depth != .negativeSpace || $0.elementKind == .text }
        var items: [[String: Any]] = []
        for region in itemRegions {
            let bbox = mossCentralizedYXYXBBox(for: region, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
            let rawDesc = region.paragraphText.trimmingCharacters(in: .whitespacesAndNewlines)
            let dirSuffix = region.direction.spatialPhrase.map { ", \($0)" } ?? ""

            var entry: [String: Any] = [
                "label": region.elementKind.mossLabel,
                "bbox": bbox
            ]

            if region.elementKind == .text {
                let textVal = region.exactText.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedText = textVal.isEmpty ? rawDesc : textVal
                entry["text"] = resolvedText
                entry["caption"] = rawDesc.isEmpty
                    ? "Crisp legible lettering reading \"\(resolvedText)\"."
                    : (rawDesc + dirSuffix)
            } else {
                let depthPrefix: String
                switch region.depth {
                case .foreground: depthPrefix = "In the foreground: "
                case .midground: depthPrefix = "In the midground: "
                case .background: depthPrefix = "In the background: "
                case .negativeSpace: depthPrefix = ""
                }
                entry["caption"] = "\(depthPrefix)\(rawDesc)\(dirSuffix)"
            }
            items.append(entry)
        }

        let summary: [String: Any] = [
            "canvas": "single",
            "caption": summaryParts.isEmpty
                ? "Cohesive detailed illustration following the placed layout elements."
                : summaryParts.joined(separator: " ")
        ]

        let payload: [String: Any] = [
            "summary": summary,
            "items": items,
            "bbox_coord_space": "abs_centralized",
            "bbox_format": "yxyx"
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return compileKreaPrompt(from: layout)
        }
        return json
    }

    /// Uses the user's configured local LLM/VLM (text-only mode) to polish the compiled spatial layout
    /// into natural, flowing painterly Krea 2 prose while strictly preserving every quadrant placement.
    public static func polishWithLLM(
        layout: LayoutDocument,
        settings: AppSettings,
        interrogationService: InterrogationService = InterrogationService()
    ) async throws -> String {
        let structuredDraft = compileKreaPrompt(from: layout)
        let polishPrompt = """
        Rewrite the structured spatial layout prompt below into a cohesive, vivid, natural-language prompt optimized for the Krea 2 image generator (Qwen3-VL-4B encoder).

        Strict rules:
        - Preserve EVERY visual detail and EVERY quadrant/spatial placement (lower-left, lower-right, upper half, foreground, background, open negative space) accurately.
        - Keep the pulled-back wide framing and relative scale explicit so the foreground subject stays in its assigned quadrant instead of filling the whole frame.
        - Describe open/empty negative space positively (e.g. "vast uncluttered dark starfield") rather than using negative phrasing.
        - Organize into clean, readable paragraphs (Opening Composition & Framing -> Foreground -> Background & Negative Space -> Art Medium & Lighting).
        - Output ONLY the final prompt text with no preamble, no bullet points, and no markdown headings.

        Structured layout draft:
        \"\"\"
        \(structuredDraft)
        \"\"\"
        """
        return try await interrogationService.generateText(
            prompt: polishPrompt,
            settings: settings,
            maxTokens: 1200
        )
    }

    /// Renders a full `width × height` composite PNG with any region's `placedGenerationId` image
    /// placed cleanly inside its exact normalized box, with soft feathered edges blended onto a matching backdrop.
    public static func renderCompositeCanvasPNG(
        layout: LayoutDocument,
        width: Int,
        height: Int,
        imageURLForGeneration: (UUID) -> URL?
    ) -> Data? {
        guard width > 0, height > 0 else { return nil }
        let placedRegions = layout.regions.filter { $0.placedGenerationId != nil }
        guard !placedRegions.isEmpty else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)

        // Load first placed image to sample a harmonious edge backdrop color (fallback: deep space slate)
        var bgR: CGFloat = 0.06, bgG: CGFloat = 0.08, bgB: CGFloat = 0.13
        if let firstId = placedRegions.first?.placedGenerationId,
           let firstURL = imageURLForGeneration(firstId),
           let src = CGImageSourceCreateWithURL(firstURL as CFURL, nil),
           let firstImg = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let sampled = sampleBorderAverageColor(of: firstImg) {
            bgR = sampled.r
            bgG = sampled.g
            bgB = sampled.b
        }

        // Fill expanded canvas backdrop
        ctx.setFillColor(red: bgR, green: bgG, blue: bgB, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Draw each placed image into its normalized box (aspect-fill centered inside the region)
        // CoreGraphics origin is bottom-left, whereas LayoutRegion origin is top-left!
        for region in placedRegions {
            guard let genId = region.placedGenerationId,
                  let url = imageURLForGeneration(genId),
                  let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }

            let boxW = CGFloat(region.width) * w
            let boxH = CGFloat(region.height) * h
            let boxX = CGFloat(region.x) * w
            let boxY = h - (CGFloat(region.y) * h) - boxH
            let targetRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)

            // Fit image cleanly inside box preserving aspect ratio
            let imgAspect = CGFloat(img.width) / max(1, CGFloat(img.height))
            let boxAspect = boxW / max(1, boxH)
            let drawRect: CGRect
            if imgAspect > boxAspect {
                let drawW = boxW
                let drawH = boxW / imgAspect
                drawRect = CGRect(x: targetRect.minX, y: targetRect.midY - drawH / 2, width: drawW, height: drawH)
            } else {
                let drawH = boxH
                let drawW = boxH * imgAspect
                drawRect = CGRect(x: targetRect.midX - drawW / 2, y: targetRect.minY, width: drawW, height: drawH)
            }

            ctx.saveGState()
            if let feathered = applyEdgeFeather(to: img, featherFraction: 0.08) {
                ctx.draw(feathered, in: drawRect)
            } else {
                ctx.draw(img, in: drawRect)
            }
            ctx.restoreGState()
        }

        guard let outImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, outImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func sampleBorderAverageColor(of image: CGImage) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let sw = 32, sh = 32
        var buf = [UInt8](repeating: 0, count: sw * sh * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: sw, height: sh,
                bitsPerComponent: 8, bytesPerRow: sw * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            return true
        }
        guard ok else { return nil }

        var sumR: Double = 0, sumG: Double = 0, sumB: Double = 0, count: Double = 0
        for y in 0..<sh {
            for x in 0..<sw {
                if x == 0 || x == sw - 1 || y == 0 || y == sh - 1 {
                    let i = (y * sw + x) * 4
                    sumR += Double(buf[i]) / 255.0
                    sumG += Double(buf[i + 1]) / 255.0
                    sumB += Double(buf[i + 2]) / 255.0
                    count += 1
                }
            }
        }
        guard count > 0 else { return nil }
        return (CGFloat(sumR / count), CGFloat(sumG / count), CGFloat(sumB / count))
    }

    private static func applyEdgeFeather(to image: CGImage, featherFraction: CGFloat) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        let cs = CGColorSpaceCreateDeviceRGB()
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let fx = max(1.0, Double(w) * Double(featherFraction))
        let fy = max(1.0, Double(h) * Double(featherFraction))

        for y in 0..<h {
            let dy = min(Double(y), Double(h - 1 - y))
            let ay = dy < fy ? (dy / fy) : 1.0
            for x in 0..<w {
                let dx = min(Double(x), Double(w - 1 - x))
                let ax = dx < fx ? (dx / fx) : 1.0
                let factor = ax * ay
                if factor < 0.999 {
                    let i = (y * w + x) * 4
                    buf[i]     = UInt8(Double(buf[i]) * factor)
                    buf[i + 1] = UInt8(Double(buf[i + 1]) * factor)
                    buf[i + 2] = UInt8(Double(buf[i + 2]) * factor)
                    buf[i + 3] = UInt8(Double(buf[i + 3]) * factor)
                }
            }
        }

        return buf.withUnsafeMutableBytes { ptr -> CGImage? in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }
}

public struct LayoutStudioExtension: StudioExtension {
    public let metadata = StudioExtensionMetadata(
        id: "layout-studio",
        name: "Layout Studio",
        systemImage: "square.grid.2x2",
        summary: "Place prompt elements and typography on a spatial grid and compile either Krea spatial shot briefs or native MOSS-Image JSON bounding-box layouts."
    )

    public init() {}
}
