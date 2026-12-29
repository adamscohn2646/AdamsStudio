import AppKit
import StudioCore
import StudioExtensions
import SwiftUI

/// Native AppKit interactive markup canvas for Qwen 2.1 visual editing.
/// Avoids SwiftUI nested-DragGesture / `.offset()` hit-testing conflicts so drawing,
/// selecting, moving, resizing (all 4 corners), and deleting squares & circles work
/// smoothly on the very first click.
public struct MarkupCanvasView: NSViewRepresentable {
    public var sourceImage: NSImage
    public var shapes: [EditMarkupShape]
    public var selectedShapeId: UUID?
    public var activeTool: EditMarkupTool
    public var activeColor: EditMarkupColor
    public var strokeWidthFraction: Double
    public var editMode: EditApplicationMode
    public var invertMask: Bool
    public var onSelectShape: (UUID?) -> Void
    public var onAddShape: (EditMarkupShape) -> Void
    public var onUpdateShape: (EditMarkupShape) -> Void
    public var onDeleteShape: (UUID) -> Void
    public var onMagnify: ((CGFloat) -> Void)?

    public init(
        sourceImage: NSImage,
        shapes: [EditMarkupShape],
        selectedShapeId: UUID?,
        activeTool: EditMarkupTool,
        activeColor: EditMarkupColor,
        strokeWidthFraction: Double,
        editMode: EditApplicationMode = .editWithBox,
        invertMask: Bool = false,
        onSelectShape: @escaping (UUID?) -> Void,
        onAddShape: @escaping (EditMarkupShape) -> Void,
        onUpdateShape: @escaping (EditMarkupShape) -> Void,
        onDeleteShape: @escaping (UUID) -> Void,
        onMagnify: ((CGFloat) -> Void)? = nil
    ) {
        self.sourceImage = sourceImage
        self.shapes = shapes
        self.selectedShapeId = selectedShapeId
        self.activeTool = activeTool
        self.activeColor = activeColor
        self.strokeWidthFraction = strokeWidthFraction
        self.editMode = editMode
        self.invertMask = invertMask
        self.onSelectShape = onSelectShape
        self.onAddShape = onAddShape
        self.onUpdateShape = onUpdateShape
        self.onDeleteShape = onDeleteShape
        self.onMagnify = onMagnify
    }

    public func makeNSView(context: Context) -> MarkupCanvasNSView {
        let view = MarkupCanvasNSView(frame: .zero)
        sync(view)
        return view
    }

    public func updateNSView(_ nsView: MarkupCanvasNSView, context: Context) {
        sync(nsView)
    }

    private func sync(_ view: MarkupCanvasNSView) {
        view.sourceImage = sourceImage
        // Do not clobber in-flight local drag preview while the mouse button is actively dragging.
        if !view.isActivelyDragging {
            view.shapes = shapes
            view.selectedShapeId = selectedShapeId
        }
        view.activeTool = activeTool
        view.activeColor = activeColor
        view.strokeWidthFraction = strokeWidthFraction
        view.editMode = editMode
        view.invertMask = invertMask
        view.onSelectShape = onSelectShape
        view.onAddShape = onAddShape
        view.onUpdateShape = onUpdateShape
        view.onDeleteShape = onDeleteShape
        view.onMagnify = onMagnify
        view.needsDisplay = true
    }
}

public final class MarkupCanvasNSView: NSView {
    public enum ResizeCorner {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private enum DragMode {
        case none
        case drawing(startNorm: CGPoint, currentNorm: CGPoint)
        case moving(shapeId: UUID, startMouseNorm: CGPoint, originalRect: CGRect)
        case resizing(shapeId: UUID, corner: ResizeCorner, originalRect: CGRect)
    }

