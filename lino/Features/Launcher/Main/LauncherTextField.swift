import SwiftUI

struct LauncherTextField: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont
    let onTab: () -> Void
    let onSubmit: () -> Void
    let onDelete: () -> Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var cursorColor: Color
    var textColor: Color?
    var placeholder: String
    var shouldFocus: Bool = false
    var onFocusChange: ((Bool) -> Void)? = nil
    var inlineCompletion: InlineCompletion? = nil
    var onDeletingChange: ((Bool) -> Void)? = nil
    var onClearInlineCompletion: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    class CustomTextField: NSTextField {
        var cursorColor: NSColor?

        private func configureEditorIfNeeded() {
            guard let textView = currentEditor() as? NSTextView else { return }
            if let color = cursorColor {
                textView.insertionPointColor = color
            }
            textView.isHorizontallyResizable = true
            textView.isVerticallyResizable = false
            textView.textContainerInset = .zero
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(
                width: .greatestFiniteMagnitude,
                height: bounds.height
            )
            textView.textContainer?.lineBreakMode = .byClipping
            textView.textContainer?.maximumNumberOfLines = 1
            // URL, Launcher, and Find fields are technical/search inputs; disabling text-checking
            // avoids NSSpellChecker/liblangid main-thread work and smart-quote/dash mangling.
            textView.isContinuousSpellCheckingEnabled = false
            textView.isGrammarCheckingEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticLinkDetectionEnabled = false
            textView.isAutomaticDataDetectionEnabled = false
            textView.smartInsertDeleteEnabled = false
        }

        override func becomeFirstResponder() -> Bool {
            let didBecome = super.becomeFirstResponder()
            if didBecome {
                configureEditorIfNeeded()
            }
            return didBecome
        }

        override func textDidBeginEditing(_ notification: Notification) {
            super.textDidBeginEditing(notification)
            configureEditorIfNeeded()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> CustomTextField {
        let textField = CustomTextField()
        textField.delegate = context.coordinator
        textField.font = font
        textField.bezelStyle = .roundedBezel
        textField.isBordered = false
        textField.focusRingType = .none
        textField.drawsBackground = false
        textField.placeholderString = placeholder
        textField.lineBreakMode = .byClipping
        textField.maximumNumberOfLines = 1
        textField.usesSingleLineMode = true
        textField.cell?.wraps = false
        textField.cell?.isScrollable = true
        if let textColor {
            textField.textColor = NSColor(textColor)
        }
        return textField
    }

    func updateNSView(_ nsView: CustomTextField, context: Context) {
        context.coordinator.parent = self
        let editor = nsView.currentEditor() as? NSTextView
        let hasMarkedText = editor?.hasMarkedText() ?? false

        if !hasMarkedText {
            let matchingCompletion: InlineCompletion? = if let inlineCompletion,
                                                           inlineCompletion.typedPrefix == text,
                                                           !inlineCompletion.suffix.isEmpty
            {
                inlineCompletion
            } else {
                nil
            }
            let suffix = matchingCompletion?.suffix
            let desiredDisplay = suffix.map { text + $0 } ?? text
            let baseUTF16Length = (text as NSString).length

            if let suffix {
                // Only apply inline autocomplete when the caret is at the end of the user's text
                // (or already selecting a previous completion suffix).
                let canApplySelection: Bool = if let editor {
                    if context.coordinator.appliedSuffix != nil {
                        nsView.stringValue == text + (context.coordinator.appliedSuffix ?? "")
                            || nsView.stringValue == text
                    } else {
                        editor.selectedRange.location == baseUTF16Length && editor.selectedRange.length == 0
                    }
                } else {
                    false
                }

                if canApplySelection {
                    if nsView.stringValue != desiredDisplay {
                        context.coordinator.isProgrammaticUpdate = true
                        nsView.stringValue = desiredDisplay
                        context.coordinator.isProgrammaticUpdate = false
                    }
                    let suffixUTF16Length = (suffix as NSString).length
                    let desiredRange = NSRange(location: baseUTF16Length, length: suffixUTF16Length)
                    if let editor, editor.selectedRange != desiredRange {
                        editor.selectedRange = desiredRange
                    }
                    context.coordinator.appliedSuffix = suffix
                    context.coordinator.lastCommittedBaseText = text
                }
            } else {
                if context.coordinator.appliedSuffix != nil {
                    context.coordinator.appliedSuffix = nil
                }
                if nsView.stringValue != text {
                    // Prevent the AppKit delegate callback from bouncing this write
                    // straight back into SwiftUI during the same update pass.
                    context.coordinator.isProgrammaticUpdate = true
                    nsView.stringValue = text
                    context.coordinator.isProgrammaticUpdate = false
                    if let editor {
                        editor.selectedRange = NSRange(location: baseUTF16Length, length: 0)
                    }
                }
                context.coordinator.lastCommittedBaseText = text
            }
        }
        if context.coordinator.lastCursorColor != cursorColor {
            let nsCursor = NSColor(cursorColor)
            nsView.cursorColor = nsCursor
            context.coordinator.lastCursorColor = cursorColor
            if let textView = editor, textView.insertionPointColor != nsCursor {
                textView.insertionPointColor = nsCursor
            }
        }
        if shouldFocus, !context.coordinator.lastShouldFocus {
            context.coordinator.pendingFocus = true
        } else if !shouldFocus {
            context.coordinator.pendingFocus = false
            if context.coordinator.lastShouldFocus,
               let window = nsView.window,
               window.firstResponder === nsView || window.firstResponder === nsView.currentEditor()
            {
                window.makeFirstResponder(nil)
            }
        }
        context.coordinator.lastShouldFocus = shouldFocus
        if context.coordinator.pendingFocus {
            tryFocusIfNeeded(in: nsView, coordinator: context.coordinator)
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if let textColor, context.coordinator.lastTextColor != textColor {
            nsView.textColor = NSColor(textColor)
            context.coordinator.lastTextColor = textColor
        }
    }

    private func tryFocusIfNeeded(in textField: CustomTextField, coordinator: Coordinator, attempt: Int = 0) {
        guard coordinator.pendingFocus else { return }
        if let window = textField.window, !textField.isHiddenOrHasHiddenAncestor {
            if window.firstResponder === textField || window.firstResponder === textField.currentEditor() {
                coordinator.pendingFocus = false
                return
            }
            if window.makeFirstResponder(textField) {
                coordinator.pendingFocus = false
                return
            }
        }
        guard attempt < 10 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.03)) {
            tryFocusIfNeeded(in: textField, coordinator: coordinator, attempt: attempt + 1)
        }
    }

    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LauncherTextField
        var isProgrammaticUpdate = false
        var lastShouldFocus = false
        var pendingFocus = false
        var appliedSuffix: String?
        var lastCommittedBaseText = ""
        var lastCursorColor: Color?
        var lastTextColor: Color?

        init(_ parent: LauncherTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange?(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChange?(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !isProgrammaticUpdate, let textField = obj.object as? NSTextField else { return }
            let editor = textField.currentEditor() as? NSTextView
            if let editor, editor.hasMarkedText() {
                return
            }
            let newValue = textField.stringValue
            // Replacing a selected URL with a shorter new query (paste / IME / typing over selection)
            // is not backspacing; only treat prefix truncation or clearing as deletion.
            let isDeleting = newValue.count < lastCommittedBaseText.count
                && (newValue.isEmpty || lastCommittedBaseText.lowercased().hasPrefix(newValue.lowercased()))
            let previousFullCompletion = appliedSuffix.map { lastCommittedBaseText + $0 }

            // Carry forward the inline completion suffix synchronously in the same AppKit
            // keystroke event so the selected suffix glides smoothly without a 1-frame vanish/flash.
            if !isDeleting,
               let full = previousFullCompletion,
               !newValue.isEmpty,
               !newValue.contains(where: \.isWhitespace),
               full.lowercased().hasPrefix(newValue.lowercased()),
               full.count > newValue.count,
               let editor,
               editor.selectedRange.location == (newValue as NSString).length,
               editor.selectedRange.length == 0
            {
                let carriedSuffix = String(full.dropFirst(newValue.count))
                let baseLen = (newValue as NSString).length
                let suffixLen = (carriedSuffix as NSString).length
                isProgrammaticUpdate = true
                textField.stringValue = newValue + carriedSuffix
                editor.selectedRange = NSRange(location: baseLen, length: suffixLen)
                isProgrammaticUpdate = false
                appliedSuffix = carriedSuffix
            } else {
                appliedSuffix = nil
            }

            lastCommittedBaseText = newValue
            parent.onDeletingChange?(isDeleting)
            if parent.text != newValue {
                parent.text = newValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if selector == #selector(NSResponder.insertTab(_:)) {
                parent.onTab()
                return true
            } else if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            } else if selector == #selector(NSResponder.deleteBackward(_:)) {
                if let suffix = appliedSuffix, let textField = control as? NSTextField {
                    let baseUTF16Length = (parent.text as NSString).length
                    let suffixUTF16Length = (suffix as NSString).length
                    let expectedRange = NSRange(location: baseUTF16Length, length: suffixUTF16Length)
                    if textView.selectedRange() == expectedRange {
                        isProgrammaticUpdate = true
                        textField.stringValue = parent.text
                        textView.selectedRange = NSRange(location: baseUTF16Length, length: 0)
                        appliedSuffix = nil
                        lastCommittedBaseText = parent.text
                        isProgrammaticUpdate = false
                        parent.onClearInlineCompletion?()
                        return true
                    }
                }
                return parent.onDelete()
            } else if selector == #selector(NSResponder.moveRight(_:)) {
                if appliedSuffix != nil, let textField = control as? NSTextField {
                    let accepted = textField.stringValue
                    let endLocation = (accepted as NSString).length
                    appliedSuffix = nil
                    lastCommittedBaseText = accepted
                    textView.selectedRange = NSRange(location: endLocation, length: 0)
                    parent.onDeletingChange?(false)
                    if parent.text != accepted {
                        parent.text = accepted
                    }
                    return true
                }
                return false
            } else if selector == #selector(NSResponder.moveUp(_:)) || selector ==
                #selector(NSResponder.moveToBeginningOfParagraph(_:))
            {
                parent.onMoveUp()
                return true
            } else if selector == #selector(NSResponder.moveDown(_:)) || selector ==
                #selector(NSResponder.moveToEndOfParagraph(_:))
            {
                parent.onMoveDown()
                return true
            } else if selector == #selector(NSResponder.cancelOperation(_:)), let onCancel = parent.onCancel {
                onCancel()
                return true
            }

            return false
        }
    }
}
