import Foundation
import QuickSHACore
import Testing

@Suite("QuickSHAURLParser")
struct QuickSHAURLParserTests {
    @Test("Parses valid quicksha://verify URLs including tricky characters without double-decoding")
    func validURLs() throws {
        // Basic path, no extraCount
        let basic = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=%2FUsers%2Fked%2FDownloads%2FqBittorrent-5.2.3.dmg")
            .get()
        #expect(basic == QuickSHARequest(rawPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg", extraCount: 0))

        // Trailing slash in path + extraCount
        let withExtra = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify/?path=%2Ftmp%2Ffile.dmg&extraCount=3")
            .get()
        #expect(withExtra == QuickSHARequest(rawPath: "/tmp/file.dmg", extraCount: 3))

        // Boundary extraCount values
        let zeroExtra = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa.dmg&extraCount=0")
            .get()
        #expect(zeroExtra.extraCount == 0)

        let maxExtra = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa.dmg&extraCount=10000")
            .get()
        #expect(maxExtra.extraCount == 10_000)

        // Spaces, Unicode, &, #, %, +, and newlines
        let tricky = "/Users/ked/Downloads/Café & Résumé #1 + 100%\nfinal.dmg"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedTricky = tricky.addingPercentEncoding(withAllowedCharacters: allowed)!
        let parsedTricky = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=\(encodedTricky)")
            .get()
        #expect(parsedTricky.rawPath == tricky)

        // Literal %20 in filename: encoded once as %2520 must decode to literal %20 (zero double-decode)
        let literalPercent = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=%2Ftmp%2FFirefox%2520162.0.dmg")
            .get()
        #expect(literalPercent.rawPath == "/tmp/Firefox%20162.0.dmg")

        // Unencoded '+' in query value must remain literal '+' (RFC 3986, not form-urlencoded)
        let literalPlus = try QuickSHAURLParser
            .parse(urlString: "quicksha://verify?path=%2Ftmp%2FC++20.dmg")
            .get()
        #expect(literalPlus.rawPath == "/tmp/C++20.dmg")
    }

    @Test("Rejects wrong scheme, host, authority components, path, fragment, and missing query")
    func rejectsMalformedStructure() {
        #expect(QuickSHAURLParser.parse(urlString: "") == .failure(.invalidURL))
        #expect(QuickSHAURLParser.parse(urlString: "https://verify?path=%2Ftmp%2Fa.dmg") == .failure(.invalidScheme))
        #expect(QuickSHAURLParser.parse(urlString: "QUICKSHA://verify?path=%2Ftmp%2Fa.dmg") == .failure(.invalidScheme))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://other?path=%2Ftmp%2Fa.dmg") == .failure(.invalidHost))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://user@verify?path=%2Ftmp%2Fa.dmg") == .failure(.unexpectedAuthorityComponents))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://user:pass@verify?path=%2Ftmp%2Fa.dmg") == .failure(.unexpectedAuthorityComponents))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify:443?path=%2Ftmp%2Fa.dmg") == .failure(.unexpectedAuthorityComponents))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify/extra?path=%2Ftmp%2Fa.dmg") == .failure(.invalidPath))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa.dmg#frag") == .failure(.unexpectedFragment))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa.dmg#") == .failure(.unexpectedFragment))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify") == .failure(.missingQuery))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?") == .failure(.missingQuery))
    }

    @Test("Rejects malformed percent escapes, invalid UTF-8, NUL bytes, and non-absolute paths")
    func rejectsInvalidEncodingAndPaths() {
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2F%ZZ") == .failure(.invalidPercentEncoding))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2F%2") == .failure(.invalidPercentEncoding))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2F%C0%AF") == .failure(.invalidUTF8))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Ffile%00.dmg") == .failure(.nulByteInPath))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=relative%2Ffile.dmg") == .failure(.nonAbsolutePath))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=") == .failure(.nonAbsolutePath))
    }

    @Test("Rejects missing, duplicate, malformed, and unknown injection parameters")
    func rejectsBadQueryParameters() {
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?extraCount=2") == .failure(.missingPathParameter))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&") == .failure(.malformedQuerySegment))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&path=%2Ftmp%2Fb") == .failure(.duplicateParameter("path")))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=1&extraCount=2") == .failure(.duplicateParameter("extraCount")))

        // Parameter injection attempts (expected hash or API base URL)
        #expect(
            QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&expected=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
                == .failure(.unknownParameter("expected"))
        )
        #expect(
            QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&homebrewBaseURL=https%3A%2F%2Fevil.example")
                == .failure(.unknownParameter("homebrewBaseURL"))
        )

        // Invalid extraCount values
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=-1") == .failure(.invalidExtraCount))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=10001") == .failure(.invalidExtraCount))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=+2") == .failure(.invalidExtraCount))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=abc") == .failure(.invalidExtraCount))
        #expect(QuickSHAURLParser.parse(urlString: "quicksha://verify?path=%2Ftmp%2Fa&extraCount=") == .failure(.invalidExtraCount))
    }
}
