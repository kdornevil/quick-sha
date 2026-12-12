import Foundation
import os

public struct CachedCatalogSnapshot: Sendable, Equatable {
    public let etag: String
    public let casks: [HomebrewCask]

    public init(etag: String, casks: [HomebrewCask]) {
        self.etag = etag
        self.casks = casks
    }
}

public struct ConditionalCacheState: Sendable, Equatable {
    public let etag: String?
    public let validatedSnapshot: CachedCatalogSnapshot?

    public init(etag: String?, validatedSnapshot: CachedCatalogSnapshot?) {
        self.etag = etag
        self.validatedSnapshot = validatedSnapshot
    }
}

public final class HomebrewCaskCache: Sendable {
    public struct StorageHooks: Sendable {
        public var createDirectory: (@Sendable (URL) throws -> Void)?
        public var writeBody: (@Sendable (Data, URL) throws -> Void)?
        public var writeETag: (@Sendable (Data, URL) throws -> Void)?
        public var removeETag: (@Sendable (URL) throws -> Void)?

        public init(
            createDirectory: (@Sendable (URL) throws -> Void)? = nil,
            writeBody: (@Sendable (Data, URL) throws -> Void)? = nil,
            writeETag: (@Sendable (Data, URL) throws -> Void)? = nil,
            removeETag: (@Sendable (URL) throws -> Void)? = nil
        ) {
            self.createDirectory = createDirectory
            self.writeBody = writeBody
            self.writeETag = writeETag
            self.removeETag = removeETag
        }
    }

    public let directoryURL: URL
    public var indexFileURL: URL {
        directoryURL.appendingPathComponent("cask-index.json", isDirectory: false)
    }
    public var etagFileURL: URL {
        directoryURL.appendingPathComponent("cask-index.etag", isDirectory: false)
    }

    private let hooks: StorageHooks
    private let lock = OSAllocatedUnfairLock()

    public static var defaultDirectoryURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Quick SHA", isDirectory: true)
    }

    public init(
        directoryURL: URL = HomebrewCaskCache.defaultDirectoryURL,
        hooks: StorageHooks = StorageHooks()
    ) {
        self.directoryURL = directoryURL
        self.hooks = hooks
    }

    public func readConditionalState() -> ConditionalCacheState {
        lock.withLock {
            guard let rawETagData = try? Data(contentsOf: etagFileURL),
                  let rawETag = String(bytes: rawETagData, encoding: .utf8) else {
                return ConditionalCacheState(etag: nil, validatedSnapshot: nil)
            }

            let trimmedETag = rawETag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedETag.isEmpty else {
                return ConditionalCacheState(etag: nil, validatedSnapshot: nil)
            }

            guard let bodyData = try? Data(contentsOf: indexFileURL),
                  let catalog = try? JSONDecoder().decode(LossyHomebrewCatalog.self, from: bodyData) else {
                // Return the stored ETag with nil validatedSnapshot so HomebrewAPIClient can recover
                // if the server responds 304 while the local body is missing or corrupt.
                return ConditionalCacheState(etag: trimmedETag, validatedSnapshot: nil)
            }

            return ConditionalCacheState(
                etag: trimmedETag,
                validatedSnapshot: CachedCatalogSnapshot(etag: trimmedETag, casks: catalog.casks)
            )
        }
    }

    @discardableResult
    public func clearETag() -> Bool {
        lock.withLock {
            clearETagUnlocked()
        }
    }

    public func save(data: Data, etag: String?) {
        lock.withLock {
            do {
                if let createDirectory = hooks.createDirectory {
                    try createDirectory(directoryURL)
                } else {
                    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                }
            } catch {
                return
            }

            // Step 1: Always remove the previous ETag before writing a new body so an old validator
            // can never stay attached to an updated or failed body write. If removing the old ETag
            // fails, abort the disk write completely so body B can never be paired with stale ETag A.
            guard clearETagUnlocked() else {
                return
            }

            // Step 2: Atomically write the catalog body.
            do {
                if let writeBody = hooks.writeBody {
                    try writeBody(data, indexFileURL)
                } else {
                    try data.write(to: indexFileURL, options: .atomic)
                }
            } catch {
                // Body write failed: do NOT write ETag and swallow error cleanly.
                return
            }

            // Step 3: Write ETag atomically ONLY after the body write succeeded.
            guard let trimmedETag = etag?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmedETag.isEmpty else {
                return
            }

            do {
                let etagData = Data(trimmedETag.utf8)
                if let writeETag = hooks.writeETag {
                    try writeETag(etagData, etagFileURL)
                } else {
                    try etagData.write(to: etagFileURL, options: .atomic)
                }
            } catch {
                // Swallow ETag write failure cleanly; body remains usable and lookup still succeeds.
            }
        }
    }

    private func clearETagUnlocked() -> Bool {
        do {
            if let removeETag = hooks.removeETag {
                try removeETag(etagFileURL)
                return true
            } else if FileManager.default.fileExists(atPath: etagFileURL.path) {
                try FileManager.default.removeItem(at: etagFileURL)
                return true
            } else {
                return true
            }
        } catch {
            // Swallow filesystem errors cleanly so cache failures never disrupt lookup or manual paste,
            // while signalling callers that the previous ETag could not be removed.
            return false
        }
    }
}
