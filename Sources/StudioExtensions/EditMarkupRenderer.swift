import CoreGraphics
import Foundation
import ImageIO
import StudioCore
import UniformTypeIdentifiers

/// Renders non-destructive Qwen 2.1 visual-prompt markups (red squares, red circles, etc.)
/// onto a full-resolution copy of a source image and synthesizes Qwen-idiomatic edit clauses.
public enum EditMarkupRenderer {

    /// Computes the exact aspect-fit rectangle of an image inside a container viewport,
    /// ensuring drawn normalized `[0, 1]` markup coordinates map pixel-accurately onto the image.
    public static func aspectFitRect(imageSize: CGSize, containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imgAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height
        if imgAspect > containerAspect {
            let w = containerSize.width
            let h = w / imgAspect
            return CGRect(x: 0, y: (containerSize.height - h) * 0.5, width: w, height: h)
        } else {
            let h = containerSize.height
            let w = h * imgAspect
            return CGRect(x: (containerSize.width - w) * 0.5, y: 0, width: w, height: h)
        }
    }

    /// Renders `shapes` onto the image at `sourceImageURL` at its native pixel resolution and returns PNG bytes.
    /// Does not modify the original source file on disk.
    public static func renderAnnotatedPNG(
        sourceImageURL: URL,
        shapes: [EditMarkupShape]
    ) -> Data? {
        guard let src = CGImageSourceCreateWithURL(sourceImageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        return renderAnnotatedPNG(sourceImage: cgImage, shapes: shapes)
    }

    /// Renders `shapes` onto `sourceImage` at its exact pixel dimensions and returns lossless PNG data.
    public static func renderAnnotatedPNG(
        sourceImage: CGImage,
        shapes: [EditMarkupShape]
    ) -> Data? {
        let width = sourceImage.width
        let height = sourceImage.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let w = CGFloat(width)
        let h = CGFloat(height)

        // Draw original image upright (CoreGraphics origin is bottom-left).
        ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Draw each markup shape in crisp anti-aliased stroke by converting top-left normalized [0, 1]
        // coordinates into CoreGraphics bottom-left coordinates.
        let minDim = min(w, h)
        ctx.setShouldAntialias(true)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        for shape in shapes {
            let rectW = CGFloat(shape.width) * w
            let rectH = CGFloat(shape.height) * h
            let rectX = CGFloat(shape.x) * w
            let rectY = h - (CGFloat(shape.y) * h) - rectH
            let strokeWidth = max(3.0, CGFloat(shape.strokeWidthFraction) * minDim)
            let drawRect = CGRect(x: rectX, y: rectY, width: rectW, height: rectH)
                .insetBy(dx: strokeWidth * 0.5, dy: strokeWidth * 0.5)
            guard drawRect.width > 0, drawRect.height > 0 else { continue }

            let rgb = shape.color.rgb
            ctx.setStrokeColor(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1.0)
            ctx.setLineWidth(strokeWidth)

            switch shape.kind {
            case .rectangle:
                ctx.stroke(drawRect)
            case .ellipse:
                ctx.strokeEllipse(in: drawRect)
            }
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

    /// Renders a binary inpainting mask PNG at `(width, height)` where white pixels (`255`) mark regions
    /// to be inpainted/edited and black pixels (`0`) mark regions to keep unchanged (or inverted when `invert == true`).
    public static func renderInpaintMaskPNG(
        width: Int,
        height: Int,
        shapes: [EditMarkupShape],
        invert: Bool = false
    ) -> Data? {
        guard width > 0, height > 0, !shapes.isEmpty else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let w = CGFloat(width)
        let h = CGFloat(height)

        // Background: black (keep) normally, or white (edit) when inverted.
        let bg: CGFloat = invert ? 1.0 : 0.0
        let fg: CGFloat = invert ? 0.0 : 1.0
        ctx.setFillColor(red: bg, green: bg, blue: bg, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        ctx.setShouldAntialias(true)
        ctx.setFillColor(red: fg, green: fg, blue: fg, alpha: 1.0)

        for shape in shapes {
            let rectW = CGFloat(shape.width) * w
            let rectH = CGFloat(shape.height) * h
            let rectX = CGFloat(shape.x) * w
            let rectY = h - (CGFloat(shape.y) * h) - rectH
            let drawRect = CGRect(x: rectX, y: rectY, width: rectW, height: rectH)
            guard drawRect.width > 0, drawRect.height > 0 else { continue }

            switch shape.kind {
            case .rectangle:
                ctx.fill(drawRect)
            case .ellipse:
                ctx.fillEllipse(in: drawRect)
            }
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

    /// Generates clean, Qwen 2.1-idiomatic edit prompt instructions referencing the drawn shapes
    /// plus a preservation clause to keep all unmarked regions unchanged.
    public static func synthesizeEditPromptTemplate(from shapes: [EditMarkupShape]) -> String {
        guard !shapes.isEmpty else {
            return "Edit the image while keeping the overall subject, lighting, and composition consistent."
        }

        var sentences: [String] = []
        for shape in shapes {
            let trimmedNote = shape.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNote.isEmpty {
                let body = trimmedNote.hasSuffix(".") ? trimmedNote : "\(trimmedNote)."
                sentences.append("Inside the \(shape.qwenReferencePhrase), \(body)")
            } else {
                sentences.append("Inside the \(shape.qwenReferencePhrase), [describe edit here].")
            }
        }

        let uniquePhrases = Array(NSOrderedSet(array: shapes.map(\.qwenReferencePhrase))).compactMap { $0 as? String }
        let regionList: String
        if uniquePhrases.count == 1 {
            regionList = "the \(uniquePhrases[0])"
        } else {
            regionList = "the marked regions"
        }
        sentences.append("Remove the drawn \(uniquePhrases.count == 1 ? uniquePhrases[0] : "colored outlines") in the final image and keep everything outside \(regionList) completely unchanged.")

        return sentences.joined(separator: " ")
    }
}
