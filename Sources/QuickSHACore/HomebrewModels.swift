import Foundation

public enum VariationFieldOverride<Value: Sendable & Equatable>: Sendable, Equatable {
    case omitted
    case value(Value)
    case nullOrInvalid

    public func resolve(inheriting fallback: Value?) -> Value? {
        switch self {
        case .omitted:
            return fallback
        case .value(let value):
            return value
        case .nullOrInvalid:
            return nil
        }
    }
}

public struct HomebrewVariation: Sendable, Equatable, Decodable {
    public let url: VariationFieldOverride<String>
    public let version: VariationFieldOverride<String>
    public let sha256: VariationFieldOverride<String>

    public init(
        url: VariationFieldOverride<String> = .omitted,
        version: VariationFieldOverride<String> = .omitted,
        sha256: VariationFieldOverride<String> = .omitted
    ) {
        self.url = url
        self.version = version
        self.sha256 = sha256
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case version
        case sha256
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.url = Self.decodeOverride(from: container, forKey: .url)
        self.version = Self.decodeOverride(from: container, forKey: .version)
        self.sha256 = Self.decodeOverride(from: container, forKey: .sha256)
    }

    private static func decodeOverride(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> VariationFieldOverride<String> {
        guard container.contains(key) else {
            return .omitted
        }
        if (try? container.decodeNil(forKey: key)) == true {
            return .nullOrInvalid
        }
        if let decoded = try? container.decode(String.self, forKey: key) {
            return .value(decoded)
        }
        return .nullOrInvalid
    }
}

public struct HomebrewCask: Sendable, Equatable, Decodable {
    public let token: String
    public let name: [String]
    public let oldTokens: [String]
    public let version: String?
    public let sha256: String?
    public let url: String?
    public let variations: [String: HomebrewVariation]
    public let hasMalformedMacOSVariation: Bool

    public var primaryDisplayName: String {
        if let first = name.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return first
        }
        return token
    }

    public init(
        token: String,
        name: [String] = [],
        oldTokens: [String] = [],
        version: String? = nil,
        sha256: String? = nil,
        url: String? = nil,
        variations: [String: HomebrewVariation] = [:],
        hasMalformedMacOSVariation: Bool = false
    ) {
        self.token = token
        self.name = name
        self.oldTokens = oldTokens
        self.version = version
        self.sha256 = sha256
        self.url = url
        self.variations = variations
        self.hasMalformedMacOSVariation = hasMalformedMacOSVariation
    }

    private enum CodingKeys: String, CodingKey {
        case token
        case name
        case oldTokens = "old_tokens"
        case version
        case sha256
        case url
        case variations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedToken = try container.decode(String.self, forKey: .token)
        guard !decodedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .token,
                in: container,
                debugDescription: "Homebrew cask token must be non-empty"
            )
        }
        self.token = decodedToken
        self.name = (try? container.decodeIfPresent([String].self, forKey: .name)) ?? []
        self.oldTokens = (try? container.decodeIfPresent([String].self, forKey: .oldTokens)) ?? []
        self.version = (try? container.decodeIfPresent(String.self, forKey: .version)) ?? nil
        self.sha256 = (try? container.decodeIfPresent(String.self, forKey: .sha256)) ?? nil
        self.url = (try? container.decodeIfPresent(String.self, forKey: .url)) ?? nil

        var resolvedVariations: [String: HomebrewVariation] = [:]
        var malformedMacOS = false

        if container.contains(.variations) {
            if (try? container.decodeNil(forKey: .variations)) == true {
                // Treat explicit null variations map as empty.
            } else if let variationsContainer = try? container.nestedContainer(
                keyedBy: AnyCodingKey.self,
                forKey: .variations
            ) {
                for key in variationsContainer.allKeys {
                    let keyName = key.stringValue
                    if keyName.lowercased().hasSuffix("_linux") {
                        continue
                    }
                    if (try? variationsContainer.decodeNil(forKey: key)) == true {
                        malformedMacOS = true
                    } else if let variation = try? variationsContainer.decode(HomebrewVariation.self, forKey: key) {
                        resolvedVariations[keyName] = variation
                    } else {
                        malformedMacOS = true
                    }
                }
            } else {
                malformedMacOS = true
            }
        }

        self.variations = resolvedVariations
        self.hasMalformedMacOSVariation = malformedMacOS
    }
}

public struct LossyHomebrewCatalog: Sendable, Equatable, Decodable {
    public let casks: [HomebrewCask]

    public init(casks: [HomebrewCask]) {
        self.casks = casks
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [HomebrewCask] = []
        while !container.isAtEnd {
            if let cask = try? container.decode(HomebrewCask.self) {
                decoded.append(cask)
            } else {
                _ = try container.decode(AnyJSONSkip.self)
            }
        }
        self.casks = decoded
    }
}

private struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

private struct AnyJSONSkip: Decodable {
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if single.decodeNil()
                || (try? single.decode(Bool.self)) != nil
                || (try? single.decode(Int64.self)) != nil
                || (try? single.decode(Double.self)) != nil
                || (try? single.decode(String.self)) != nil {
                return
            }
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            while !unkeyed.isAtEnd {
                _ = try unkeyed.decode(AnyJSONSkip.self)
            }
            return
        }
        if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
            for key in keyed.allKeys {
                _ = try keyed.decode(AnyJSONSkip.self, forKey: key)
            }
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Unable to skip unsupported JSON element"
            )
        )
    }
}

public enum HomebrewArchitecture: String, Sendable, Equatable, Hashable {
    case universal
    case appleSilicon
    case intel

    public var displayLabel: String {
        switch self {
        case .universal:
            return "Universal / All macOS"
        case .appleSilicon:
            return "Apple Silicon (arm64)"
        case .intel:
            return "Intel (x86_64)"
        }
    }
}

public struct HomebrewResolvedCandidate: Sendable, Equatable {
    public let url: String?
    public let version: String?
    public let sha256: String?
    public let architecture: HomebrewArchitecture
    public let decodedArtifactFilename: String?
    public let recognizedExtension: String?

    public init(
        url: String?,
        version: String?,
        sha256: String?,
        architecture: HomebrewArchitecture,
        decodedArtifactFilename: String?,
        recognizedExtension: String?
    ) {
        self.url = url
        self.version = version
        self.sha256 = sha256
        self.architecture = architecture
        self.decodedArtifactFilename = decodedArtifactFilename
        self.recognizedExtension = recognizedExtension
    }
}

public struct HomebrewConfirmedResult: Sendable, Equatable {
    public let displayName: String
    public let token: String
    public let version: String
    public let fileTypeDescription: String
    public let architecture: HomebrewArchitecture
    public let variantDescription: String
    public let artifactFilename: String
    public let sourceDisplay: String
    public let sha256: String
    public let sourceNote: String

    public init(
        displayName: String,
        token: String,
        version: String,
        fileTypeDescription: String,
        architecture: HomebrewArchitecture,
        variantDescription: String,
        artifactFilename: String,
        sourceDisplay: String,
        sha256: String,
        sourceNote: String
    ) {
        self.displayName = displayName
        self.token = token
        self.version = version
        self.fileTypeDescription = fileTypeDescription
        self.architecture = architecture
        self.variantDescription = variantDescription
        self.artifactFilename = artifactFilename
        self.sourceDisplay = sourceDisplay
        self.sha256 = sha256
        self.sourceNote = sourceNote
    }
}

public enum HomebrewUnconfirmedReason: Sendable, Equatable {
    case noCheck
    case unversionedCask
    case opaqueURL
    case ambiguousVariants
    case versionNotInFilename(homebrewVersion: String, localFilename: String)
    case buildMismatch(homebrewVersion: String, localFilename: String)
    case versionMismatch(homebrewVersion: String, localFilename: String)
    case artifactMismatch(homebrewVersion: String?, localFilename: String)

    public static let blockFooter =
        "You can't use this result as a reference. Paste a checksum for this exact file above."

    public var explanation: String {
        switch self {
        case .noCheck:
            return "Homebrew does not publish a pinned checksum for this cask (no_check)."
        case .unversionedCask:
            return "Homebrew lists this cask without a pinned version (latest)."
        case .opaqueURL:
            return "Homebrew's download URL does not name an exact file matching your download."
        case .ambiguousVariants:
            return "Homebrew lists multiple macOS variants with different checksums for this filename and cannot confirm which one you downloaded."
        case .versionNotInFilename(let homebrewVersion, let localFilename):
            return "Homebrew lists version \(homebrewVersion), which cannot be confirmed from the versionless filename \(localFilename)."
        case .buildMismatch(let homebrewVersion, let localFilename):
            return "Homebrew lists version \(homebrewVersion), whose build does not match your file \(localFilename)."
        case .versionMismatch(let homebrewVersion, let localFilename):
            return "Homebrew lists version \(homebrewVersion), which does not match your file \(localFilename)."
        case .artifactMismatch(let homebrewVersion, let localFilename):
            if let homebrewVersion, !homebrewVersion.isEmpty, homebrewVersion.lowercased() != "latest" {
                return "Homebrew lists version \(homebrewVersion), but its download artifact does not match your file \(localFilename)."
            }
            return "Homebrew's download URL does not name an exact file matching your download."
        }
    }
}

public enum HomebrewMatchOutcome: Sendable, Equatable {
    case confirmed(HomebrewConfirmedResult)
    case unconfirmed(caskDisplayName: String, token: String, reason: HomebrewUnconfirmedReason)
}
