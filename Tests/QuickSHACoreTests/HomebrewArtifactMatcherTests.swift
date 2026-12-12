import Foundation
import QuickSHACore
import Testing

@Suite("HomebrewModels, VariationResolver, and ArtifactMatcher")
struct HomebrewArtifactMatcherTests {
    private let shaA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let shaB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private let shaC = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

    @Test("Exact universal match confirms qbittorrent-5.2.3.dmg")
    func exactUniversalMatch() {
        let cask = HomebrewCask(
            token: "qbittorrent",
            name: ["qBittorrent"],
            version: "5.2.3",
            sha256: shaA,
            url: "https://downloads.sourceforge.net/qbittorrent/qbittorrent-5.2.3.dmg"
        )

        let outcome = HomebrewArtifactMatcher.match(cask: cask, localFilename: "qBittorrent-5.2.3.dmg")
        guard case .confirmed(let result) = outcome else {
            Issue.record("Expected confirmed outcome, got \(outcome)")
            return
        }
        #expect(result.displayName == "qBittorrent")
        #expect(result.token == "qbittorrent")
        #expect(result.version == "5.2.3")
        #expect(result.architecture == .universal)
        #expect(result.artifactFilename == "qbittorrent-5.2.3.dmg")
        #expect(result.sha256 == shaA)
        #expect(result.sourceDisplay == "formulae.brew.sh/api/cask/qbittorrent.json")
        #expect(result.sourceNote == "From Homebrew · qBittorrent 5.2.3 · macOS disk image (.dmg)")
    }

    @Test("URL-decoded basename matches Firefox%20162.0.dmg against Firefox 162.0.dmg")
    func urlDecodedBasenameMatch() {
        let cask = HomebrewCask(
            token: "firefox",
            name: ["Mozilla Firefox"],
            version: "162.0",
            sha256: shaA,
            url: "https://download-installer.cdn.mozilla.net/pub/firefox/releases/162.0/mac/en-US/Firefox%20162.0.dmg"
        )

        let outcome = HomebrewArtifactMatcher.match(cask: cask, localFilename: "Firefox 162.0.dmg")
        guard case .confirmed(let result) = outcome else {
            Issue.record("Expected confirmed outcome, got \(outcome)")
            return
        }
        #expect(result.artifactFilename == "Firefox 162.0.dmg")
        #expect(result.version == "162.0")
    }

    @Test("Comma-separated version confirms marketing-only and matching explicit builds, preserves full version")
    func commaVersionPositiveCases() {
        let filenames = [
            "App-1.2.3.dmg",
            "App-1.2.3-456.dmg",
            "App-1.2.3,456.dmg",
            "App-1.2.3_456.dmg",
            "App-1.2.3.456.dmg",
            "App-1.2.3-arm64.dmg",
            "App-1.2.3-x86_64.dmg",
            "App-1.2.3-intel64.dmg"
        ]

        for filename in filenames {
            let cask = HomebrewCask(
                token: "app",
                name: ["App"],
                version: "1.2.3,456",
                sha256: shaA,
                url: "https://example.com/downloads/\(filename)"
            )
            let outcome = HomebrewArtifactMatcher.match(cask: cask, localFilename: filename)
            guard case .confirmed(let result) = outcome else {
                Issue.record("Expected \(filename) to confirm against 1.2.3,456, got \(outcome)")
                continue
            }
            #expect(result.version == "1.2.3,456")
        }

        // Multi-segment comma version: 1.2.3,456,789
        let multiMatch = HomebrewCask(
            token: "multi",
            name: ["Multi"],
            version: "1.2.3,456,789",
            sha256: shaA,
            url: "https://example.com/Multi-1.2.3-456-789.dmg"
        )
        guard case .confirmed(let multiResult) = HomebrewArtifactMatcher.match(cask: multiMatch, localFilename: "Multi-1.2.3-456-789.dmg") else {
            Issue.record("Expected multi-segment comma version to confirm")
            return
        }
        #expect(multiResult.version == "1.2.3,456,789")

        // Multi-segment conflicting component blocked
        let multiConflict = HomebrewCask(
            token: "multi",
            name: ["Multi"],
            version: "1.2.3,456,789",
            sha256: shaA,
            url: "https://example.com/Multi-1.2.3-456-999.dmg"
        )
        let conflictOutcome = HomebrewArtifactMatcher.match(cask: multiConflict, localFilename: "Multi-1.2.3-456-999.dmg")
        #expect(conflictOutcome == .unconfirmed(caskDisplayName: "Multi", token: "multi", reason: .buildMismatch(homebrewVersion: "1.2.3,456,789", localFilename: "Multi-1.2.3-456-999.dmg")))
    }

