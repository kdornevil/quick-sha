import Foundation

public enum ChecksumValidation: Sendable, Equatable {
    case empty
    case valid(normalizedLowercase: String)
    case invalidFormat
}

public enum ChecksumValidator {
    public static func normalize(_ input: String) -> ChecksumValidation {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .empty
        }
        guard trimmed.utf8.count == 64 else {
            return .invalidFormat
        }
        for byte in trimmed.utf8 {
            let isDigit = byte >= 0x30 && byte <= 0x39
            let isUpperHex = byte >= 0x41 && byte <= 0x46
            let isLowerHex = byte >= 0x61 && byte <= 0x66
            if !isDigit && !isUpperHex && !isLowerHex {
                return .invalidFormat
            }
        }
        return .valid(normalizedLowercase: trimmed.lowercased())
    }
}

public enum FileHashState: Sendable, Equatable {
    case calculating(snapshot: FileIdentitySnapshot?, progress: HashProgress?)
    case ready(digest: String, snapshot: FileIdentitySnapshot)
    case changedDuringHashing
    case failed(FileTargetError)
}

public enum VerdictTone: Sendable, Equatable {
    case neutral
    case good
    case bad
}

public struct ComparisonVerdict: Sendable, Equatable {
    public let tone: VerdictTone
    public let label: String
    public let detail: String
    public let isInvalidInput: Bool

    public init(tone: VerdictTone, label: String, detail: String, isInvalidInput: Bool) {
        self.tone = tone
        self.label = label
        self.detail = detail
        self.isInvalidInput = isInvalidInput
    }
}

public enum ChecksumComparator {
    public static func evaluate(
        hashState: FileHashState,
        expectedInput: String
    ) -> ComparisonVerdict? {
        switch hashState {
        case .changedDuringHashing, .failed:
            return nil
        case .calculating:
            switch ChecksumValidator.normalize(expectedInput) {
            case .empty, .valid:
                return ComparisonVerdict(
                    tone: .neutral,
                    label: "Not compared",
                    detail: "Waiting for the file's SHA-256.",
                    isInvalidInput: false
                )
            case .invalidFormat:
                return ComparisonVerdict(
                    tone: .bad,
                    label: "Not compared",
                    detail: "Enter exactly 64 hexadecimal characters (0–9, A–F).",
                    isInvalidInput: true
                )
            }
        case .ready(let digest, _):
            switch ChecksumValidator.normalize(expectedInput) {
            case .empty:
                return ComparisonVerdict(
                    tone: .neutral,
                    label: "Not compared",
                    detail: "Paste or find an expected SHA-256.",
                    isInvalidInput: false
                )
            case .invalidFormat:
                return ComparisonVerdict(
                    tone: .bad,
                    label: "Not compared",
                    detail: "Enter exactly 64 hexadecimal characters (0–9, A–F).",
                    isInvalidInput: true
                )
            case .valid(let expected):
                if expected == digest.lowercased() {
                    return ComparisonVerdict(
                        tone: .good,
                        label: "Checksum matches",
                        detail: "The two SHA-256 values are identical.",
                        isInvalidInput: false
                    )
                } else {
                    return ComparisonVerdict(
                        tone: .bad,
                        label: "Checksum does not match",
                        detail: "Check the expected value for this exact file.",
                        isInvalidInput: false
                    )
                }
            }
        }
    }
}
