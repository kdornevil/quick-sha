import Foundation

public enum HomebrewVariationResolver {
    private struct RawTuple: Hashable {
        let url: String?
        let version: String?
        let sha256: String?
    }

    public static func resolveCandidates(for cask: HomebrewCask) -> [HomebrewResolvedCandidate] {
        let topTuple = RawTuple(url: cask.url, version: cask.version, sha256: cask.sha256)

        var order: [RawTuple] = [topTuple]
        var coverage: [RawTuple: (hasArm64: Bool, hasIntel: Bool)] = [
            topTuple: (hasArm64: true, hasIntel: false)
        ]

        var hasDifferingIntelOverride = false

        for key in cask.variations.keys.sorted() {
            let lowerKey = key.lowercased()
            // Discard all Linux entries
            if lowerKey.hasSuffix("_linux") {
                continue
            }

            guard let variation = cask.variations[key] else {
                continue
            }

            let resolvedTuple = RawTuple(
                url: variation.url.resolve(inheriting: cask.url),
                version: variation.version.resolve(inheriting: cask.version),
                sha256: variation.sha256.resolve(inheriting: cask.sha256)
            )

            if coverage[resolvedTuple] == nil {
                order.append(resolvedTuple)
                coverage[resolvedTuple] = (hasArm64: false, hasIntel: false)
            }

            if lowerKey.hasPrefix("arm64_") {
                coverage[resolvedTuple]?.hasArm64 = true
            } else {
                coverage[resolvedTuple]?.hasIntel = true
                if resolvedTuple != topTuple {
                    hasDifferingIntelOverride = true
                }
            }
        }

        // Top-level covers Intel too unless an unprefixed macOS override specifies a different tuple
        if !hasDifferingIntelOverride {
            coverage[topTuple]?.hasIntel = true
        }

        return order.map { tuple in
            let archFlags = coverage[tuple] ?? (hasArm64: true, hasIntel: false)
            let architecture: HomebrewArchitecture
            if archFlags.hasArm64 && archFlags.hasIntel {
                architecture = .universal
            } else if archFlags.hasArm64 {
                architecture = .appleSilicon
            } else {
                architecture = .intel
            }

            let parsedArtifact = parseArtifactFilename(from: tuple.url)
            return HomebrewResolvedCandidate(
                url: tuple.url,
                version: tuple.version,
                sha256: tuple.sha256,
                architecture: architecture,
                decodedArtifactFilename: parsedArtifact.filename,
                recognizedExtension: parsedArtifact.recognizedExtension
            )
        }
    }

    internal static func parseArtifactFilename(from urlString: String?) -> (filename: String?, recognizedExtension: String?) {
        guard let urlString, !urlString.isEmpty else {
            return (nil, nil)
        }
        guard let components = URLComponents(string: urlString) else {
            return (nil, nil)
        }

        let encodedPath = components.percentEncodedPath
        guard !encodedPath.isEmpty, !encodedPath.hasSuffix("/") else {
            return (nil, nil)
        }

        let lastSegment: String
        if let slashIndex = encodedPath.lastIndex(of: "/") {
            lastSegment = String(encodedPath[encodedPath.index(after: slashIndex)...])
        } else {
            lastSegment = encodedPath
        }

        guard !lastSegment.isEmpty, lastSegment != ".", lastSegment != ".." else {
            return (nil, nil)
        }

        guard case .success(let decoded) = QuickSHAURLParser.strictPercentDecode(lastSegment) else {
            return (nil, nil)
        }
        guard !decoded.isEmpty, !decoded.contains("/"), !decoded.utf8.contains(0) else {
            return (nil, nil)
        }

        let stripped = FilenameAppNameGuesser.stripRecognizedExtension(from: decoded)
        guard let ext = stripped.extension, !stripped.stem.isEmpty else {
            return (decoded, nil)
        }

        return (decoded, ext)
    }
}

public enum HomebrewArtifactMatcher {
    private static let leadingBoundaryChars: Set<Character> = ["-", "_", ".", " ", "(", "["]
    private static let trailingBoundaryChars: Set<Character> = ["-", "_", ".", " ", ")", "]"]

