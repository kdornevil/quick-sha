import QuickSHACore
import Testing

@Suite("ChecksumValidator and ChecksumComparator")
struct ChecksumComparatorTests {
    private let sampleDigest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    private let differentDigest = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
    private let sampleSnapshot = FileIdentitySnapshot(
        device: 1,
        inode: 42,
        fileSize: 1024,
        modificationSeconds: 1_700_000_000,
        modificationNanoseconds: 123_456
    )

    @Test("Validator trims whitespace/newlines and normalizes mixed-case 64-char hex")
    func validatorNormalization() {
        #expect(ChecksumValidator.normalize("") == .empty)
        #expect(ChecksumValidator.normalize("   \n\t  ") == .empty)
        #expect(
            ChecksumValidator.normalize("  \n\(sampleDigest.uppercased())\t\n ")
                == .valid(normalizedLowercase: sampleDigest)
        )
        #expect(ChecksumValidator.normalize(String(sampleDigest.prefix(63))) == .invalidFormat)
        #expect(ChecksumValidator.normalize(sampleDigest + "a") == .invalidFormat)
        #expect(ChecksumValidator.normalize(String(repeating: "g", count: 64)) == .invalidFormat)
        // Non-ASCII digits must fail
        #expect(ChecksumValidator.normalize(String(repeating: "０", count: 64)) == .invalidFormat)
    }

    @Test("All 6 active verdict states match exact spec copy and tones")
    func allSixVerdictStates() {
        let calculating = FileHashState.calculating(snapshot: nil, progress: nil)
        let ready = FileHashState.ready(digest: sampleDigest, snapshot: sampleSnapshot)

        // 1. Empty expected + hash in progress
        #expect(
            ChecksumComparator.evaluate(hashState: calculating, expectedInput: "  ")
                == ComparisonVerdict(
                    tone: .neutral,
                    label: "Not compared",
                    detail: "Waiting for the file's SHA-256.",
                    isInvalidInput: false
                )
        )

        // 2. Empty expected + hash ready
        #expect(
            ChecksumComparator.evaluate(hashState: ready, expectedInput: "")
                == ComparisonVerdict(
                    tone: .neutral,
                    label: "Not compared",
                    detail: "Paste or find an expected SHA-256.",
                    isInvalidInput: false
                )
        )

        // 3. Invalid non-empty input (both while calculating and ready)
        let expectedInvalid = ComparisonVerdict(
            tone: .bad,
            label: "Not compared",
            detail: "Enter exactly 64 hexadecimal characters (0–9, A–F).",
            isInvalidInput: true
        )
        #expect(ChecksumComparator.evaluate(hashState: calculating, expectedInput: "not-hex") == expectedInvalid)
        #expect(ChecksumComparator.evaluate(hashState: ready, expectedInput: "abc123") == expectedInvalid)

        // 4. Valid 64-char hex + hash still in progress
        #expect(
            ChecksumComparator.evaluate(hashState: calculating, expectedInput: sampleDigest.uppercased())
                == ComparisonVerdict(
                    tone: .neutral,
                    label: "Not compared",
                    detail: "Waiting for the file's SHA-256.",
                    isInvalidInput: false
                )
        )

        // 5. Valid 64-char hex + matches (case-insensitive + trimmed)
        #expect(
            ChecksumComparator.evaluate(hashState: ready, expectedInput: "  \(sampleDigest.uppercased())\n")
                == ComparisonVerdict(
                    tone: .good,
                    label: "Checksum matches",
                    detail: "The two SHA-256 values are identical.",
                    isInvalidInput: false
                )
        )

        // 6. Valid 64-char hex + differs
        #expect(
            ChecksumComparator.evaluate(hashState: ready, expectedInput: differentDigest)
                == ComparisonVerdict(
                    tone: .bad,
                    label: "Checksum does not match",
                    detail: "Check the expected value for this exact file.",
                    isInvalidInput: false
                )
        )
    }

    @Test("Verdict is suppressed on file errors and mid-hash modification")
    func verdictSuppression() {
        #expect(ChecksumComparator.evaluate(hashState: .changedDuringHashing, expectedInput: sampleDigest) == nil)
        #expect(ChecksumComparator.evaluate(hashState: .failed(.fileNotFound), expectedInput: sampleDigest) == nil)
        #expect(ChecksumComparator.evaluate(hashState: .failed(.isDirectoryOrPackage), expectedInput: "bad") == nil)
    }
}
