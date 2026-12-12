import Foundation

public enum FilenameAppNameGuesser {
    /// Recognized download archive/installer extensions, ordered longest-first.
    internal static let recognizedExtensions: [String] = [
        ".app.zip",
        ".tar.bz2",
        ".tar.gz",
        ".tar.xz",
        ".tbz2",
        ".dmg",
        ".pkg",
        ".zip",
        ".tgz",
        ".tbz",
        ".iso",
        ".xz"
    ]

    private static let trailingQualifierTokens: Set<String> = [
        "arm64", "aarch64", "x86_64", "x86-64", "x64", "amd64",
        "intel", "intel64", "universal", "universal2",
        "mac", "macos", "osx", "darwin", "apple", "silicon",
        "applesilicon", "apple-silicon", "apple_silicon",
        "installer", "setup", "release", "stable", "signed", "notarized", "app"
    ]

    private static let compoundSuffixes: [String] = [
        "apple-silicon",
        "apple_silicon",
        "x86_64",
        "x86-64"
    ]

    public static func guess(fromFilename filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }

        let baseName = URL(fileURLWithPath: trimmed).lastPathComponent
        let stem = stripRecognizedExtension(from: baseName).stem
        guard !stem.isEmpty else {
            return baseName
        }

        var working = stem
        var changed = true

        while changed {
            changed = false
            working = working.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))

            // Peel parenthesized or bracketed trailing qualifiers/versions like "App (arm64)" or "App [1.2.3]"
            if let stripped = peelTrailingGroupedQualifier(from: working), !stripped.isEmpty {
                working = stripped
                changed = true
                continue
            }

            // Peel compound suffixes like "-x86_64", "_x86_64", "-apple-silicon"
            if let stripped = peelCompoundSuffix(from: working), !stripped.isEmpty {
                working = stripped
                changed = true
                continue
            }

            // Peel underscore-delimited versions like "-3_5_0" or "_3_5_0"
            if let stripped = peelUnderscoreVersionSuffix(from: working), !stripped.isEmpty {
                working = stripped
                changed = true
                continue
            }

            // Peel a single trailing separator + token if it is a version, prerelease, build, or arch/platform tag
            if let stripped = peelTrailingToken(from: working), !stripped.isEmpty {
                working = stripped
                changed = true
                continue
            }
        }

        let cleaned = working
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_."))
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")

        return cleaned.isEmpty ? stem : cleaned
    }

    internal static func stripRecognizedExtension(from filename: String) -> (stem: String, extension: String?) {
        let lower = filename.lowercased()
        for ext in recognizedExtensions {
            if lower.hasSuffix(ext) && filename.count > ext.count {
                let endIndex = filename.index(filename.endIndex, offsetBy: -ext.count)
                return (String(filename[..<endIndex]), ext)
            }
        }
        return (filename, nil)
    }

    private static func peelTrailingGroupedQualifier(from text: String) -> String? {
        let pairs: [(Character, Character)] = [("(", ")"), ("[", "]")]
        for (open, close) in pairs {
            guard text.last == close,
                  let openIndex = text.lastIndex(of: open),
                  openIndex > text.startIndex else {
                continue
            }
            let inner = String(text[text.index(after: openIndex)..<text.index(before: text.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            let prefix = String(text[..<openIndex]).trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
            guard !prefix.isEmpty else { continue }
            if isRemovableToken(inner) {
                return prefix
            }
        }
        return nil
    }

    private static func peelCompoundSuffix(from text: String) -> String? {
        let lower = text.lowercased()
        for suffix in compoundSuffixes {
            guard lower.hasSuffix(suffix), text.count > suffix.count else { continue }
            let suffixStart = text.index(text.endIndex, offsetBy: -suffix.count)
            let sepIndex = text.index(before: suffixStart)
            let sep = text[sepIndex]
            if sep == "-" || sep == "_" || sep == " " || sep == "." {
                let prefix = String(text[..<sepIndex])
                if !prefix.isEmpty {
                    return prefix
                }
            }
        }
        return nil
    }

    private static func peelUnderscoreVersionSuffix(from text: String) -> String? {
        // Matches trailing separators followed by v?digits_digits(_digits)*
        guard let regex = try? NSRegularExpression(pattern: #"[-_ .][vV]?\d+(?:_\d+)+$"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text),
              swiftRange.lowerBound > text.startIndex else {
            return nil
        }
        return String(text[..<swiftRange.lowerBound])
    }

    private static func peelTrailingToken(from text: String) -> String? {
        // First try splitting on '-', '_', or ' ' (preserving dot-versions like "5.2.3" as one token)
        if let sepIndex = text.lastIndex(where: { $0 == "-" || $0 == "_" || $0 == " " }),
           sepIndex > text.startIndex {
            let token = String(text[text.index(after: sepIndex)...])
            let prefix = String(text[..<sepIndex])
            if !prefix.isEmpty && isRemovableToken(token) {
                return prefix
            }
        }

        // Next try peeling a dot-preceded version token like "App.1.2.3" or "App.v1.2.3"
        // only when the character before the dot is not a digit (so "1.2.3" isn't split into "1").
        if let regex = try? NSRegularExpression(pattern: #"\.[vV]?\d+(?:\.\d+)+$"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let swiftRange = Range(match.range, in: text),
               swiftRange.lowerBound > text.startIndex {
                let prevChar = text[text.index(before: swiftRange.lowerBound)]
                if !prevChar.isASCII || !prevChar.isNumber {
                    return String(text[..<swiftRange.lowerBound])
                }
            }
        }

        return nil
    }

    private static func isRemovableToken(_ token: String) -> Bool {
        let lower = token.lowercased()
        if lower.isEmpty {
            return false
        }
        if trailingQualifierTokens.contains(lower) {
            return true
        }
        // Version numbers: 5.2.3, v1.2.0, 162.0, 1.2.3,456, 2024.1.2, v2, r12, b45, rc1, beta.1, alpha2
        let patterns = [
            #"^[vV]?\d+(?:\.\d+)+(?:[,+]\w+)?$"#,
            #"^[vV]\d+$"#,
            #"^\d{2,}$"#,
            #"^(?:alpha|beta|rc|pre|dev|nightly|build|rev)[._-]?\d*$"#,
            #"^[br]\d+$"#
        ]
        let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: lower, range: range) != nil {
                return true
            }
        }
        return false
    }
}