    private static let allowedPostVersionTokens: Set<String> = [
        "arm64", "aarch64", "x86_64", "x86-64", "x64", "amd64",
        "intel", "intel64", "universal", "universal2",
        "mac", "macos", "osx", "darwin", "apple", "silicon",
        "applesilicon", "apple-silicon", "apple_silicon", "app"
    ]

    public static func match(cask: HomebrewCask, localFilename: String) -> HomebrewMatchOutcome {
        let displayName = cask.primaryDisplayName

        if cask.hasMalformedMacOSVariation {
            return .unconfirmed(
                caskDisplayName: displayName,
                token: cask.token,
                reason: .ambiguousVariants
            )
        }

        let hasInvalidMacOSVariationURL = cask.variations.contains { key, variation in
            !key.lowercased().hasSuffix("_linux") && variation.url == .nullOrInvalid
        }
        if hasInvalidMacOSVariationURL {
            return .unconfirmed(
                caskDisplayName: displayName,
                token: cask.token,
                reason: .ambiguousVariants
            )
        }

        let candidates = HomebrewVariationResolver.resolveCandidates(for: cask)

        // Rule 3: Exact case-insensitive decoded basename with a recognized download extension
        let filenameMatches = candidates.filter { candidate in
            guard let artifactName = candidate.decodedArtifactFilename,
                  candidate.recognizedExtension != nil else {
                return false
            }
            return artifactName.caseInsensitiveCompare(localFilename) == .orderedSame
        }

        if !filenameMatches.isEmpty {
            return evaluateMatchedFilenameCandidates(
                filenameMatches,
                cask: cask,
                displayName: displayName,
                localFilename: localFilename
            )
        }

        // No candidate's decoded artifact filename matched localFilename:
        // classify the concrete reason why the cask cannot confirm this artifact.
        let reason = classifyNonMatchingReason(
            candidates: candidates,
            cask: cask,
            localFilename: localFilename
        )
        return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: reason)
    }

    private static func evaluateMatchedFilenameCandidates(
        _ matches: [HomebrewResolvedCandidate],
        cask: HomebrewCask,
        displayName: String,
        localFilename: String
    ) -> HomebrewMatchOutcome {
        // Rule 1: Every matching candidate must carry a valid 64-char hex SHA-256
        var validHashes: Set<String> = []
        var anyInvalidHash = false

        for candidate in matches {
            if let sha = candidate.sha256,
               case .valid(let normalized) = ChecksumValidator.normalize(sha) {
                validHashes.insert(normalized)
            } else {
                anyInvalidHash = true
            }
        }

        if validHashes.isEmpty {
            return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: .noCheck)
        }

        // Rule 4: Single unique SHA-256 across all macOS variants matching this decoded filename
        if validHashes.count > 1 || anyInvalidHash {
            return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: .ambiguousVariants)
        }

        // Rule 2: Pinned non-empty, non-"latest" version on all matching variants
        var versions: Set<String> = []
        for candidate in matches {
            guard let version = candidate.version?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !version.isEmpty,
                  version.lowercased() != "latest" else {
                return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: .unversionedCask)
            }
            versions.insert(version)
        }

        if versions.count > 1 {
            return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: .ambiguousVariants)
        }

        guard let confirmedSHA = validHashes.first,
              let confirmedVersion = versions.first,
              let representative = matches.first,
              let recognizedExtension = representative.recognizedExtension,
              let artifactFilename = representative.decodedArtifactFilename else {
            return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: .opaqueURL)
        }

        // Rule 5: Conservative version-token boundary & comma-version/build agreement
        let localStem = FilenameAppNameGuesser.stripRecognizedExtension(from: localFilename).stem
        if let versionFailure = validateVersionAgreement(
            homebrewVersion: confirmedVersion,
            localStem: localStem,
            localFilename: localFilename
        ) {
            return .unconfirmed(caskDisplayName: displayName, token: cask.token, reason: versionFailure)
        }

        let mergedArch = mergeArchitectures(matches.map(\.architecture))
        let fileType = fileTypeDescription(forExtension: recognizedExtension)
        let variantDescription = "\(fileType) · \(mergedArch.displayLabel)"
        let sourceDisplay = "formulae.brew.sh/api/cask/\(cask.token).json"
        let sourceNote: String
        if mergedArch == .universal {
            sourceNote = "From Homebrew · \(displayName) \(confirmedVersion) · \(fileType)"
        } else {
            sourceNote = "From Homebrew · \(displayName) \(confirmedVersion) · \(fileType) · \(mergedArch.displayLabel)"
        }

        return .confirmed(
            HomebrewConfirmedResult(
                displayName: displayName,
                token: cask.token,
                version: confirmedVersion,
                fileTypeDescription: fileType,
                architecture: mergedArch,
                variantDescription: variantDescription,
                artifactFilename: artifactFilename,
                sourceDisplay: sourceDisplay,
                sha256: confirmedSHA,
                sourceNote: sourceNote
            )
        )
    }

    private static func classifyNonMatchingReason(
        candidates: [HomebrewResolvedCandidate],
        cask: HomebrewCask,
        localFilename: String
    ) -> HomebrewUnconfirmedReason {
        let hasAnyValidSHA = candidates.contains { candidate in
            guard let sha = candidate.sha256 else { return false }
            if case .valid = ChecksumValidator.normalize(sha) {
                return true
            }
            return false
        }
        if !hasAnyValidSHA {
            return .noCheck
        }

        let pinnedVersions = candidates.compactMap { candidate -> String? in
            guard let v = candidate.version?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !v.isEmpty,
                  v.lowercased() != "latest" else {
                return nil
            }
            return v
        }
        if pinnedVersions.isEmpty {
            return .unversionedCask
        }

        let hasAnyConcreteArtifact = candidates.contains { $0.recognizedExtension != nil }
        if !hasAnyConcreteArtifact {
            return .opaqueURL
        }

        let primaryVersion = pinnedVersions[0]
        let localStem = FilenameAppNameGuesser.stripRecognizedExtension(from: localFilename).stem
        let versionMatches = validateVersionAgreement(
            homebrewVersion: primaryVersion,
            localStem: localStem,
            localFilename: localFilename
        ) == nil

        if !versionMatches && filenameResemblesCask(localFilename: localFilename, cask: cask) {
            return .versionMismatch(homebrewVersion: primaryVersion, localFilename: localFilename)
        }

        return .artifactMismatch(homebrewVersion: primaryVersion, localFilename: localFilename)
    }

    private static func filenameResemblesCask(localFilename: String, cask: HomebrewCask) -> Bool {
        let guessNorm = normalizeComparisonKey(FilenameAppNameGuesser.guess(fromFilename: localFilename))
        guard !guessNorm.isEmpty else { return false }

        var caskKeys: [String] = [normalizeComparisonKey(cask.token)]
        caskKeys.append(contentsOf: cask.name.map(normalizeComparisonKey))
        caskKeys.append(contentsOf: cask.oldTokens.map(normalizeComparisonKey))

        return caskKeys.contains { key in
            !key.isEmpty && (key == guessNorm || key.contains(guessNorm) || guessNorm.contains(key))
        }
    }

    private static func normalizeComparisonKey(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func mergeArchitectures(_ architectures: [HomebrewArchitecture]) -> HomebrewArchitecture {
        var hasArm64 = false
        var hasIntel = false
        for arch in architectures {
            switch arch {
            case .universal:
                return .universal
            case .appleSilicon:
                hasArm64 = true
            case .intel:
                hasIntel = true
            }
        }
        if hasArm64 && hasIntel {
            return .universal
        }
        return hasArm64 ? .appleSilicon : .intel
    }

    internal static func fileTypeDescription(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case ".dmg":
            return "macOS disk image (.dmg)"
        case ".pkg":
            return "macOS installer package (.pkg)"
        case ".app.zip":
            return "ZIP archive (.app.zip)"
        case ".zip":
            return "ZIP archive (.zip)"
        case ".tar.gz":
            return "Compressed archive (.tar.gz)"
        case ".tgz":
            return "Compressed archive (.tgz)"
        case ".tar.bz2":
            return "Compressed archive (.tar.bz2)"
        case ".tbz":
            return "Compressed archive (.tbz)"
        case ".tbz2":
            return "Compressed archive (.tbz2)"
        case ".tar.xz":
            return "Compressed archive (.tar.xz)"
        case ".xz":
            return "Compressed archive (.xz)"
        case ".iso":
            return "Disk image (.iso)"
        default:
            return "Download archive (\(ext))"
        }
    }

    // MARK: - Rule 5: Explicit version-token boundary and comma-version/build validation

    internal static func validateVersionAgreement(
        homebrewVersion: String,
        localStem: String,
        localFilename: String
    ) -> HomebrewUnconfirmedReason? {
        let parts = homebrewVersion.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let marketing = parts.first, !marketing.isEmpty else {
            return .unversionedCask
        }

        let hasAnyDigitInStem = localStem.unicodeScalars.contains { $0.isASCII && CharacterSet.decimalDigits.contains($0) }

        // Simple version (no comma)
        if parts.count == 1 {
            let matches = findBoundaryMatches(of: marketing, in: localStem, allowCommaTrailing: false, allowDigitAfterDot: false)
            if !matches.isEmpty {
                return nil
            }
            if !hasAnyDigitInStem {
                return .versionNotInFilename(homebrewVersion: homebrewVersion, localFilename: localFilename)
            }
            return .versionMismatch(homebrewVersion: homebrewVersion, localFilename: localFilename)
        }

        // Comma-separated version: marketing,build1[,build2...]
        let buildComponents = Array(parts.dropFirst()).filter { !$0.isEmpty }
        let buildComponentsLower = Set(buildComponents.map { $0.lowercased() })
        let joinedBuilds = Set([",", "-", "_", "."].map { buildComponents.joined(separator: $0).lowercased() })

        // First check full-version forms (e.g. "1.2.3,456", "1.2.3-456", "1.2.3_456", "1.2.3.456")
        let fullForms = [",", "-", "_", "."].map { parts.joined(separator: $0) }
        for fullForm in fullForms {
            let fullMatches = findBoundaryMatches(of: fullForm, in: localStem, allowCommaTrailing: false, allowDigitAfterDot: false)
            for range in fullMatches {
                let suffix = String(localStem[range.upperBound...])
                if !hasBuildConflict(inPostVersionSuffix: suffix, allowedBuildTokens: buildComponentsLower.union(joinedBuilds)) {
                    return nil
                }
            }
        }

        // Next check marketing version at exact boundaries (allowing ',' or '.' before checking post-marketing tokens)
        let marketingMatches = findBoundaryMatches(of: marketing, in: localStem, allowCommaTrailing: true, allowDigitAfterDot: true)
        if marketingMatches.isEmpty {
            if !hasAnyDigitInStem {
                return .versionNotInFilename(homebrewVersion: homebrewVersion, localFilename: localFilename)
            }
            return .versionMismatch(homebrewVersion: homebrewVersion, localFilename: localFilename)
        }

        // Only tokens AFTER the matched marketing token are checked for build conflicts.
        let allowedBuilds = buildComponentsLower.union(joinedBuilds)
        for range in marketingMatches {
            let suffix = String(localStem[range.upperBound...])
            if !hasBuildConflict(inPostVersionSuffix: suffix, allowedBuildTokens: allowedBuilds) {
                return nil
            }
        }

        return .buildMismatch(homebrewVersion: homebrewVersion, localFilename: localFilename)
    }

    private static func findBoundaryMatches(
        of token: String,
        in stem: String,
        allowCommaTrailing: Bool,
        allowDigitAfterDot: Bool
    ) -> [Range<String.Index>] {
        guard !token.isEmpty else { return [] }
        var results: [Range<String.Index>] = []
        var searchStart = stem.startIndex

        while searchStart < stem.endIndex,
              let range = stem.range(
                  of: token,
                  options: [.caseInsensitive],
                  range: searchStart..<stem.endIndex
              ) {
            if isValidLeadingBoundary(at: range.lowerBound, in: stem)
                && isValidTrailingBoundary(
                    at: range.upperBound,
                    in: stem,
                    allowCommaTrailing: allowCommaTrailing,
                    allowDigitAfterDot: allowDigitAfterDot
                ) {
                results.append(range)
            }
            searchStart = stem.index(after: range.lowerBound)
        }

        return results
    }

    private static func isValidLeadingBoundary(at index: String.Index, in text: String) -> Bool {
        if index == text.startIndex {
            return true
        }
        let prevIndex = text.index(before: index)
        let prevChar = text[prevIndex]

        if prevChar == "v" || prevChar == "V" {
            if prevIndex == text.startIndex {
                return true
            }
            let beforeVIndex = text.index(before: prevIndex)
            let beforeV = text[beforeVIndex]
            return isLeadingDelimiter(beforeV, at: beforeVIndex, in: text)
        }

        return isLeadingDelimiter(prevChar, at: prevIndex, in: text)
    }

    private static func isLeadingDelimiter(_ char: Character, at index: String.Index, in text: String) -> Bool {
        guard leadingBoundaryChars.contains(char) else {
            return false
        }
        if char == ".", index > text.startIndex {
            let beforeDot = text[text.index(before: index)]
            if beforeDot.isASCII && beforeDot.isNumber {
                return false
            }
        }
        return true
    }

    private static func isValidTrailingBoundary(
        at index: String.Index,
        in text: String,
        allowCommaTrailing: Bool,
        allowDigitAfterDot: Bool
    ) -> Bool {
        if index == text.endIndex {
            return true
        }
        let nextChar = text[index]
        if allowCommaTrailing && nextChar == "," {
            return true
        }
        guard trailingBoundaryChars.contains(nextChar) else {
            return false
        }
        if nextChar == ".", !allowDigitAfterDot {
            let afterDotIndex = text.index(after: index)
            if afterDotIndex < text.endIndex {
                let afterDot = text[afterDotIndex]
                if afterDot.isASCII && afterDot.isNumber {
                    return false
                }
            }
        }
        return true
    }

    private static func hasBuildConflict(
        inPostVersionSuffix suffix: String,
        allowedBuildTokens: Set<String>
    ) -> Bool {
        let tokens = tokenizePostVersionSuffix(suffix)
        for token in tokens {
            let lower = token.lowercased()
            if allowedPostVersionTokens.contains(lower) {
                continue
            }
            if allowedBuildTokens.contains(lower) {
                continue
            }
            // Any remaining numeric or build-like token that doesn't match the build is a conflict.
            if lower.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.decimalDigits.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func tokenizePostVersionSuffix(_ suffix: String) -> [String] {
        // Protect multi-segment known arch tokens so x86_64 isn't split into "x86" and "64".
        var protected = suffix
        let protectedMap: [(pattern: String, placeholder: String)] = [
            ("x86_64", "X86SIXTYFOURTOKEN"),
            ("x86-64", "X86DASHSIXTYFOURTOKEN"),
            ("apple_silicon", "APPLESILICONUNDERSCORETOKEN"),
            ("apple-silicon", "APPLESILICONDASHTOKEN")
        ]
        for entry in protectedMap {
            protected = protected.replacingOccurrences(
                of: entry.pattern,
                with: entry.placeholder,
                options: [.caseInsensitive]
            )
        }

        let delimiters = CharacterSet(charactersIn: "-_. ()[],")
        let rawTokens = protected.components(separatedBy: delimiters).filter { !$0.isEmpty }

        return rawTokens.map { token in
            switch token {
            case "X86SIXTYFOURTOKEN": return "x86_64"
            case "X86DASHSIXTYFOURTOKEN": return "x86-64"
            case "APPLESILICONUNDERSCORETOKEN": return "apple_silicon"
            case "APPLESILICONDASHTOKEN": return "apple-silicon"
            default: return token
            }
        }
    }
}