    @Test("Product names containing digits before the version never false-trigger build conflict")
    func productNamesWithDigits() {
        let onePassword = HomebrewCask(
            token: "1password",
            name: ["1Password"],
            version: "8.10.2,456",
            sha256: shaA,
            url: "https://downloads.1password.com/mac/1Password-8.10.2.dmg"
        )
        guard case .confirmed = HomebrewArtifactMatcher.match(cask: onePassword, localFilename: "1Password-8.10.2.dmg") else {
            Issue.record("Expected 1Password-8.10.2.dmg to confirm")
            return
        }

        let iTerm = HomebrewCask(
            token: "iterm2",
            name: ["iTerm2"],
            version: "3.5.0,999",
            sha256: shaB,
            url: "https://iterm2.com/downloads/stable/iTerm2-3.5.0.zip"
        )
        guard case .confirmed = HomebrewArtifactMatcher.match(cask: iTerm, localFilename: "iTerm2-3.5.0.zip") else {
            Issue.record("Expected iTerm2-3.5.0.zip to confirm")
            return
        }
    }

    @Test("Conflicting build, ambiguous numeric suffix, and version boundary mismatches are blocked")
    func versionBoundaryAndBuildBlocks() {
        // Conflicting build identifier
        let conflictingBuild = HomebrewCask(
            token: "app",
            name: ["App"],
            version: "1.2.3,456",
            sha256: shaA,
            url: "https://example.com/App-1.2.3-999.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: conflictingBuild, localFilename: "App-1.2.3-999.dmg")
                == .unconfirmed(caskDisplayName: "App", token: "app", reason: .buildMismatch(homebrewVersion: "1.2.3,456", localFilename: "App-1.2.3-999.dmg"))
        )

        // Ambiguous numeric suffix
        let ambiguousNum = HomebrewCask(
            token: "app",
            name: ["App"],
            version: "1.2.3,456",
            sha256: shaA,
            url: "https://example.com/App-1.2.3-2.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: ambiguousNum, localFilename: "App-1.2.3-2.dmg")
                == .unconfirmed(caskDisplayName: "App", token: "app", reason: .buildMismatch(homebrewVersion: "1.2.3,456", localFilename: "App-1.2.3-2.dmg"))
        )

        // Trailing boundary: 1.2.3 must NOT match 1.2.30
        let trailingBoundary = HomebrewCask(
            token: "app",
            name: ["App"],
            version: "1.2.3",
            sha256: shaA,
            url: "https://example.com/App-1.2.30.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: trailingBoundary, localFilename: "App-1.2.30.dmg")
                == .unconfirmed(caskDisplayName: "App", token: "app", reason: .versionMismatch(homebrewVersion: "1.2.3", localFilename: "App-1.2.30.dmg"))
        )

        // Leading boundary: 1.2.3 must NOT match 21.2.3
        let leadingBoundary = HomebrewCask(
            token: "app",
            name: ["App"],
            version: "1.2.3",
            sha256: shaA,
            url: "https://example.com/App-21.2.3.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: leadingBoundary, localFilename: "App-21.2.3.dmg")
                == .unconfirmed(caskDisplayName: "App", token: "app", reason: .versionMismatch(homebrewVersion: "1.2.3", localFilename: "App-21.2.3.dmg"))
        )
    }

    @Test("Blocks latest, versionless filename, no_check, opaque URL, different product/locale, and ambiguous variants")
    func negativeFixtures() {
        // version: "latest"
        let latestCask = HomebrewCask(
            token: "latest-app",
            name: ["Latest App"],
            version: "latest",
            sha256: shaA,
            url: "https://example.com/LatestApp-1.0.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: latestCask, localFilename: "LatestApp-1.0.dmg")
                == .unconfirmed(caskDisplayName: "Latest App", token: "latest-app", reason: .unversionedCask)
        )

        // Versionless filename App.dmg with pinned metadata
        let versionless = HomebrewCask(
            token: "app",
            name: ["App"],
            version: "1.2.3",
            sha256: shaA,
            url: "https://example.com/App.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: versionless, localFilename: "App.dmg")
                == .unconfirmed(caskDisplayName: "App", token: "app", reason: .versionNotInFilename(homebrewVersion: "1.2.3", localFilename: "App.dmg"))
        )

        // sha256: "no_check"
        let noCheck = HomebrewCask(
            token: "google-chrome",
            name: ["Google Chrome"],
            version: "130.0.0",
            sha256: "no_check",
            url: "https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome-130.0.0.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: noCheck, localFilename: "googlechrome-130.0.0.dmg")
                == .unconfirmed(caskDisplayName: "Google Chrome", token: "google-chrome", reason: .noCheck)
        )

        // Opaque URL /darwin-arm64/stable
        let opaque = HomebrewCask(
            token: "visual-studio-code",
            name: ["Visual Studio Code"],
            version: "1.95.0",
            sha256: shaA,
            url: "https://update.code.visualstudio.com/1.95.0/darwin-arm64/stable"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: opaque, localFilename: "VSCode-darwin-arm64.zip")
                == .unconfirmed(caskDisplayName: "Visual Studio Code", token: "visual-studio-code", reason: .opaqueURL)
        )

