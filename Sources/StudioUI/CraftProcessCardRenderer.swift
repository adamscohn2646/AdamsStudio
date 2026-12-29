import AppKit
import Foundation
import StudioCore
import StudioExtensions

/// Renders a crisp, gallery-grade editorial PNG Process Card (`1800 px` wide) showcasing
/// the final artwork, visual evolution filmstrip, honest effort statistics, session timeline,
/// and per-element Design Elements breakdown.
public enum CraftProcessCardRenderer {
    public struct MilestoneFrame: Sendable {
        public let label: String
        public let badge: String
        public let isEdit: Bool
        public let isFinal: Bool
        public let imageURL: URL

        public init(label: String, badge: String, isEdit: Bool, isFinal: Bool, imageURL: URL) {
            self.label = label
            self.badge = badge
            self.isEdit = isEdit
            self.isFinal = isFinal
            self.imageURL = imageURL
        }
    }

    /// Renders the complete Craft & Provenance Process Card to lossless PNG bytes.
    public static func renderPNG(
        summary: ProjectCraftSummary,
        analysis: CraftAnalysisDocument,
        heroImageURL: URL?,
        heroCode: String,
        milestones: [MilestoneFrame]
    ) -> Data? {
        let width: CGFloat = 1800
        let margin: CGFloat = 64
        let contentW = width - margin * 2

        let hasArtistNote = !analysis.artistNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let headerH: CGFloat = hasArtistNote ? 154 : 122
        let heroSectionH: CGFloat = 580
        let evolutionH: CGFloat = milestones.isEmpty ? 0 : 300
        let elementRowH: CGFloat = 64
        let visibleElements = Array(analysis.elements.prefix(16))
        let elementsSectionH: CGFloat = visibleElements.isEmpty
            ? 0
            : (116 + CGFloat(visibleElements.count) * elementRowH + 20)
        let footerH: CGFloat = 76
        let sectionGap: CGFloat = 40

        var totalH = margin + headerH + sectionGap + heroSectionH
        if evolutionH > 0 { totalH += sectionGap + evolutionH }
        if elementsSectionH > 0 { totalH += sectionGap + elementsSectionH }
        totalH += sectionGap + footerH + 24

        let intW = Int(width)
        let intH = Int(ceil(totalH))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: intW,
            pixelsHigh: intH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: intW * 4,
            bitsPerPixel: 32
        ) else {
            return nil
        }

