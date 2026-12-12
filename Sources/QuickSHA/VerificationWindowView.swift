import AppKit
import QuickSHACore
import SwiftUI

enum VerificationFocusField: Hashable {
    case fileHeading
    case lookupQuery
}

private final class ChecksumNSTextField: NSTextField {
    static func disableSmartSubstitutions(on textView: NSTextView) {
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let editor = currentEditor() as? NSTextView {
            Self.disableSmartSubstitutions(on: editor)
        }
        return became
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        if let editor = currentEditor() as? NSTextView {
            Self.disableSmartSubstitutions(on: editor)
        }
    }
}

private struct PlainChecksumTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequestToken: UInt64

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PlainChecksumTextField
        var lastHandledFocusToken: UInt64

        init(parent: PlainChecksumTextField) {
            self.parent = parent
            self.lastHandledFocusToken = parent.focusRequestToken
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let editor = obj.userInfo?["NSFieldEditor"] as? NSTextView {
                ChecksumNSTextField.disableSmartSubstitutions(on: editor)
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else {
                return
            }
            if let editor = obj.userInfo?["NSFieldEditor"] as? NSTextView {
                ChecksumNSTextField.disableSmartSubstitutions(on: editor)
            }
            let updated = textField.stringValue
            if parent.text != updated {
                parent.text = updated
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            ChecksumNSTextField.disableSmartSubstitutions(on: textView)
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> ChecksumNSTextField {
        let textField = ChecksumNSTextField(string: text)
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.isEditable = true
        textField.isSelectable = true
        textField.usesSingleLineMode = true
        textField.maximumNumberOfLines = 1
        textField.lineBreakMode = .byClipping
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textField.textColor = .labelColor
        textField.placeholderString = placeholder
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.setContentHuggingPriority(.required, for: .vertical)
        textField.setContentCompressionResistancePriority(.required, for: .vertical)
        textField.setAccessibilityIdentifier("expected-sha256-input")
        textField.setAccessibilityLabel("Expected SHA-256")
        return textField
    }

    func updateNSView(_ nsView: ChecksumNSTextField, context: Context) {
        context.coordinator.parent = self

        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView, editor.string != text {
                editor.string = text
            }
        }
        if let editor = nsView.currentEditor() as? NSTextView {
            ChecksumNSTextField.disableSmartSubstitutions(on: editor)
        }

        if focusRequestToken != context.coordinator.lastHandledFocusToken {
            context.coordinator.lastHandledFocusToken = focusRequestToken
            Task { @MainActor [weak nsView] in
                guard let nsView, let window = nsView.window else {
                    return
                }
                if window.makeFirstResponder(nsView),
                   let editor = nsView.currentEditor() as? NSTextView {
                    ChecksumNSTextField.disableSmartSubstitutions(on: editor)
                }
            }
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ChecksumNSTextField,
        context: Context
    ) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let height = intrinsic.height > 0 ? intrinsic.height : 17
        let width = proposal.width ?? intrinsic.width
        return CGSize(width: max(width, 0), height: height)
    }
}

struct QuickSHAToneColors {
    let foreground: Color
    let background: Color
    let border: Color
}

enum QuickSHAPalette {
    static func tone(_ tone: VerdictTone, for colorScheme: ColorScheme) -> QuickSHAToneColors {
        switch tone {
        case .neutral:
            return QuickSHAToneColors(
                foreground: .secondary,
                background: Color(nsColor: .controlBackgroundColor),
                border: Color(nsColor: .separatorColor)
            )
        case .good:
            if colorScheme == .dark {
                return QuickSHAToneColors(
                    foreground: Color(red: 0.48, green: 0.90, blue: 0.62),
                    background: Color.green.opacity(0.18),
                    border: Color.green.opacity(0.45)
                )
            }
            return QuickSHAToneColors(
                foreground: Color(red: 0.086, green: 0.376, blue: 0.243),
                background: Color(red: 0.929, green: 0.969, blue: 0.941),
                border: Color(red: 0.745, green: 0.855, blue: 0.784)
            )
        case .bad:
            if colorScheme == .dark {
                return QuickSHAToneColors(
                    foreground: Color(red: 1.0, green: 0.56, blue: 0.58),
                    background: Color.red.opacity(0.18),
                    border: Color.red.opacity(0.45)
                )
            }
            return QuickSHAToneColors(
                foreground: Color(red: 0.612, green: 0.153, blue: 0.176),
                background: Color(red: 0.988, green: 0.941, blue: 0.945),
                border: Color(red: 0.902, green: 0.757, blue: 0.773)
            )
        }
    }

    static func warning(for colorScheme: ColorScheme) -> QuickSHAToneColors {
        if colorScheme == .dark {
            return QuickSHAToneColors(
                foreground: Color(red: 1.0, green: 0.78, blue: 0.42),
                background: Color.orange.opacity(0.16),
                border: Color.orange.opacity(0.45)
            )
        }
        return QuickSHAToneColors(
            foreground: Color(red: 0.471, green: 0.298, blue: 0.047),
            background: Color(red: 1.0, green: 0.973, blue: 0.933),
            border: Color(red: 0.906, green: 0.831, blue: 0.714)
        )
    }

    static func invalidFieldBorder(for colorScheme: ColorScheme) -> Color {
        if colorScheme == .dark {
            return Color(red: 1.0, green: 0.45, blue: 0.48)
        }
        return Color(red: 0.612, green: 0.153, blue: 0.176)
    }
}

struct VerificationWindowView: View {
    let model: VerificationWindowModel
    @FocusState private var focusedField: VerificationFocusField?
    @Environment(\.colorScheme) private var colorScheme

    private var expectedInputBinding: Binding<String> {
        Binding(
            get: { model.expectedInput },
            set: { model.updateExpectedInput($0) }
        )
    }

    private var isExpectedInvalid: Bool {
        model.verdict?.isInvalidInput ?? false
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                fileHeaderSection

                calculatedHashOrErrorSection

                expectedHashSection

                if let verdict = model.verdict {
                    verdictBanner(verdict)
                }

                Divider()
                    .padding(.top, 2)

                HomebrewLookupSectionView(model: model, focusedField: $focusedField)

                Text("A checksum match does not verify notarization or mean the file is safe.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .accessibilityIdentifier("scopeDisclaimer")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            focusedField = .fileHeading
            model.announceInitialErrorIfNeeded()
        }
        .onChange(of: model.expectedFocusTrigger) { _, _ in
            focusedField = nil
        }
    }

    private var fileHeaderSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: model.iconPath))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)

                Text(model.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
            .focusable()
            .focused($focusedField, equals: .fileHeading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("openedFileHeading")
            .accessibilityLabel("Opened file: \(model.displayName)")
            .accessibilityAddTraits(.isHeader)

            if let skippedNote = model.skippedItemsNote {
                Text(skippedNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("skippedItemsNote")
            }
        }
    }

    @ViewBuilder
    private var calculatedHashOrErrorSection: some View {
        switch model.hashState {
        case .calculating(_, let progress):
            VStack(alignment: .leading, spacing: 5) {
                Text("Calculated SHA-256")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)

                    Text("Calculating…")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let fraction = progress?.fractionCompleted, fraction > 0, fraction < 1 {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("calculatedHashValue")
                .accessibilityLabel("Calculated SHA-256: Calculating")
            }

        case .ready(let digest, _):
            VStack(alignment: .leading, spacing: 5) {
                Text("Calculated SHA-256")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(digest)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    .accessibilityIdentifier("calculatedHashValue")
                    .accessibilityLabel("Calculated SHA-256: \(digest)")
            }

        case .changedDuringHashing:
            fileWarningCard(
                title: "File changed while calculating SHA-256.",
                detail: "The file was modified or replaced before hashing finished. Recalculate to verify the current file on disk.",
                identifier: "fileChangedWarningCard"
            )

        case .failed(let error):
            fileWarningCard(
                title: error.localizedMessage,
                detail: nil,
                identifier: "fileErrorCard"
            )
        }
    }

    private func fileWarningCard(title: String, detail: String?, identifier: String) -> some View {
        let style = QuickSHAPalette.warning(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(style.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button("Recalculate") {
                model.recalculate()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("recalculateButton")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(style.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(style.border, lineWidth: 1)
        )
        .accessibilityIdentifier(identifier)
    }

    private var expectedHashSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Expected SHA-256")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)

            PlainChecksumTextField(
                text: expectedInputBinding,
                placeholder: "Paste a 64-character hex checksum",
                focusRequestToken: model.expectedFocusTrigger
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isExpectedInvalid
                            ? QuickSHAPalette.invalidFieldBorder(for: colorScheme)
                            : Color(nsColor: .separatorColor),
                        lineWidth: isExpectedInvalid ? 1.5 : 1
                    )
            )

            if let sourceNote = model.expectedSourceNote, !sourceNote.isEmpty {
                Text(sourceNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("expectedSourceNote")
            }
        }
    }

    private func verdictBanner(_ verdict: ComparisonVerdict) -> some View {
        let style = QuickSHAPalette.tone(verdict.tone, for: colorScheme)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verdict.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: true, vertical: false)

                Text(verdict.detail)
                    .font(.caption)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(verdict.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verdict.detail)
                    .font(.caption)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(style.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(style.border, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("verdictBanner")
        .accessibilityLabel("\(verdict.label). \(verdict.detail)")
    }
}