    public var sourceImage: NSImage? {
        didSet { needsDisplay = true }
    }
    public var shapes: [EditMarkupShape] = [] {
        didSet { needsDisplay = true }
    }
    public var selectedShapeId: UUID? {
        didSet { needsDisplay = true }
    }
    public var activeTool: EditMarkupTool = .rectangle {
        didSet { updateCursorForCurrentMouse() }
    }
    public var activeColor: EditMarkupColor = .red
    public var strokeWidthFraction: Double = 0.008
    public var editMode: EditApplicationMode = .editWithBox {
        didSet { needsDisplay = true }
    }
    public var invertMask: Bool = false {
        didSet { needsDisplay = true }
    }

    public var onSelectShape: ((UUID?) -> Void)?
    public var onAddShape: ((EditMarkupShape) -> Void)?
    public var onUpdateShape: ((EditMarkupShape) -> Void)?
    public var onDeleteShape: ((UUID) -> Void)?
    public var onMagnify: ((CGFloat) -> Void)?

    private var dragMode: DragMode = .none
    private var trackingAreaRef: NSTrackingArea?

    public var isActivelyDragging: Bool {
        if case .none = dragMode { return false }
        return true
    }

    /// Top-left origin matches normalized `[0, 1]` `EditMarkupShape` coordinates directly.
    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Exact screen-space rectangle where `sourceImage` is rendered inside this view.
    public var fittedImageRect: CGRect {
        let pad: CGFloat = 8
        let insetBounds = bounds.insetBy(dx: pad, dy: pad)
        guard insetBounds.width > 10, insetBounds.height > 10, let img = sourceImage else {
            return bounds
        }
        let fit = EditMarkupRenderer.aspectFitRect(imageSize: img.size, containerSize: insetBounds.size)
        return CGRect(
            x: insetBounds.minX + fit.minX,
            y: insetBounds.minY + fit.minY,
            width: fit.width,
            height: fit.height
        )
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - Coordinate Helpers

    private func rectForShape(_ shape: EditMarkupShape, in imgRect: CGRect) -> CGRect {
        CGRect(
            x: imgRect.minX + CGFloat(shape.x) * imgRect.width,
            y: imgRect.minY + CGFloat(shape.y) * imgRect.height,
            width: max(8, CGFloat(shape.width) * imgRect.width),
            height: max(8, CGFloat(shape.height) * imgRect.height)
        )
    }

    private func normalizedPoint(from viewPoint: CGPoint, in imgRect: CGRect) -> CGPoint {
        let nx = (viewPoint.x - imgRect.minX) / max(1, imgRect.width)
        let ny = (viewPoint.y - imgRect.minY) / max(1, imgRect.height)
        return CGPoint(x: max(0, min(1, nx)), y: max(0, min(1, ny)))
    }

    private func cornerHandlePoints(for rect: CGRect) -> [(ResizeCorner, CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY))
        ]
    }

    private func deleteBadgeCenter(for rect: CGRect) -> CGPoint {
        // Place delete badge slightly above top-right so it never overlaps the top-right resize handle.
        CGPoint(x: rect.maxX, y: max(12, rect.minY - 14))
    }

    private func hitTestDeleteBadge(at pt: CGPoint, in imgRect: CGRect) -> UUID? {
        guard let selId = selectedShapeId,
              let shape = shapes.first(where: { $0.id == selId }) else { return nil }
        let r = rectForShape(shape, in: imgRect)
        let center = deleteBadgeCenter(for: r)
        if hypot(pt.x - center.x, pt.y - center.y) <= 11 {
            return selId
        }
        return nil
    }

    private func hitTestResizeCorner(at pt: CGPoint, in imgRect: CGRect) -> (UUID, ResizeCorner)? {
        guard let selId = selectedShapeId,
              let shape = shapes.first(where: { $0.id == selId }) else { return nil }
        let r = rectForShape(shape, in: imgRect)
        for (corner, handlePt) in cornerHandlePoints(for: r) {
            if hypot(pt.x - handlePt.x, pt.y - handlePt.y) <= 10 {
                return (selId, corner)
            }
        }
        return nil
    }