        // Different product or locale with identical version and extension
        let qbittorrent = HomebrewCask(
            token: "qbittorrent",
            name: ["qBittorrent"],
            version: "5.2.3",
            sha256: shaA,
            url: "https://example.com/qbittorrent-5.2.3.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: qbittorrent, localFilename: "OtherApp-5.2.3.dmg")
                == .unconfirmed(caskDisplayName: "qBittorrent", token: "qbittorrent", reason: .artifactMismatch(homebrewVersion: "5.2.3", localFilename: "OtherApp-5.2.3.dmg"))
        )

        let firefox = HomebrewCask(
            token: "firefox",
            name: ["Firefox"],
            version: "162.0",
            sha256: shaA,
            url: "https://example.com/en-US/Firefox%20162.0.dmg"
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: firefox, localFilename: "Firefox 162.0-de.dmg")
                == .unconfirmed(caskDisplayName: "Firefox", token: "firefox", reason: .artifactMismatch(homebrewVersion: "162.0", localFilename: "Firefox 162.0-de.dmg"))
        )

        // Older version of same app gives versionMismatch
        #expect(
            HomebrewArtifactMatcher.match(cask: qbittorrent, localFilename: "qbittorrent-5.2.2.dmg")
                == .unconfirmed(caskDisplayName: "qBittorrent", token: "qbittorrent", reason: .versionMismatch(homebrewVersion: "5.2.3", localFilename: "qbittorrent-5.2.2.dmg"))
        )

        // Ambiguous same-basename conflicting hashes across macOS variants
        let ambiguous = HomebrewCask(
            token: "ambig",
            name: ["Ambiguous App"],
            version: "2.0.0",
            sha256: shaA,
            url: "https://example.com/arm64/Ambiguous-2.0.0.dmg",
            variations: [
                "sequoia": HomebrewVariation(
                    url: .value("https://example.com/intel/Ambiguous-2.0.0.dmg"),
                    version: .omitted,
                    sha256: .value(shaB)
                )
            ]
        )
        #expect(
            HomebrewArtifactMatcher.match(cask: ambiguous, localFilename: "Ambiguous-2.0.0.dmg")
                == .unconfirmed(caskDisplayName: "Ambiguous App", token: "ambig", reason: .ambiguousVariants)
        )
    }

    @Test("Cross-architecture Intel variant verifies on Apple Silicon and discards *_linux entries")
    func crossArchAndLinuxExclusion() {
        let vlc = HomebrewCask(
            token: "vlc",
            name: ["VLC media player"],
            version: "3.0.24",
            sha256: shaA,
            url: "https://get.videolan.org/vlc/3.0.24/macosx/vlc-3.0.24-arm64.dmg",
            variations: [
                "sequoia": HomebrewVariation(
                    url: .value("https://get.videolan.org/vlc/3.0.24/macosx/vlc-3.0.24-intel64.dmg"),
                    version: .omitted,
                    sha256: .value(shaB)
                ),
                "sonoma": HomebrewVariation(
                    url: .value("https://get.videolan.org/vlc/3.0.24/macosx/vlc-3.0.24-intel64.dmg"),
                    version: .omitted,
                    sha256: .value(shaB)
                ),
                "x86_64_linux": HomebrewVariation(
                    url: .value("https://get.videolan.org/vlc/3.0.24/linux/vlc-3.0.24-intel64.dmg"),
                    version: .omitted,
                    sha256: .value(shaC)
                ),
                "arm64_linux": HomebrewVariation(
                    url: .value("https://get.videolan.org/vlc/3.0.24/linux/vlc-3.0.24-arm64.dmg"),
                    version: .omitted,
                    sha256: .value(shaC)
                )
            ]
        )

        // Intel download confirmed with Intel label (Linux variation with same filename was discarded!)
        let intelOutcome = HomebrewArtifactMatcher.match(cask: vlc, localFilename: "vlc-3.0.24-intel64.dmg")
        guard case .confirmed(let intelResult) = intelOutcome else {
            Issue.record("Expected Intel VLC to confirm, got \(intelOutcome)")
            return
        }
        #expect(intelResult.architecture == .intel)
        #expect(intelResult.sha256 == shaB)
        #expect(intelResult.variantDescription == "macOS disk image (.dmg) · Intel (x86_64)")

        // Apple Silicon download confirmed with Apple Silicon label
        let armOutcome = HomebrewArtifactMatcher.match(cask: vlc, localFilename: "vlc-3.0.24-arm64.dmg")
        guard case .confirmed(let armResult) = armOutcome else {
            Issue.record("Expected arm64 VLC to confirm, got \(armOutcome)")
            return
        }
        #expect(armResult.architecture == .appleSilicon)
        #expect(armResult.sha256 == shaA)
        #expect(armResult.variantDescription == "macOS disk image (.dmg) · Apple Silicon (arm64)")
    }

    @Test("LossyHomebrewCatalog skips individual malformed entries while rejecting non-array/corrupt JSON")
    func lossyCatalogDecoding() throws {
        let jsonWithMalformedElement = """
        [
          {"token": "qbittorrent", "name": ["qBittorrent"], "version": "5.2.3", "sha256": "\(shaA)", "url": "https://example.com/qbittorrent-5.2.3.dmg"},
          {"not_a_token": 123, "nested": [1, 2, {"a": true}]},
          null,
          42,
          {"token": "vlc", "name": ["VLC"], "old_tokens": ["vlc-old"], "version": "3.0.24", "sha256": "\(shaB)", "url": "https://example.com/vlc-3.0.24-arm64.dmg"}
        ]
        """
        let catalog = try JSONDecoder().decode(LossyHomebrewCatalog.self, from: Data(jsonWithMalformedElement.utf8))
        #expect(catalog.casks.count == 2)
        #expect(catalog.casks[0].token == "qbittorrent")
        #expect(catalog.casks[1].token == "vlc")
        #expect(catalog.casks[1].oldTokens == ["vlc-old"])

        // Non-array JSON fails cleanly
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(LossyHomebrewCatalog.self, from: Data(#"{"token":"vlc"}"#.utf8))
        }

        // Corrupt JSON fails cleanly
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(LossyHomebrewCatalog.self, from: Data(#"[{"token":"vlc""#.utf8))
        }
    }

    @Test("Variation JSON decoding distinguishes omitted fields from explicit null/invalid overrides and malformed macOS variations")
    func variationNullInvalidAndMalformedMacOSHandling() throws {
        // 1. Omitted sha256 & version in variation inherit top-level and confirm
        let omittedJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0-arm64.dmg",
          "variations": {
            "sequoia": {
              "url": "https://example.com/DemoApp-2.1.0-intel.dmg"
            }
          }
        }
        """
        let omittedCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(omittedJSON.utf8))
        #expect(omittedCask.hasMalformedMacOSVariation == false)
        #expect(omittedCask.variations["sequoia"]?.sha256 == .omitted)
        #expect(omittedCask.variations["sequoia"]?.version == .omitted)
        guard case .confirmed(let inherited) = HomebrewArtifactMatcher.match(
            cask: omittedCask,
            localFilename: "DemoApp-2.1.0-intel.dmg"
        ) else {
            Issue.record("Expected variation with omitted sha256/version to inherit top-level and confirm")
            return
        }
        #expect(inherited.sha256 == shaA)
        #expect(inherited.version == "2.1.0")
        #expect(inherited.architecture == .intel)

        // 2. Explicit "sha256": null does NOT inherit top-level sha256 -> blocked as unconfirmed
        let nullShaJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0-arm64.dmg",
          "variations": {
            "sequoia": {
              "url": "https://example.com/DemoApp-2.1.0-intel.dmg",
              "sha256": null
            }
          }
        }
        """
        let nullShaCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(nullShaJSON.utf8))
        #expect(nullShaCask.variations["sequoia"]?.sha256 == .nullOrInvalid)
        #expect(
            HomebrewArtifactMatcher.match(cask: nullShaCask, localFilename: "DemoApp-2.1.0-intel.dmg")
                == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .noCheck)
        )

        // Explicit "sha256": null on same inherited filename blocks top-level too as ambiguousVariants
        let nullShaSameFilenameJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0.dmg",
          "variations": {
            "sequoia": {
              "sha256": null
            }
          }
        }
        """
        let nullShaSameFilenameCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(nullShaSameFilenameJSON.utf8))
        #expect(
            HomebrewArtifactMatcher.match(cask: nullShaSameFilenameCask, localFilename: "DemoApp-2.1.0.dmg")
                == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .ambiguousVariants)
        )

        // 3. Numeric "sha256": 12345 does NOT inherit top-level sha256 -> blocked as unconfirmed
        let numericShaJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0-arm64.dmg",
          "variations": {
            "sequoia": {
              "url": "https://example.com/DemoApp-2.1.0-intel.dmg",
              "sha256": 12345
            }
          }
        }
        """
        let numericShaCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(numericShaJSON.utf8))
        #expect(numericShaCask.variations["sequoia"]?.sha256 == .nullOrInvalid)
        #expect(
            HomebrewArtifactMatcher.match(cask: numericShaCask, localFilename: "DemoApp-2.1.0-intel.dmg")
                == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .noCheck)
        )

        // 4. Explicit "version": null does NOT inherit top-level version -> blocked as unconfirmed
        let nullVersionJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0-arm64.dmg",
          "variations": {
            "sequoia": {
              "url": "https://example.com/DemoApp-2.1.0-intel.dmg",
              "version": null,
              "sha256": "\(shaB)"
            }
          }
        }
        """
        let nullVersionCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(nullVersionJSON.utf8))
        #expect(nullVersionCask.variations["sequoia"]?.version == .nullOrInvalid)
        #expect(
            HomebrewArtifactMatcher.match(cask: nullVersionCask, localFilename: "DemoApp-2.1.0-intel.dmg")
                == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .unversionedCask)
        )

        // 5. Explicit "url": null in a macOS variation blocks confirmation because variant uniqueness is uncertain
        let nullURLJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0.dmg",
          "variations": {
            "sequoia": {
              "url": null,
              "sha256": "\(shaB)"
            }
          }
        }
        """
        let nullURLCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(nullURLJSON.utf8))
        #expect(nullURLCask.variations["sequoia"]?.url == .nullOrInvalid)
        #expect(
            HomebrewArtifactMatcher.match(cask: nullURLCask, localFilename: "DemoApp-2.1.0.dmg")
                == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .ambiguousVariants)
        )

        // 6. Malformed non-Linux (macOS) variation entries set hasMalformedMacOSVariation and block confirmation
        let malformedMacOSPayloads = [
            #"{"sequoia": 12345}"#,
            #"{"sonoma": ["bad"]}"#,
            #"{"ventura": "not-an-object"}"#,
            #"{"monterey": null}"#
        ]
        for variationsFragment in malformedMacOSPayloads {
            let malformedJSON = """
            {
              "token": "demo-app",
              "name": ["Demo App"],
              "version": "2.1.0",
              "sha256": "\(shaA)",
              "url": "https://example.com/DemoApp-2.1.0.dmg",
              "variations": \(variationsFragment)
            }
            """
            let malformedCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(malformedJSON.utf8))
            #expect(malformedCask.hasMalformedMacOSVariation == true)
            #expect(
                HomebrewArtifactMatcher.match(cask: malformedCask, localFilename: "DemoApp-2.1.0.dmg")
                    == .unconfirmed(caskDisplayName: "Demo App", token: "demo-app", reason: .ambiguousVariants)
            )
        }

        // 7. Malformed *_linux variation entries are still ignored cleanly and do NOT block valid macOS confirmation
        let malformedLinuxJSON = """
        {
          "token": "demo-app",
          "name": ["Demo App"],
          "version": "2.1.0",
          "sha256": "\(shaA)",
          "url": "https://example.com/DemoApp-2.1.0.dmg",
          "variations": {
            "x86_64_linux": 12345,
            "arm64_linux": null
          }
        }
        """
        let malformedLinuxCask = try JSONDecoder().decode(HomebrewCask.self, from: Data(malformedLinuxJSON.utf8))
        #expect(malformedLinuxCask.hasMalformedMacOSVariation == false)
        guard case .confirmed(let linuxIgnoredResult) = HomebrewArtifactMatcher.match(
            cask: malformedLinuxCask,
            localFilename: "DemoApp-2.1.0.dmg"
        ) else {
            Issue.record("Expected malformed *_linux variations to be ignored and macOS artifact to confirm")
            return
        }
        #expect(linuxIgnoredResult.sha256 == shaA)
    }
}
