import Foundation

public struct QuickSHARequest: Sendable, Equatable {
    public let rawPath: String
    public let extraCount: Int

    public init(rawPath: String, extraCount: Int = 0) {
        self.rawPath = rawPath
        self.extraCount = extraCount
    }
}

public enum QuickSHAURLError: Error, Sendable, Equatable {
    case invalidURL
    case invalidScheme
    case invalidHost
    case unexpectedAuthorityComponents
    case invalidPath
    case unexpectedFragment
    case missingQuery
    case malformedQuerySegment
    case invalidPercentEncoding
    case invalidUTF8
    case unknownParameter(String)
    case duplicateParameter(String)
    case missingPathParameter
    case nonAbsolutePath
    case nulByteInPath
    case invalidExtraCount
}

public enum QuickSHAURLParser {
    public static let maxExtraCount = 10_000

    public static func parse(urlString: String) -> Result<QuickSHARequest, QuickSHAURLError> {
        guard !urlString.isEmpty else {
            return .failure(.invalidURL)
        }
        guard let url = URL(string: urlString, encodingInvalidCharacters: false) else {
            // Check whether the string matches the expected prefix with an invalid percent escape
            // in the query so callers get a precise diagnostic while still failing closed.
            if let queryStart = urlString.firstIndex(of: "?") {
                let prefix = String(urlString[..<queryStart])
                if prefix == "quicksha://verify" || prefix == "quicksha://verify/" {
                    let queryPart = String(urlString[urlString.index(after: queryStart)...])
                    if !queryPart.contains("#") && containsInvalidPercentEscape(queryPart) {
                        return .failure(.invalidPercentEncoding)
                    }
                }
            }
            return .failure(.invalidURL)
        }
        return parse(url)
    }

    public static func parse(_ url: URL) -> Result<QuickSHARequest, QuickSHAURLError> {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.invalidURL)
        }

        // Exact scheme "quicksha"
        guard let scheme = components.scheme, scheme == "quicksha" else {
            return .failure(.invalidScheme)
        }

        // Check for user, password, or port (including empty '@' or ':' in raw authority)
        if components.percentEncodedUser != nil
            || components.percentEncodedPassword != nil
            || components.port != nil {
            return .failure(.unexpectedAuthorityComponents)
        }

        let absolute = url.absoluteString
        guard absolute.hasPrefix("quicksha://") else {
            return .failure(.invalidHost)
        }
        let afterScheme = absolute.dropFirst("quicksha://".count)
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let rawAuthority = String(afterScheme[..<authorityEnd])
        if rawAuthority.contains("@") || rawAuthority.contains(":") {
            return .failure(.unexpectedAuthorityComponents)
        }

        // Exact host "verify"
        guard components.percentEncodedHost == "verify", rawAuthority == "verify" else {
            return .failure(.invalidHost)
        }

        // Empty or "/" path only
        let encodedPath = components.percentEncodedPath
        guard encodedPath.isEmpty || encodedPath == "/" else {
            return .failure(.invalidPath)
        }

        // Reject any fragment (including bare trailing '#')
        if components.percentEncodedFragment != nil {
            return .failure(.unexpectedFragment)
        }

        // Require non-empty query
        guard let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty else {
            return .failure(.missingQuery)
        }

        var decodedPath: String?
        var decodedExtraCount: Int?

        let segments = rawQuery.split(separator: "&", omittingEmptySubsequences: false)
        for segment in segments {
            guard let eqIndex = segment.firstIndex(of: "=") else {
                return .failure(.malformedQuerySegment)
            }
            let encodedKey = String(segment[..<eqIndex])
            let encodedValue = String(segment[segment.index(after: eqIndex)...])

            let key: String
            switch strictPercentDecode(encodedKey) {
            case .success(let decoded):
                key = decoded
            case .failure(let error):
                return .failure(error)
            }

            switch key {
            case "path":
                if decodedPath != nil {
                    return .failure(.duplicateParameter("path"))
                }
                let value: String
                switch strictPercentDecode(encodedValue) {
                case .success(let decoded):
                    value = decoded
                case .failure(let error):
                    return .failure(error)
                }
                if value.utf8.contains(0) {
                    return .failure(.nulByteInPath)
                }
                guard value.hasPrefix("/") else {
                    return .failure(.nonAbsolutePath)
                }
                decodedPath = value

            case "extraCount":
                if decodedExtraCount != nil {
                    return .failure(.duplicateParameter("extraCount"))
                }
                let value: String
                switch strictPercentDecode(encodedValue) {
                case .success(let decoded):
                    value = decoded
                case .failure(let error):
                    return .failure(error)
                }
                guard let parsedCount = parseStrictExtraCount(value) else {
                    return .failure(.invalidExtraCount)
                }
                decodedExtraCount = parsedCount

            default:
                return .failure(.unknownParameter(key))
            }
        }

        guard let finalPath = decodedPath else {
            return .failure(.missingPathParameter)
        }

        return .success(QuickSHARequest(rawPath: finalPath, extraCount: decodedExtraCount ?? 0))
    }

    internal static func strictPercentDecode(_ input: String) -> Result<String, QuickSHAURLError> {
        let utf8 = Array(input.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(utf8.count)

        var index = 0
        while index < utf8.count {
            let byte = utf8[index]
            if byte == 0x25 { // '%'
                guard index + 2 < utf8.count,
                      let high = hexNibble(utf8[index + 1]),
                      let low = hexNibble(utf8[index + 2]) else {
                    return .failure(.invalidPercentEncoding)
                }
                output.append((high << 4) | low)
                index += 3
            } else {
                // RFC 3986 single-pass decode: '+' remains literal '+'
                output.append(byte)
                index += 1
            }
        }

        guard let decoded = String(bytes: output, encoding: .utf8) else {
            return .failure(.invalidUTF8)
        }
        return .success(decoded)
    }

    private static func containsInvalidPercentEscape(_ input: String) -> Bool {
        let utf8 = Array(input.utf8)
        var index = 0
        while index < utf8.count {
            if utf8[index] == 0x25 {
                guard index + 2 < utf8.count,
                      hexNibble(utf8[index + 1]) != nil,
                      hexNibble(utf8[index + 2]) != nil else {
                    return true
                }
                index += 3
            } else {
                index += 1
            }
        }
        return false
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func parseStrictExtraCount(_ value: String) -> Int? {
        guard !value.isEmpty else {
            return nil
        }
        for byte in value.utf8 {
            guard byte >= 0x30 && byte <= 0x39 else {
                return nil
            }
        }
        guard let count = Int(value), count >= 0, count <= maxExtraCount else {
            return nil
        }
        return count
    }
}