        // Use a flipped graphics context (top-left origin) so typography, rects, and images align 1-to-1.
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let flippedCtx = NSGraphicsContext(cgContext: nsCtx.cgContext, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flippedCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = flippedCtx.cgContext
        cg.translateBy(x: 0, y: CGFloat(intH))
        cg.scaleBy(x: 1, y: -1)

        // Palette
        let bg = NSColor(srgbRed: 0.067, green: 0.071, blue: 0.086, alpha: 1.0)
        let surface = NSColor(srgbRed: 0.102, green: 0.110, blue: 0.137, alpha: 1.0)
        let border = NSColor(srgbRed: 0.184, green: 0.200, blue: 0.255, alpha: 1.0)
        let inkPrimary = NSColor(srgbRed: 0.955, green: 0.960, blue: 0.975, alpha: 1.0)
        let inkSecondary = NSColor(srgbRed: 0.610, green: 0.640, blue: 0.715, alpha: 1.0)
        let accentGold = NSColor(srgbRed: 0.930, green: 0.730, blue: 0.310, alpha: 1.0)
        let accentViolet = NSColor(srgbRed: 0.620, green: 0.440, blue: 0.980, alpha: 1.0)
        let accentTeal = NSColor(srgbRed: 0.250, green: 0.780, blue: 0.740, alpha: 1.0)

        bg.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: CGFloat(intH))).fill()

        var cursorY = margin

        // MARK: 1. Header Band
        drawText(
            "ATELIER  ·  CREATIVE PROVENANCE & PROCESS SHEET",
            in: NSRect(x: margin, y: cursorY, width: contentW * 0.7, height: 24),
            font: .systemFont(ofSize: 15, weight: .bold),
            color: accentGold,
            kern: 2.0
        )

        drawText(
            summary.projectName,
            in: NSRect(x: margin, y: cursorY + 28, width: contentW * 0.72, height: 58),
            font: .systemFont(ofSize: 46, weight: .bold),
            color: inkPrimary
        )

        if hasArtistNote {
            drawText(
                analysis.artistNote.trimmingCharacters(in: .whitespacesAndNewlines),
                in: NSRect(x: margin, y: cursorY + 90, width: contentW * 0.78, height: 48),
                font: .systemFont(ofSize: 19, weight: .regular),
                color: inkSecondary
            )
        }

        // Right-aligned date range & iteration count
        let dateString = formatDateRange(start: summary.firstActivityDate, end: summary.lastActivityDate)
        drawText(
            dateString,
            in: NSRect(x: margin + contentW * 0.68, y: cursorY + 34, width: contentW * 0.32, height: 28),
            font: .monospacedDigitSystemFont(ofSize: 17, weight: .medium),
            color: inkSecondary,
            alignment: .right
        )
        drawText(
            "\(summary.totalGenerations) recorded iterations",
            in: NSRect(x: margin + contentW * 0.68, y: cursorY + 62, width: contentW * 0.32, height: 24),
            font: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            color: accentViolet,
            alignment: .right
        )

        // Subtle divider below header
        border.setFill()
        NSBezierPath(rect: NSRect(x: margin, y: cursorY + headerH - 2, width: contentW, height: 1.5)).fill()
        cursorY += headerH + sectionGap

        // MARK: 2. Hero Artwork + 6 Effort Tiles + Session Activity Bar
        let heroSize: CGFloat = heroSectionH
        let heroRect = NSRect(x: margin, y: cursorY, width: heroSize, height: heroSize)
        drawRoundedBox(heroRect, radius: 16, fill: surface, stroke: border, lineWidth: 2)

        if let heroURL = heroImageURL, let heroNS = NSImage(contentsOf: heroURL) {
            drawAspectFillImage(heroNS, in: heroRect.insetBy(dx: 6, dy: 6), cornerRadius: 12)
        } else {
            drawText(
                "No Artwork",
                in: NSRect(x: heroRect.minX, y: heroRect.midY - 14, width: heroRect.width, height: 28),
                font: .systemFont(ofSize: 20, weight: .medium),
                color: inkSecondary,
                alignment: .center
            )
        }

        // Subtle FINAL badge in top-left of hero
        let badgeRect = NSRect(x: heroRect.minX + 18, y: heroRect.minY + 18, width: 164, height: 32)
        drawRoundedBox(badgeRect, radius: 16, fill: NSColor.black.withAlphaComponent(0.72), stroke: accentGold.withAlphaComponent(0.6), lineWidth: 1.2)
        drawText(
            "FINAL · \(heroCode)",
            in: NSRect(x: badgeRect.minX, y: badgeRect.minY + 6, width: badgeRect.width, height: 20),
            font: .monospacedSystemFont(ofSize: 13, weight: .bold),
            color: inkPrimary,
            alignment: .center
        )

        // Right side: 6 Metric Tiles (3 cols x 2 rows) + Session & Model Card
        let rightX = margin + heroSize + 34
        let rightW = contentW - heroSize - 34
        let tileGap: CGFloat = 18
        let tileW = (rightW - tileGap * 2) / 3.0
        let tileH: CGFloat = 176

        let metrics: [(kicker: String, value: String, sub: String, accent: NSColor)] = [
            (
                "TOTAL GENERATIONS",
                formatInt(summary.totalGenerations),
                "\(summary.baseCompositions) base · \(summary.editPasses) edits",
                accentGold
            ),
            (
                "SURGICAL EDITS",
                formatInt(summary.editPasses),
                "\(summary.maskedEditPasses) masked local passes",
                accentViolet
            ),
            (
                "WORDS AUTHORED",
                formatInt(summary.netWordsAuthored),
                "\(summary.uniquePrompts) revisions · \(summary.peakPromptWords)w peak",
                accentTeal
            ),
            (
                "ACTIVE STUDIO TIME",
                ProjectCraftSummary.formatDuration(summary.activeStudioSeconds),
                "\(summary.sessionCount) working \(summary.sessionCount == 1 ? "session" : "sessions")",
                NSColor(srgbRed: 0.38, green: 0.72, blue: 1.0, alpha: 1.0)
            ),
            (
                "GPU RENDER TIME",
                ProjectCraftSummary.formatDuration(summary.gpuRenderSeconds),
                "Local Apple Silicon compute",
                NSColor(srgbRed: 0.96, green: 0.56, blue: 0.36, alpha: 1.0)
            ),
            (
                "CALENDAR SPAN",
                ProjectCraftSummary.formatDuration(summary.calendarSpanSeconds),
                summary.curatedCount > 0 ? "\(summary.curatedCount) curated · \(summary.favoriteCount) fav" : "First to final pass",
                NSColor(srgbRed: 0.62, green: 0.85, blue: 0.45, alpha: 1.0)
            )
        ]

        for (idx, m) in metrics.enumerated() {
            let col = CGFloat(idx % 3)
            let row = CGFloat(idx / 3)
            let rect = NSRect(
                x: rightX + col * (tileW + tileGap),
                y: cursorY + row * (tileH + tileGap),
                width: tileW,
                height: tileH
            )
            drawRoundedBox(rect, radius: 14, fill: surface, stroke: border, lineWidth: 1.5)

            // Top color accent strip
            m.accent.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 20, y: rect.minY + 18, width: 36, height: 4), xRadius: 2, yRadius: 2).fill()

            drawText(
                m.kicker,
                in: NSRect(x: rect.minX + 20, y: rect.minY + 32, width: rect.width - 40, height: 20),
                font: .systemFont(ofSize: 12.5, weight: .bold),
                color: inkSecondary,
                kern: 1.2
            )
            drawText(
                m.value,
                in: NSRect(x: rect.minX + 20, y: rect.minY + 58, width: rect.width - 40, height: 60),
                font: .monospacedDigitSystemFont(ofSize: 46, weight: .bold),
                color: inkPrimary
            )
            drawText(
                m.sub,
                in: NSRect(x: rect.minX + 20, y: rect.minY + 128, width: rect.width - 40, height: 24),
                font: .systemFont(ofSize: 15, weight: .medium),
                color: inkSecondary
            )
        }

        // Bottom card under the 6 tiles: Production Mix & Models
        let mixY = cursorY + (tileH + tileGap) * 2
        let mixH = heroSize - (tileH + tileGap) * 2
        let mixRect = NSRect(x: rightX, y: mixY, width: rightW, height: mixH)
        drawRoundedBox(mixRect, radius: 14, fill: surface, stroke: border, lineWidth: 1.5)

        drawText(
            "PRODUCTION PHASE MIX & MODELS",
            in: NSRect(x: mixRect.minX + 22, y: mixRect.minY + 18, width: mixRect.width - 44, height: 20),
            font: .systemFont(ofSize: 12.5, weight: .bold),
            color: inkSecondary,
            kern: 1.2
        )

        // Stacked phase bar (Base Composition vs Surgical Editing)
        let barRect = NSRect(x: mixRect.minX + 22, y: mixRect.minY + 48, width: mixRect.width - 44, height: 24)
        drawRoundedBox(barRect, radius: 8, fill: bg, stroke: border, lineWidth: 1)
        let total = max(1, summary.totalGenerations)
        let baseFrac = CGFloat(summary.baseCompositions) / CGFloat(total)
        let baseW = barRect.width * baseFrac
        if baseW > 2 {
            accentTeal.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX, y: barRect.minY, width: baseW, height: barRect.height), xRadius: 7, yRadius: 7).fill()
        }
        let editW = barRect.width - baseW
        if editW > 2 {
            accentViolet.withAlphaComponent(0.90).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX + baseW, y: barRect.minY, width: editW, height: barRect.height), xRadius: 7, yRadius: 7).fill()
        }

        // Legend with colored phase dots + Model breakdown line
        let basePct = Int((baseFrac * 100).rounded())
        let editPct = 100 - basePct
        accentTeal.setFill()
        NSBezierPath(ovalIn: NSRect(x: mixRect.minX + 22, y: mixRect.minY + 89, width: 10, height: 10)).fill()
        drawText(
            "Base Composition (\(basePct)%)",
            in: NSRect(x: mixRect.minX + 38, y: mixRect.minY + 84, width: 240, height: 22),
            font: .systemFont(ofSize: 14.5, weight: .semibold),
            color: inkPrimary
        )
        accentViolet.setFill()
        NSBezierPath(ovalIn: NSRect(x: mixRect.minX + 286, y: mixRect.minY + 89, width: 10, height: 10)).fill()
        drawText(
            "Surgical Refinement (\(editPct)%)",
            in: NSRect(x: mixRect.minX + 302, y: mixRect.minY + 84, width: 260, height: 22),
            font: .systemFont(ofSize: 14.5, weight: .semibold),
            color: inkPrimary
        )

        let modelsLine = summary.models.prefix(4).map { "\($0.modelName) (\($0.runCount) runs · \(ProjectCraftSummary.formatDuration($0.gpuSeconds)))" }.joined(separator: "   ·   ")
        drawText(
            modelsLine.isEmpty ? "Local Standalone Engine" : modelsLine,
            in: NSRect(x: mixRect.minX + 22, y: mixRect.minY + 114, width: mixRect.width - 44, height: 48),
            font: .systemFont(ofSize: 14, weight: .regular),
            color: inkSecondary
        )

        cursorY += heroSectionH

        // MARK: 3. Creative Evolution Filmstrip
        if !milestones.isEmpty {
            cursorY += sectionGap
            let evoRect = NSRect(x: margin, y: cursorY, width: contentW, height: evolutionH)
            drawRoundedBox(evoRect, radius: 16, fill: surface, stroke: border, lineWidth: 1.5)

            drawText(
                "CREATIVE EVOLUTION  ·  FIRST PASS TO FINAL ARTWORK",
                in: NSRect(x: evoRect.minX + 24, y: evoRect.minY + 18, width: contentW - 48, height: 22),
                font: .systemFont(ofSize: 13.5, weight: .bold),
                color: accentGold,
                kern: 1.4
            )

            let count = milestones.count
            let arrowSpace: CGFloat = 28
            let innerPad: CGFloat = 24
            let usableW = evoRect.width - innerPad * 2 - arrowSpace * CGFloat(max(0, count - 1))
            let thumbW = min(244, usableW / CGFloat(max(1, count)))
            let thumbH: CGFloat = 196
            let totalRowW = thumbW * CGFloat(count) + arrowSpace * CGFloat(max(0, count - 1))
            let startX = evoRect.minX + (evoRect.width - totalRowW) * 0.5
            let thumbY = evoRect.minY + 52

            for (idx, frame) in milestones.enumerated() {
                let tx = startX + CGFloat(idx) * (thumbW + arrowSpace)
                let frameRect = NSRect(x: tx, y: thumbY, width: thumbW, height: thumbH)
                let frameBorder = frame.isFinal ? accentGold : border
                drawRoundedBox(frameRect, radius: 10, fill: bg, stroke: frameBorder, lineWidth: frame.isFinal ? 2.2 : 1.2)
                if let img = NSImage(contentsOf: frame.imageURL) {
                    drawAspectFillImage(img, in: frameRect.insetBy(dx: 3, dy: 3), cornerRadius: 8)
                }

                // Caption under each thumbnail
                let capColor = frame.isFinal ? accentGold : (frame.isEdit ? accentViolet : inkSecondary)
                drawText(
                    "\(frame.label)  ·  \(frame.badge)",
                    in: NSRect(x: tx, y: thumbY + thumbH + 10, width: thumbW, height: 22),
                    font: .monospacedDigitSystemFont(ofSize: 13.5, weight: frame.isFinal ? .bold : .semibold),
                    color: capColor,
                    alignment: .center
                )

                // Connecting arrow to next frame
                if idx < count - 1 {
                    drawText(
                        "→",
                        in: NSRect(x: tx + thumbW, y: thumbY + thumbH * 0.5 - 14, width: arrowSpace, height: 28),
                        font: .systemFont(ofSize: 20, weight: .bold),
                        color: inkSecondary.withAlphaComponent(0.75),
                        alignment: .center
                    )
                }
            }

            cursorY += evolutionH
        }

        // MARK: 4. Design Elements Breakdown
        if !visibleElements.isEmpty {
            cursorY += sectionGap
            let elRect = NSRect(x: margin, y: cursorY, width: contentW, height: elementsSectionH)
            drawRoundedBox(elRect, radius: 16, fill: surface, stroke: border, lineWidth: 1.5)

            drawText(
                "DESIGN ELEMENTS BREAKDOWN  ·  \(analysis.elements.count) CRAFTED COMPONENTS",
                in: NSRect(x: elRect.minX + 24, y: elRect.minY + 20, width: contentW * 0.65, height: 22),
                font: .systemFont(ofSize: 13.5, weight: .bold),
                color: accentGold,
                kern: 1.4
            )

            // Category rollup chips on right of header
            let catRollup = buildCategoryRollupString(elements: analysis.elements)
            drawText(
                catRollup,
                in: NSRect(x: elRect.minX + 24, y: elRect.minY + 48, width: contentW - 48, height: 24),
                font: .systemFont(ofSize: 15, weight: .medium),
                color: inkSecondary
            )

            // Column headers
            let headerY = elRect.minY + 82
            drawText("CATEGORY", in: NSRect(x: elRect.minX + 24, y: headerY, width: 170, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: inkSecondary, kern: 1.0)
            drawText("DESIGN ELEMENT", in: NSRect(x: elRect.minX + 210, y: headerY, width: 520, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: inkSecondary, kern: 1.0)
            drawText("RELATIVE EFFORT", in: NSRect(x: elRect.minX + 750, y: headerY, width: 420, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: inkSecondary, kern: 1.0)
            drawText("WORDS / REVISIONS / EDITS", in: NSRect(x: elRect.minX + 1190, y: headerY, width: 458, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: inkSecondary, alignment: .right, kern: 1.0)

            border.setFill()
            NSBezierPath(rect: NSRect(x: elRect.minX + 24, y: headerY + 24, width: elRect.width - 48, height: 1)).fill()

            let maxScore = max(1, visibleElements.map { $0.wordsAuthored + $0.editPasses * 25 }.max() ?? 1)
            var rowY = elRect.minY + 114

            for (idx, el) in visibleElements.enumerated() {
                if idx % 2 == 1 {
                    bg.withAlphaComponent(0.45).setFill()
                    NSBezierPath(roundedRect: NSRect(x: elRect.minX + 14, y: rowY, width: elRect.width - 28, height: elementRowH - 4), xRadius: 8, yRadius: 8).fill()
                }

                let catColor = color(for: el.category)
                let pillRect = NSRect(x: elRect.minX + 24, y: rowY + 16, width: 162, height: 28)
                drawRoundedBox(pillRect, radius: 14, fill: catColor.withAlphaComponent(0.18), stroke: catColor.withAlphaComponent(0.55), lineWidth: 1.1)
                drawText(
                    el.category.rawValue,
                    in: NSRect(x: pillRect.minX + 8, y: pillRect.minY + 5, width: pillRect.width - 16, height: 18),
                    font: .systemFont(ofSize: 12.5, weight: .semibold),
                    color: catColor,
                    alignment: .center
                )

                drawText(
                    el.name,
                    in: NSRect(x: elRect.minX + 210, y: rowY + 9, width: 520, height: 24),
                    font: .systemFont(ofSize: 17, weight: .semibold),
                    color: inkPrimary
                )
                if !el.summary.isEmpty {
                    drawText(
                        el.summary,
                        in: NSRect(x: elRect.minX + 210, y: rowY + 34, width: 520, height: 20),
                        font: .systemFont(ofSize: 13, weight: .regular),
                        color: inkSecondary
                    )
                }

                // Effort bar
                let score = el.wordsAuthored + el.editPasses * 25
                let frac = max(0.04, CGFloat(score) / CGFloat(maxScore))
                let trackRect = NSRect(x: elRect.minX + 750, y: rowY + 24, width: 420, height: 14)
                drawRoundedBox(trackRect, radius: 7, fill: bg, stroke: border.withAlphaComponent(0.7), lineWidth: 1)
                catColor.withAlphaComponent(0.88).setFill()
                NSBezierPath(roundedRect: NSRect(x: trackRect.minX, y: trackRect.minY, width: trackRect.width * frac, height: trackRect.height), xRadius: 7, yRadius: 7).fill()

                // Right-aligned tabular stats
                let statsText = "\(formatInt(el.wordsAuthored)) words  ·  \(el.promptRevisions) rev  ·  \(el.editPasses) \(el.editPasses == 1 ? "edit" : "edits")"
                drawText(
                    statsText,
                    in: NSRect(x: elRect.minX + 1190, y: rowY + 20, width: 458, height: 24),
                    font: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
                    color: inkPrimary,
                    alignment: .right
                )

                rowY += elementRowH
            }

            cursorY += elementsSectionH
        }

        // MARK: 5. Footer
        cursorY += sectionGap
        border.setFill()
        NSBezierPath(rect: NSRect(x: margin, y: cursorY, width: contentW, height: 1)).fill()

        drawText(
            "Verified from Adam's Studio's immutable generation ledger · Word counts computed by revision diff (seed re-rolls excluded)",
            in: NSRect(x: margin, y: cursorY + 18, width: contentW * 0.74, height: 22),
            font: .systemFont(ofSize: 13.5, weight: .regular),
            color: inkSecondary
        )
        drawText(
            "Adam's Studio · Local Provenance",
            in: NSRect(x: margin + contentW * 0.74, y: cursorY + 18, width: contentW * 0.26, height: 22),
            font: .systemFont(ofSize: 13.5, weight: .semibold),
            color: accentGold.withAlphaComponent(0.85),
            alignment: .right
        )

        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Drawing Helpers

    private static func drawRoundedBox(
        _ rect: NSRect,
        radius: CGFloat,
        fill: NSColor,
        stroke: NSColor,
        lineWidth: CGFloat
    ) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = lineWidth
        path.stroke()
    }

    private static func drawAspectFillImage(_ image: NSImage, in rect: NSRect, cornerRadius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()

        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let scale = max(rect.width / imgSize.width, rect.height / imgSize.height)
        let drawW = imgSize.width * scale
        let drawH = imgSize.height * scale
        let drawRect = NSRect(
            x: rect.midX - drawW * 0.5,
            y: rect.midY - drawH * 0.5,
            width: drawW,
            height: drawH
        )
        image.draw(
            in: drawRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
    }

    private static func drawText(
        _ string: String,
        in rect: NSRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        kern: CGFloat = 0
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if kern != 0 { attrs[.kern] = kern }
        NSAttributedString(string: string, attributes: attrs).draw(in: rect)
    }

    private static func formatInt(_ value: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func formatDateRange(start: Date?, end: Date?) -> String {
        guard let s = start else { return "" }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        let sStr = df.string(from: s)
        guard let e = end else { return sStr }
        let eStr = df.string(from: e)
        return sStr == eStr ? sStr : "\(sStr) – \(eStr)"
    }

    private static func buildCategoryRollupString(elements: [DesignElementCraftEntry]) -> String {
        var counts: [DesignElementCategory: Int] = [:]
        for el in elements { counts[el.category, default: 0] += 1 }
        return DesignElementCategory.allCases.compactMap { cat in
            guard let n = counts[cat], n > 0 else { return nil }
            return cat.countLabel(n)
        }.joined(separator: "  ·  ")
    }

    public static func color(for category: DesignElementCategory) -> NSColor {
        switch category {
        case .character: return NSColor(srgbRed: 0.35, green: 0.72, blue: 1.00, alpha: 1.0)
        case .costume: return NSColor(srgbRed: 0.70, green: 0.48, blue: 0.98, alpha: 1.0)
        case .robot: return NSColor(srgbRed: 0.24, green: 0.82, blue: 0.75, alpha: 1.0)
        case .weapon: return NSColor(srgbRed: 0.96, green: 0.46, blue: 0.42, alpha: 1.0)
        case .prop: return NSColor(srgbRed: 0.95, green: 0.74, blue: 0.30, alpha: 1.0)
        case .background: return NSColor(srgbRed: 0.56, green: 0.84, blue: 0.45, alpha: 1.0)
        case .lightingStyle: return NSColor(srgbRed: 0.98, green: 0.62, blue: 0.34, alpha: 1.0)
        case .other: return NSColor(srgbRed: 0.66, green: 0.70, blue: 0.78, alpha: 1.0)
        }
    }
}
