import AppKit
import Foundation
import StudioCore
import StudioExtensions

/// On-demand renderer that composes a sweep run into a crisp, annotated dark-gallery Filmstrip PNG
/// showing each generated image in sweep order with its sweep-dependent setting label and metadata.
public enum SweepFilmstripRenderer {
    public struct Frame: Sendable {
        public let sequenceCode: String
        public let settingLabel: String
        public let detailSubtitle: String
        public let durationSeconds: Double
        public let imageURL: URL

        public init(
            sequenceCode: String,
            settingLabel: String,
            detailSubtitle: String,
            durationSeconds: Double,
            imageURL: URL
        ) {
            self.sequenceCode = sequenceCode
            self.settingLabel = settingLabel
            self.detailSubtitle = detailSubtitle
            self.durationSeconds = durationSeconds
            self.imageURL = imageURL
        }
    }

    public static func renderPNG(
        run: MatrixSweepRun,
        frames: [Frame],
        maxColumnsPerRow: Int = 6
    ) -> Data? {
        guard !frames.isEmpty else { return nil }

        let cols = max(1, min(maxColumnsPerRow, frames.count))
        let rows = Int(ceil(Double(frames.count) / Double(cols)))

        let margin: CGFloat = 36
        let tileGap: CGFloat = 18
        let tileWidth: CGFloat = cols <= 4 ? 380 : 310
        let captionHeight: CGFloat = 78
        let headerHeight: CGFloat = 104

        // Infer shared frame image aspect ratio from the first available image (clamped neatly)
        let imageAspect: CGFloat = {
            for frame in frames {
                if let img = NSImage(contentsOf: frame.imageURL), img.size.width > 0, img.size.height > 0 {
                    return max(0.5, min(2.0, img.size.width / img.size.height))
                }
            }
            return 1.0
        }()
        let imageBoxHeight = (tileWidth / imageAspect).rounded()
        let tileHeight = imageBoxHeight + captionHeight

        let contentW = CGFloat(cols) * tileWidth + CGFloat(max(0, cols - 1)) * tileGap
        let totalW = max(840, contentW + margin * 2)
        let gridH = CGFloat(rows) * tileHeight + CGFloat(max(0, rows - 1)) * tileGap
        let totalH = margin + headerHeight + 20 + gridH + margin

        let intW = Int(ceil(totalW))
        let intH = Int(ceil(totalH))
        guard intW > 0, intH > 0 else { return nil }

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
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        let flippedCtx = NSGraphicsContext(cgContext: nsCtx.cgContext, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flippedCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = flippedCtx.cgContext
        cg.translateBy(x: 0, y: CGFloat(intH))
        cg.scaleBy(x: 1, y: -1)

        // Palette matching CraftProcessCardRenderer
        let bg = NSColor(srgbRed: 0.067, green: 0.071, blue: 0.086, alpha: 1.0)
        let surface = NSColor(srgbRed: 0.102, green: 0.110, blue: 0.137, alpha: 1.0)
        let border = NSColor(srgbRed: 0.190, green: 0.208, blue: 0.265, alpha: 1.0)
        let inkPrimary = NSColor(srgbRed: 0.955, green: 0.960, blue: 0.975, alpha: 1.0)
        let inkSecondary = NSColor(srgbRed: 0.630, green: 0.660, blue: 0.735, alpha: 1.0)
        let accentGold = NSColor(srgbRed: 0.930, green: 0.730, blue: 0.310, alpha: 1.0)

        bg.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: totalW, height: totalH)).fill()