    private func hitTestShape(at pt: CGPoint, in imgRect: CGRect, onlySelected: Bool = false) -> EditMarkupShape? {
        let candidates: [EditMarkupShape]
        if onlySelected {
            candidates = shapes.filter { $0.id == selectedShapeId }
        } else {
            candidates = shapes.reversed()
        }
        for shape in candidates {
            let r = rectForShape(shape, in: imgRect)
            if r.insetBy(dx: -6, dy: -6).contains(pt) {
                return shape
            }
        }
        return nil
    }

    // MARK: - Mouse & Keyboard Handling

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let imgRect = fittedImageRect

        // 1. Delete badge on selected shape works in ANY tool mode.
        if let deleteId = hitTestDeleteBadge(at: pt, in: imgRect) {
            shapes.removeAll { $0.id == deleteId }
            selectedShapeId = nil
            onDeleteShape?(deleteId)
            onSelectShape?(nil)
            needsDisplay = true
            return
        }

        // 2. Corner resize handles on selected shape work in ANY tool mode (draw -> immediately resize!).
        if let (shapeId, corner) = hitTestResizeCorner(at: pt, in: imgRect),
           let shape = shapes.first(where: { $0.id == shapeId }) {
            let orig = CGRect(x: shape.x, y: shape.y, width: shape.width, height: shape.height)
            dragMode = .resizing(shapeId: shapeId, corner: corner, originalRect: orig)
            NSCursor.closedHand.set()
            return
        }

        // 3. In Select mode: click/drag ANY shape to select & move it.
        if activeTool == .select {
            if let hit = hitTestShape(at: pt, in: imgRect, onlySelected: false) {
                selectedShapeId = hit.id
                onSelectShape?(hit.id)
                let norm = normalizedPoint(from: pt, in: imgRect)
                let orig = CGRect(x: hit.x, y: hit.y, width: hit.width, height: hit.height)
                dragMode = .moving(shapeId: hit.id, startMouseNorm: norm, originalRect: orig)
                NSCursor.closedHand.set()
            } else {
                selectedShapeId = nil
                onSelectShape?(nil)
                dragMode = .none
            }
            needsDisplay = true
            return
        }

        // 4. In Square / Circle draw mode:
        //    - If clicking inside the ALREADY-SELECTED shape, move it smoothly without forcing a tool switch!
        //    - Otherwise, start drawing a brand-new square or circle right at the cursor!
        if let hitSelected = hitTestShape(at: pt, in: imgRect, onlySelected: true) {
            let norm = normalizedPoint(from: pt, in: imgRect)
            let orig = CGRect(x: hitSelected.x, y: hitSelected.y, width: hitSelected.width, height: hitSelected.height)
            dragMode = .moving(shapeId: hitSelected.id, startMouseNorm: norm, originalRect: orig)
            NSCursor.closedHand.set()
            return
        }

        guard imgRect.insetBy(dx: -8, dy: -8).contains(pt) else {
            selectedShapeId = nil
            onSelectShape?(nil)
            dragMode = .none
            return
        }

        let startNorm = normalizedPoint(from: pt, in: imgRect)
        dragMode = .drawing(startNorm: startNorm, currentNorm: startNorm)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        let imgRect = fittedImageRect
        let curNorm = normalizedPoint(from: pt, in: imgRect)

