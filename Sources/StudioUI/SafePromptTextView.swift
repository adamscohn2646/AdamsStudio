import AppKit
import SwiftUI

/// Native AppKit `NSTextView` bridge engineered for standard macOS text editing:
/// - Strict first-responder isolation (NEVER intercepts Cmd+A/C/V/X/Z meant for other fields).
/// - Always refreshes `Coordinator.parent` on `updateNSView` so switching projects or regions
///   never writes to a stale binding or drops keystrokes.
/// - Click anywhere inside an empty box to focus immediately (minimum height tracks clip view).
/// - Disables smart quotes, smart dashes, and auto-substitutions so prompts stay 100% verbatim.
/// - Standard macOS Cut/Copy/Paste (plain text), Select All, Undo/Redo, and Find bar.
public struct SafePromptTextView: NSViewRepresentable {
    @Binding public var text: String
    public var placeholder: String
    public var font: NSFont
    public var isEditable: Bool
    public var isSpellCheckingEnabled: Bool
    public var onCommandReturn: (() -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String = "Describe your image...",
        font: NSFont = .systemFont(ofSize: 13.5, weight: .regular),
        isEditable: Bool = true,
        isSpellCheckingEnabled: Bool = true,
        onCommandReturn: (() -> Void)? = nil
    ) {
        self._text = text
        self.placeholder = placeholder
        self.font = font
        self.isEditable = isEditable
        self.isSpellCheckingEnabled = isSpellCheckingEnabled
        self.onCommandReturn = onCommandReturn
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = FocusablePromptScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = PromptNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        textView.delegate = context.coordinator
        textView.onCommandReturn = onCommandReturn
        textView.placeholderText = placeholder
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        // Enable non-destructive red-underline spell checking & right-click suggestions,
        // while keeping silent auto-mutations disabled so prompts, artist names, and JSON stay 100% verbatim.
        textView.isContinuousSpellCheckingEnabled = isSpellCheckingEnabled
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false

        textView.font = font
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.controlAccentColor
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.minSize = NSSize(width: 0, height: 40)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text

        context.coordinator.lastSyncedText = text
        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // CRITICAL: Always refresh coordinator.parent so dynamic bindings (switching projects,
        // selecting a different layout region, etc.) NEVER write to a stale binding!
        context.coordinator.parent = self

        guard let textView = scrollView.documentView as? PromptNSTextView else { return }
        textView.onCommandReturn = onCommandReturn
        textView.isEditable = isEditable
        if textView.isContinuousSpellCheckingEnabled != isSpellCheckingEnabled {
            textView.isContinuousSpellCheckingEnabled = isSpellCheckingEnabled
        }
        if textView.placeholderText != placeholder {
            textView.placeholderText = placeholder
            textView.needsDisplay = true
        }
        if textView.font != font {
            textView.font = font
        }

        // Keep textView at least as tall as the visible scroll area so clicking anywhere focuses it.
        let visibleHeight = max(40, scrollView.contentSize.height)
        if textView.minSize.height != visibleHeight {
            textView.minSize = NSSize(width: 0, height: visibleHeight)
        }

        // Only push SwiftUI -> AppKit when text actually changed externally (not from our own typing).
        if textView.string != text && text != context.coordinator.lastSyncedText {
            let previousRanges = textView.selectedRanges
            context.coordinator.isProgrammaticUpdate = true
            textView.string = text
            textView.undoManager?.removeAllActions()
            context.coordinator.lastSyncedText = text
            let maxLen = (text as NSString).length
            let clamped = previousRanges.compactMap { val -> NSValue? in
                let r = val.rangeValue
                guard r.location <= maxLen else { return nil }
                let len = min(r.length, maxLen - r.location)
                return NSValue(range: NSRange(location: r.location, length: len))
            }
            if !clamped.isEmpty {
                textView.selectedRanges = clamped
            }
            textView.needsDisplay = true
            context.coordinator.isProgrammaticUpdate = false
        }
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SafePromptTextView
        var lastSyncedText: String = ""
        var isProgrammaticUpdate = false

        init(_ parent: SafePromptTextView) {
            self.parent = parent
        }

        public func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate,
                  let textView = notification.object as? NSTextView else { return }
            let newText = textView.string
            lastSyncedText = newText
            if parent.text != newText {
                parent.text = newText
            }
            textView.needsDisplay = true
        }
    }
}

/// Ensures clicking anywhere in empty scroll-view space immediately focuses the embedded NSTextView.
public final class FocusablePromptScrollView: NSScrollView {
    public override func layout() {
        super.layout()
        if let tv = documentView as? NSTextView {
            let h = max(40, contentSize.height)
            let w = max(40, contentSize.width)
            if tv.minSize.height != h {
                tv.minSize = NSSize(width: 0, height: h)
            }
            if tv.frame.height < h || tv.frame.width != w {
                tv.setFrameSize(NSSize(width: w, height: max(h, tv.frame.height)))
            }
        }
    }

    public override func mouseDown(with event: NSEvent) {
        if let tv = documentView as? NSTextView, tv.isEditable {
            window?.makeFirstResponder(tv)
        }
        super.mouseDown(with: event)
    }
}

public final class PromptNSTextView: NSTextView {
    public var onCommandReturn: (() -> Void)?
    public var placeholderText: String = ""

    public override var acceptsFirstResponder: Bool { true }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.placeholderTextColor
            ]
            let inset = textContainerInset
            let pad = textContainer?.lineFragmentPadding ?? 5
            let rect = NSRect(
                x: inset.width + pad,
                y: inset.height,
                width: max(0, bounds.width - (inset.width + pad) * 2),
                height: max(0, bounds.height - inset.height * 2)
            )
            (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
        }
    }

    /// Always paste plain text (whether triggered via Edit -> Paste, context menu, or Cmd+V).
    public override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    public override func keyDown(with event: NSEvent) {
        // Cmd+Return triggers generation cleanly without inserting a newline.
        if event.modifierFlags.contains(.command),
           (event.keyCode == 36 || event.keyCode == 76) {
            if let onCommandReturn {
                onCommandReturn()
                return
            }
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // CRITICAL: Only handle key equivalents when THIS text view is the active first responder!
        // Returning true when unfocused steals Cmd+A/C/V/X/Z from every other TextField/TextEditor in the window.
        guard let window, window.firstResponder === self else {
            return false
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "a":
                selectAll(nil)
                return true
            case "c":
                copy(nil)
                return true
            case "v":
                guard isEditable else { return false }
                pasteAsPlainText(nil)
                return true
            case "x":
                guard isEditable else { return false }
                cut(nil)
                return true
            case "z":
                guard isEditable else { return false }
                undoManager?.undo()
                return true
            default:
                break
            }
        } else if flags == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "z" {
            guard isEditable else { return false }
            undoManager?.redo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