        // MARK: Header
        let headerW = totalW - margin * 2
        drawText(
            "ATELIER  ·  SWEEP FILMSTRIP  ·  \(run.sweepKindSummary.uppercased())",
            in: NSRect(x: margin, y: margin, width: headerW * 0.75, height: 18),
            font: .systemFont(ofSize: 12, weight: .bold),
            color: accentGold,
            kern: 1.4
        )
        drawText(
            run.title,
            in: NSRect(x: margin, y: margin + 22, width: headerW * 0.75, height: 34),
            font: .systemFont(ofSize: 26, weight: .bold),
            color: inkPrimary
        )
        drawText(
            run.commonSettingsSummary,
            in: NSRect(x: margin + headerW * 0.65, y: margin + 26, width: headerW * 0.35, height: 22),
            font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            color: inkSecondary,
            alignment: .right
        )

        let promptExcerpt = run.basePrompt
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        drawText(
            "Prompt: \(promptExcerpt)",
            in: NSRect(x: margin, y: margin + 62, width: headerW, height: 34),
            font: .systemFont(ofSize: 13, weight: .regular),
            color: inkSecondary,
            lineBreakMode: .byTruncatingTail
        )

        border.setFill()
        NSBezierPath(rect: NSRect(x: margin, y: margin + headerHeight, width: headerW, height: 1)).fill()

        // MARK: Filmstrip Grid
        let gridOriginY = margin + headerHeight + 20
        for (index, frame) in frames.enumerated() {
            let row = index / cols
            let col = index % cols
            let x = margin + CGFloat(col) * (tileWidth + tileGap)
            let y = gridOriginY + CGFloat(row) * (tileHeight + tileGap)

            let cardRect = NSRect(x: x, y: y, width: tileWidth, height: tileHeight)
            let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 10, yRadius: 10)
            surface.setFill()
            cardPath.fill()
            border.setStroke()
            cardPath.lineWidth = 1.5
            cardPath.stroke()

            let imgRect = NSRect(x: x + 6, y: y + 6, width: tileWidth - 12, height: imageBoxHeight - 10)
            if let nsImage = NSImage(contentsOf: frame.imageURL) {
                let fit = EditMarkupRenderer.aspectFitRect(imageSize: nsImage.size, containerSize: imgRect.size)
                let drawRect = NSRect(
                    x: imgRect.minX + fit.origin.x,
                    y: imgRect.minY + fit.origin.y,
                    width: fit.width,
                    height: fit.height
                )
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: drawRect, xRadius: 6, yRadius: 6).addClip()
                nsImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }

            // Sequence code pill in top-left of tile
            let badgeText = frame.sequenceCode
            let badgeRect = NSRect(x: x + 12, y: y + 12, width: 78, height: 20)
            NSColor.black.withAlphaComponent(0.68).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5).fill()
            drawText(
                badgeText,
                in: NSRect(x: badgeRect.minX + 6, y: badgeRect.minY + 3, width: badgeRect.width - 12, height: 16),
                font: .monospacedSystemFont(ofSize: 11, weight: .bold),
                color: inkPrimary
            )

            // Sweep-dependent setting caption underneath image
            let captionY = y + imageBoxHeight + 6
            drawText(
                frame.settingLabel,
                in: NSRect(x: x + 10, y: captionY, width: tileWidth - 20, height: 24),
                font: .systemFont(ofSize: 16, weight: .bold),
                color: accentGold,
                lineBreakMode: .byTruncatingTail
            )

            let durationSuffix = frame.durationSeconds > 0 ? String(format: " · %.1fs", frame.durationSeconds) : ""
            drawText(
                frame.detailSubtitle + durationSuffix,
                in: NSRect(x: x + 10, y: captionY + 25, width: tileWidth - 20, height: 38),
                font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                color: inkSecondary,
                lineBreakMode: .byTruncatingTail
            )
        }

        return rep.representation(using: .png, properties: [:])
    }

    private static func drawText(
        _ string: String,
        in rect: NSRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        kern: CGFloat = 0,
        lineBreakMode: NSLineBreakMode = .byWordWrapping
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lineBreakMode
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if kern != 0 {
            attrs[.kern] = kern
        }
        NSAttributedString(string: string, attributes: attrs).draw(in: rect)
    }
}