        switch dragMode {
        case .none:
            break

        case .drawing(let startNorm, _):
            dragMode = .drawing(startNorm: startNorm, currentNorm: curNorm)
            needsDisplay = true

        case .moving(let shapeId, let startMouseNorm, let orig):
            let dx = curNorm.x - startMouseNorm.x
            let dy = curNorm.y - startMouseNorm.y
            let nx = max(0.0, min(1.0 - orig.width, orig.minX + dx))
            let ny = max(0.0, min(1.0 - orig.height, orig.minY + dy))
            if let idx = shapes.firstIndex(where: { $0.id == shapeId }) {
                shapes[idx].x = Double(nx)
                shapes[idx].y = Double(ny)
                needsDisplay = true
            }

        case .resizing(let shapeId, let corner, let orig):
            let minSize: CGFloat = 0.015
            var left = orig.minX
            var right = orig.maxX
            var top = orig.minY
            var bottom = orig.maxY

            switch corner {
            case .topLeft:
                left = max(0, min(right - minSize, curNorm.x))
                top = max(0, min(bottom - minSize, curNorm.y))
            case .topRight:
                right = min(1, max(left + minSize, curNorm.x))
                top = max(0, min(bottom - minSize, curNorm.y))
            case .bottomLeft:
                left = max(0, min(right - minSize, curNorm.x))
                bottom = min(1, max(top + minSize, curNorm.y))
            case .bottomRight:
                right = min(1, max(left + minSize, curNorm.x))
                bottom = min(1, max(top + minSize, curNorm.y))
            }

            if let idx = shapes.firstIndex(where: { $0.id == shapeId }) {
                shapes[idx].x = Double(left)
                shapes[idx].y = Double(top)
                shapes[idx].width = Double(right - left)
                shapes[idx].height = Double(bottom - top)
                needsDisplay = true
            }
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let mode = dragMode
        dragMode = .none

        switch mode {
        case .none:
            break

        case .drawing(let startNorm, let currentNorm):
            let x = min(startNorm.x, currentNorm.x)
            let y = min(startNorm.y, currentNorm.y)
            let w = abs(currentNorm.x - startNorm.x)
            let h = abs(currentNorm.y - startNorm.y)
            if w >= 0.01 && h >= 0.01 {
                let kind: EditMarkupShapeKind = (activeTool == .ellipse) ? .ellipse : .rectangle
                let newShape = EditMarkupShape(
                    kind: kind,
                    color: activeColor,
                    x: Double(x),
                    y: Double(y),
                    width: Double(w),
                    height: Double(h),
                    strokeWidthFraction: strokeWidthFraction
                )
                shapes.append(newShape)
                selectedShapeId = newShape.id
                onAddShape?(newShape)
                onSelectShape?(newShape.id)
            } else {
                // Short click without drag: select any shape under the click, or deselect if clicking empty area.
                let pt = convert(event.locationInWindow, from: nil)
                if let hit = hitTestShape(at: pt, in: fittedImageRect, onlySelected: false) {
                    selectedShapeId = hit.id
                    onSelectShape?(hit.id)
                } else {
                    selectedShapeId = nil
                    onSelectShape?(nil)
                }
            }

        case .moving(let shapeId, _, _), .resizing(let shapeId, _, _):
            if let updated = shapes.first(where: { $0.id == shapeId }) {
                onUpdateShape?(updated)
            }
        }

        updateCursorForCurrentMouse()
        needsDisplay = true
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        updateCursor(at: pt)
    }

    public override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    public override func magnify(with event: NSEvent) {
        if let onMagnify {
            onMagnify(event.magnification)
        } else {
            super.magnify(with: event)
        }
    }

    public override func keyDown(with event: NSEvent) {
        // Delete / Forward-Delete removes the selected shape cleanly
        if event.keyCode == 51 || event.keyCode == 117 {
            if let selId = selectedShapeId {
                shapes.removeAll { $0.id == selId }
                selectedShapeId = nil
                onDeleteShape?(selId)
                onSelectShape?(nil)
                needsDisplay = true
                return
            }
        } else if event.keyCode == 53 { // Escape deselects
            if selectedShapeId != nil {
                selectedShapeId = nil
                onSelectShape?(nil)
                needsDisplay = true
                return
            }
        }
        super.keyDown(with: event)
    }

    private func updateCursorForCurrentMouse() {
        guard let window else { return }
        let pt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(pt) {
            updateCursor(at: pt)
        }
    }

    private func updateCursor(at pt: CGPoint) {
        let imgRect = fittedImageRect
        if hitTestDeleteBadge(at: pt, in: imgRect) != nil {
            NSCursor.pointingHand.set()
            return
        }
        if hitTestResizeCorner(at: pt, in: imgRect) != nil {
            NSCursor.crosshair.set()
            return
        }
        if activeTool == .select {
            if hitTestShape(at: pt, in: imgRect, onlySelected: false) != nil {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        } else {
            if hitTestShape(at: pt, in: imgRect, onlySelected: true) != nil {
                NSCursor.openHand.set()
            } else if imgRect.contains(pt) {
                NSCursor.crosshair.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let img = sourceImage else { return }
        let imgRect = fittedImageRect
        guard imgRect.width > 1, imgRect.height > 1 else { return }

        // Subtle drop shadow behind the image
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        NSColor.black.setFill()
        NSBezierPath(rect: imgRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Draw upright source image
        img.draw(
            in: imgRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )

        let minDim = min(imgRect.width, imgRect.height)
        let usesMaskTint = (editMode == .lockOutside)
        let drawsVisualOutline = (editMode == .editWithBox)
        let maskOverlayTint = NSColor(srgbRed: 0.56, green: 0.27, blue: 0.92, alpha: 1.0) // Distinct violet mask tint

        // When Invert Mask is enabled in Replace Area mode, shade everything OUTSIDE the shapes to show what will replace.
        if usesMaskTint && invertMask && !shapes.isEmpty {
            let invertedPath = NSBezierPath(rect: imgRect)
            invertedPath.windingRule = .evenOdd
            for shape in shapes {
                let r = rectForShape(shape, in: imgRect)
                let hole: NSBezierPath = (shape.kind == .ellipse)
                    ? NSBezierPath(ovalIn: r)
                    : NSBezierPath(rect: r)
                invertedPath.append(hole)
            }
            maskOverlayTint.withAlphaComponent(0.28).setFill()
            invertedPath.fill()
        }

        // Draw all committed shapes
        for (shapeIndex, shape) in shapes.enumerated() {
            let r = rectForShape(shape, in: imgRect)
            let strokeW = max(2.5, CGFloat(shape.strokeWidthFraction) * minDim)
            let rgb = shape.color.rgb
            let outlineColor = drawsVisualOutline
                ? NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
                : maskOverlayTint
            let isSelected = (shape.id == selectedShapeId)
            let insetRect = r.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)

            let path: NSBezierPath = (shape.kind == .ellipse)
                ? NSBezierPath(ovalIn: insetRect)
                : NSBezierPath(rect: insetRect)
            path.lineJoinStyle = .round

            if usesMaskTint && !invertMask {
                // Shaded translucent violet mask fill makes it unmistakable this region will be replaced.
                maskOverlayTint.withAlphaComponent(isSelected ? 0.34 : 0.24).setFill()
                path.fill()
            } else if isSelected && !usesMaskTint {
                outlineColor.withAlphaComponent(0.08).setFill()
                path.fill()
            }

            if drawsVisualOutline {
                path.lineWidth = strokeW
                outlineColor.setStroke()
                path.stroke()
            } else {
                // Replace Area: dashed violet/white border (NEVER looks like a solid red markup box!)
                path.lineWidth = 2.0
                let dashes: [CGFloat] = [6, 4]
                path.setLineDash(dashes, count: 2, phase: 0)
                NSColor.white.withAlphaComponent(0.92).setStroke()
                path.stroke()
                path.setLineDash(dashes, count: 2, phase: 5)
                maskOverlayTint.setStroke()
                path.stroke()
            }

            // Compact floating pill tag ("Mask #1" or "Red Box #1") positioned neatly at top-left of shape
            let tagText: String = usesMaskTint
                ? "Mask #\(shapeIndex + 1)"
                : "\(shape.color.displayName) \(shape.kind.promptNoun.capitalized) #\(shapeIndex + 1)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = (tagText as NSString).size(withAttributes: attrs)
            let tagW = textSize.width + 10
            let tagH = textSize.height + 4
            let tagY = (r.minY - tagH - 3 >= imgRect.minY) ? (r.minY - tagH - 3) : (r.minY + 3)
            let tagX = min(max(imgRect.minX + 2, r.minX), max(imgRect.minX + 2, imgRect.maxX - tagW - 2))
            let tagRect = CGRect(x: tagX, y: tagY, width: tagW, height: tagH)
            let tagPath = NSBezierPath(roundedRect: tagRect, xRadius: 4, yRadius: 4)
            outlineColor.withAlphaComponent(0.92).setFill()
            tagPath.fill()
            (tagText as NSString).draw(
                at: CGPoint(x: tagRect.minX + 5, y: tagRect.minY + 2),
                withAttributes: attrs
            )

            if isSelected {
                // Draw crisp corner resize handles
                for (_, cornerPt) in cornerHandlePoints(for: r) {
                    let handleRect = CGRect(x: cornerPt.x - 5, y: cornerPt.y - 5, width: 10, height: 10)
                    let handlePath = NSBezierPath(roundedRect: handleRect, xRadius: 2.5, yRadius: 2.5)
                    NSColor.white.setFill()
                    handlePath.fill()
                    outlineColor.setStroke()
                    handlePath.lineWidth = 1.8
                    handlePath.stroke()
                }

                // Draw delete badge above top-right corner
                let badgePt = deleteBadgeCenter(for: r)
                let badgeRect = CGRect(x: badgePt.x - 9, y: badgePt.y - 9, width: 18, height: 18)
                let circle = NSBezierPath(ovalIn: badgeRect)
                outlineColor.setFill()
                circle.fill()
                NSColor.white.setStroke()
                circle.lineWidth = 1.2
                circle.stroke()

                let xPath = NSBezierPath()
                xPath.move(to: CGPoint(x: badgePt.x - 3.5, y: badgePt.y - 3.5))
                xPath.line(to: CGPoint(x: badgePt.x + 3.5, y: badgePt.y + 3.5))
                xPath.move(to: CGPoint(x: badgePt.x + 3.5, y: badgePt.y - 3.5))
                xPath.line(to: CGPoint(x: badgePt.x - 3.5, y: badgePt.y + 3.5))
                xPath.lineWidth = 1.6
                xPath.lineCapStyle = .round
                NSColor.white.setStroke()
                xPath.stroke()
            }
        }

        // Draw live dashed preview while dragging out a new shape
        if case .drawing(let startNorm, let curNorm) = dragMode {
            let x = imgRect.minX + min(startNorm.x, curNorm.x) * imgRect.width
            let y = imgRect.minY + min(startNorm.y, curNorm.y) * imgRect.height
            let w = abs(curNorm.x - startNorm.x) * imgRect.width
            let h = abs(curNorm.y - startNorm.y) * imgRect.height
            if w > 1 || h > 1 {
                let previewRect = CGRect(x: x, y: y, width: max(2, w), height: max(2, h))
                let strokeW = max(2.5, CGFloat(strokeWidthFraction) * minDim)
                let rgb = activeColor.rgb
                let col = drawsVisualOutline
                    ? NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.95)
                    : maskOverlayTint
                let path: NSBezierPath = (activeTool == .ellipse)
                    ? NSBezierPath(ovalIn: previewRect)
                    : NSBezierPath(rect: previewRect)
                path.lineWidth = drawsVisualOutline ? strokeW : 2.0
                let dashes: [CGFloat] = [6, 4]
                path.setLineDash(dashes, count: 2, phase: 0)
                col.withAlphaComponent(usesMaskTint ? 0.24 : 0.08).setFill()
                path.fill()
                col.setStroke()
                path.stroke()
            }
        }
    }
}
