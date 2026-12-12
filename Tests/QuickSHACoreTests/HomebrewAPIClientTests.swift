import Darwin
import Foundation
import os
import QuickSHACore
import Testing

@Suite("HomebrewCaskCache and HomebrewAPIClient")
struct HomebrewAPIClientTests {
    private let shaA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quicksha-homebrew-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleCaskJSON(token: String, name: String, oldTokens: [String] = []) -> String {
        let oldJSON = oldTokens.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"token":"\(token)","name":["\(name)"],"old_tokens":[\(oldJSON)],"version":"1.0.0","sha256":"\(shaA)","url":"https://example.com/\(token)-1.0.0.dmg"}
        """
    }

    // MARK: - Stub transport

    private final class StubTransport: HomebrewHTTPTransport, Sendable {
        let recordedRequests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        private let handler: @Sendable (URLRequest, HomebrewConfiguration) async throws -> HomebrewHTTPResponse

        init(handler: @escaping @Sendable (URLRequest, HomebrewConfiguration) async throws -> HomebrewHTTPResponse) {
            self.handler = handler
        }

        func send(_ request: URLRequest, configuration: HomebrewConfiguration) async throws -> HomebrewHTTPResponse {
            recordedRequests.withLock { $0.append(request) }
            return try await handler(request, configuration)
        }
    }

    // MARK: - Minimal POSIX loopback HTTP fixture server for real URLSessionHomebrewTransport tests

    private final class LoopbackHTTPServer: @unchecked Sendable {
        struct Response {
            let statusLine: String
            let headers: [(String, String)]
            let body: Data
        }

        private let listenFD: Int32
        let port: UInt16
        private let handler: @Sendable (String, [String: String]) -> Response
        private let stopFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        private var acceptThread: Thread?

        init(handler: @escaping @Sendable (String, [String: String]) -> Response) throws {
            self.handler = handler
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw POSIXError(.EIO)
            }
            var yes: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                Darwin.close(fd)
                throw POSIXError(.EADDRINUSE)
            }

            var boundAddr = sockaddr_in()
            var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.getsockname(fd, sockPtr, &boundLen)
                }
            }
            guard nameResult == 0 else {
                Darwin.close(fd)
                throw POSIXError(.EIO)
            }

            guard Darwin.listen(fd, 16) == 0 else {
                Darwin.close(fd)
                throw POSIXError(.EIO)
            }

            self.listenFD = fd
            self.port = UInt16(bigEndian: boundAddr.sin_port)

            let thread = Thread { [weak self] in
                self?.serveLoop()
            }
            self.acceptThread = thread
            thread.start()
        }

        func stop() {
            stopFlag.withLock { $0 = true }
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }

        private func serveLoop() {
            while !stopFlag.withLock({ $0 }) {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(listenFD, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    break
                }
                handleClient(clientFD)
                Darwin.close(clientFD)
            }
        }

        private func handleClient(_ fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 8192)
            let count = Darwin.read(fd, &buffer, buffer.count)
            guard count > 0 else { return }
            let rawRequest = String(decoding: buffer[..<count], as: UTF8.self)
            let lines = rawRequest.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else { return }
            let parts = requestLine.split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]) : "/"

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if line.isEmpty { break }
                if let colon = line.firstIndex(of: ":") {
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[key] = value
                }
            }

            let response = handler(path, headers)
            var raw = "HTTP/1.1 \(response.statusLine)\r\n"
            for (k, v) in response.headers {
                raw += "\(k): \(v)\r\n"
            }
            raw += "Content-Length: \(response.body.count)\r\n"
            raw += "Connection: close\r\n\r\n"

            var payload = Data(raw.utf8)
            payload.append(response.body)
            payload.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < payload.count {
                    let n = Darwin.write(fd, base.advanced(by: written), payload.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    // MARK: - Tests

    @Test("Stage 1 direct lookup succeeds on 200 and sends only normalized query token")
    func stage1DirectHit() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let body = Data(sampleCaskJSON(token: "qbittorrent", name: "qBittorrent").utf8)
        let transport = StubTransport { request, _ in
            #expect(request.url?.absoluteString == "https://formulae.brew.sh/api/cask/qbittorrent.json")
            return HomebrewHTTPResponse(statusCode: 200, data: body)
        }

        let client = HomebrewAPIClient(
            configuration: .production,
            transport: transport,
            cache: HomebrewCaskCache(directoryURL: tempDir)
        )

        let result = await client.search(query: "  qBittorrent  ")
        guard case .success(.singleCask(let cask)) = result else {
            Issue.record("Expected singleCask, got \(result)")
            return
        }
        #expect(cask.token == "qbittorrent")
        #expect(transport.recordedRequests.withLock { $0.count } == 1)
    }

    @Test("Stage 1 404 falls back to Stage 2 index search with exact > prefix > substring ranking capped at 5")
    func stage2MultiMatchRankingAndZeroMatches() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let catalogJSON = """
        [
          \(sampleCaskJSON(token: "my-foo-sub", name: "Sub Match Foo")),
          \(sampleCaskJSON(token: "foo-beta", name: "Foo Beta")),
          \(sampleCaskJSON(token: "foo", name: "Foo Exact")),
          \(sampleCaskJSON(token: "foo-alpha", name: "Foo Alpha")),
          \(sampleCaskJSON(token: "bar", name: "Legacy", oldTokens: ["foo"])),
          \(sampleCaskJSON(token: "z-foo-extra", name: "Extra Foo")),
          \(sampleCaskJSON(token: "foo-gamma", name: "Foo Gamma"))
        ]
        """

        let transport = StubTransport { request, _ in
            if request.url?.path.hasSuffix("/cask.json") == true {
                return HomebrewHTTPResponse(
                    statusCode: 200,
                    headers: ["ETag": "\"v1\""],
                    data: Data(catalogJSON.utf8)
                )
            }
            return HomebrewHTTPResponse(statusCode: 404)
        }

        let client = HomebrewAPIClient(
            configuration: .production,
            transport: transport,
            cache: HomebrewCaskCache(directoryURL: tempDir)
        )

        let result = await client.search(query: "foo")
        guard case .success(.multipleMatches(let matches)) = result else {
            Issue.record("Expected multipleMatches, got \(result)")
            return
        }
        #expect(matches.count == 5)
        // Exact matches ("bar" via old_tokens and "foo" via token) rank first
        let firstTwo = Set(matches.prefix(2).map(\.token))
        #expect(firstTwo == Set(["foo", "bar"]))
        // Next three are prefix matches
        #expect(matches[2].token.hasPrefix("foo-"))

        // Query with zero matches
        let emptyResult = await client.search(query: "definitely-nonexistent-app")
        #expect(emptyResult == .success(.noResult))

        // Empty query makes zero additional network requests
        let requestCountBefore = transport.recordedRequests.withLock { $0.count }
        #expect(await client.search(query: "   \n ") == .failure(.emptyQuery))
        #expect(transport.recordedRequests.withLock { $0.count } == requestCountBefore)

        // Path traversal query never hits /cask/<token>.json
        let traversalResult = await client.search(query: "../../etc/passwd")
        #expect(traversalResult == .success(.noResult))
        let allURLs = transport.recordedRequests.withLock { $0.compactMap { $0.url?.absoluteString } }
        #expect(allURLs.allSatisfy { !$0.contains("passwd") && !$0.contains("..") })
    }

    @Test("HTTP 304 serves paired validated snapshot and recovers via one unconditional retry when cache body is missing or corrupt")
    func conditional304HitAndRecovery() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = HomebrewCaskCache(directoryURL: tempDir)
        let catalogData = Data("[\(sampleCaskJSON(token: "alpha-app", name: "Alpha App"))]".utf8)
        cache.save(data: catalogData, etag: "\"etag-1\"")

        let seenIfNoneMatch = OSAllocatedUnfairLock<[String?]>(initialState: [])
        let transport = StubTransport { request, _ in
            if request.url?.path.hasSuffix("/cask.json") == true {
                let inm = request.value(forHTTPHeaderField: "If-None-Match")
                seenIfNoneMatch.withLock { $0.append(inm) }
                if inm == "\"etag-1\"" {
                    return HomebrewHTTPResponse(statusCode: 304)
                }
                return HomebrewHTTPResponse(
                    statusCode: 200,
                    headers: ["ETag": "\"etag-2\""],
                    data: catalogData
                )
            }
            return HomebrewHTTPResponse(statusCode: 404)
        }

        let client = HomebrewAPIClient(configuration: .production, transport: transport, cache: cache)

        // 1. Valid 304 paired snapshot hit
        let hitResult = await client.search(query: "Alpha App")
        guard case .success(.singleCask(let cask)) = hitResult else {
            Issue.record("Expected 304 cached singleCask, got \(hitResult)")
            return
        }
        #expect(cask.token == "alpha-app")
        #expect(seenIfNoneMatch.withLock { $0 } == ["\"etag-1\""])

        // 2. Missing body with stale ETag -> 304 triggers clearETag + single unconditional retry
        try FileManager.default.removeItem(at: cache.indexFileURL)
        seenIfNoneMatch.withLock { $0.removeAll() }

        let missingRecovery = await client.search(query: "Alpha App")
        guard case .success(.singleCask(let recovered1)) = missingRecovery else {
            Issue.record("Expected recovery after missing cache body, got \(missingRecovery)")
            return
        }
        #expect(recovered1.token == "alpha-app")
        #expect(seenIfNoneMatch.withLock { $0 } == ["\"etag-1\"", nil])

        // 3. Corrupt JSON body with stale ETag -> 304 triggers clearETag + single unconditional retry
        try Data("not valid json {{{".utf8).write(to: cache.indexFileURL)
        try Data("\"etag-1\"".utf8).write(to: cache.etagFileURL)
        seenIfNoneMatch.withLock { $0.removeAll() }

        let corruptRecovery = await client.search(query: "Alpha App")
        guard case .success(.singleCask(let recovered2)) = corruptRecovery else {
            Issue.record("Expected recovery after corrupt cache body, got \(corruptRecovery)")
            return
        }
        #expect(recovered2.token == "alpha-app")
        #expect(seenIfNoneMatch.withLock { $0 } == ["\"etag-1\"", nil])
        let updatedState = cache.readConditionalState()
        #expect(updatedState.etag == "\"etag-2\"")
        #expect(updatedState.validatedSnapshot?.casks.count == 1)
    }

    @Test("Partial cache write failures keep body+ETag consistent and never fail search")
    func partialCacheWriteFailureTolerance() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let catalogData = Data("[\(sampleCaskJSON(token: "tool-a", name: "Tool A"))]".utf8)

        // Seed an old ETag first
        let seedCache = HomebrewCaskCache(directoryURL: tempDir)
        seedCache.save(data: catalogData, etag: "\"old-etag\"")

        // Case A: Body write fails -> old ETag is removed and new ETag is NOT written, search still succeeds
        let etagWriteAttempted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let failingBodyCache = HomebrewCaskCache(
            directoryURL: tempDir,
            hooks: .init(
                writeBody: { _, _ in throw POSIXError(.ENOSPC) },
                writeETag: { _, _ in etagWriteAttempted.withLock { $0 = true } }
            )
        )

        let transport = StubTransport { request, _ in
            if request.url?.path.hasSuffix("/cask.json") == true {
                return HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"new-etag\""], data: catalogData)
            }
            return HomebrewHTTPResponse(statusCode: 404)
        }

        let clientA = HomebrewAPIClient(configuration: .production, transport: transport, cache: failingBodyCache)
        let resA = await clientA.search(query: "Tool A")
        guard case .success(.singleCask(let caskA)) = resA else {
            Issue.record("Expected search to succeed despite body write failure, got \(resA)")
            return
        }
        #expect(caskA.token == "tool-a")
        #expect(etagWriteAttempted.withLock { $0 } == false)
        #expect(!FileManager.default.fileExists(atPath: failingBodyCache.etagFileURL.path))

        // Case B: ETag write fails after body write succeeds -> old ETag A is cleared (never paired with body B) and search succeeds
        let bodyAData = Data("[\(sampleCaskJSON(token: "tool-a", name: "Tool A"))]".utf8)
        let bodyBData = Data("[\(sampleCaskJSON(token: "tool-b", name: "Tool B"))]".utf8)
        seedCache.save(data: bodyAData, etag: "\"etag-A\"")

        let transportB = StubTransport { request, _ in
            if request.url?.path.hasSuffix("/cask.json") == true {
                return HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-B\""], data: bodyBData)
            }
            return HomebrewHTTPResponse(statusCode: 404)
        }

        let failingETagCache = HomebrewCaskCache(
            directoryURL: tempDir,
            hooks: .init(writeETag: { _, _ in throw POSIXError(.EACCES) })
        )
        let clientB = HomebrewAPIClient(configuration: .production, transport: transportB, cache: failingETagCache)
        let resB = await clientB.search(query: "Tool B")
        guard case .success(.singleCask(let caskB)) = resB else {
            Issue.record("Expected search to succeed despite ETag write failure, got \(resB)")
            return
        }
        #expect(caskB.token == "tool-b")
        #expect(!FileManager.default.fileExists(atPath: failingETagCache.etagFileURL.path))
        let stateAfterWriteETagFail = failingETagCache.readConditionalState()
        #expect(stateAfterWriteETagFail.etag == nil)
        #expect(stateAfterWriteETagFail.validatedSnapshot == nil)

        // Case C: Removing old ETag A fails -> save aborts immediately so body B is NEVER paired with old ETag A
        seedCache.save(data: bodyAData, etag: "\"etag-A\"")
        let writeBodyAttempted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let writeETagAttempted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let failingRemoveETagCache = HomebrewCaskCache(
            directoryURL: tempDir,
            hooks: .init(
                writeBody: { _, _ in writeBodyAttempted.withLock { $0 = true } },
                writeETag: { _, _ in writeETagAttempted.withLock { $0 = true } },
                removeETag: { _ in throw POSIXError(.EACCES) }
            )
        )
        #expect(failingRemoveETagCache.clearETag() == false)

        let clientC = HomebrewAPIClient(configuration: .production, transport: transportB, cache: failingRemoveETagCache)
        let resC = await clientC.search(query: "Tool B")
        guard case .success(.singleCask(let caskC)) = resC else {
            Issue.record("Expected search to succeed in memory despite removeETag failure, got \(resC)")
            return
        }
        #expect(caskC.token == "tool-b")
        #expect(writeBodyAttempted.withLock { $0 } == false)
        #expect(writeETagAttempted.withLock { $0 } == false)

        let stateAfterRemoveETagFail = seedCache.readConditionalState()
        #expect(stateAfterRemoveETagFail.etag == "\"etag-A\"")
        #expect(stateAfterRemoveETagFail.validatedSnapshot?.casks.map(\.token) == ["tool-a"])
    }

    @Test("Obsolete cancelled catalog refresh ignoring cancellation never overwrites or clears newer refresh cache")
    func obsoleteCancelledRefreshCannotClobberNewerCache() async throws {
        // Controlled transport that deliberately ignores Task cancellation for held requests
        final class NonCancellingHeldTransport: HomebrewHTTPTransport, Sendable {
            private let state = OSAllocatedUnfairLock<(
                requestCount: Int,
                heldContinuation: CheckedContinuation<HomebrewHTTPResponse, Never>?,
                arrivalWaiters: [CheckedContinuation<Void, Never>],
                recordedCatalogRequests: [URLRequest]
            )>(initialState: (0, nil, [], []))

            private let immediateHandler: @Sendable (URLRequest) -> HomebrewHTTPResponse

            init(immediateHandler: @escaping @Sendable (URLRequest) -> HomebrewHTTPResponse) {
                self.immediateHandler = immediateHandler
            }

            func send(_ request: URLRequest, configuration: HomebrewConfiguration) async throws -> HomebrewHTTPResponse {
                guard request.url?.path.hasSuffix("/cask.json") == true else {
                    return HomebrewHTTPResponse(statusCode: 404)
                }

                let index = state.withLock { s -> Int in
                    let current = s.requestCount
                    s.requestCount += 1
                    s.recordedCatalogRequests.append(request)
                    return current
                }

                // Hold the very first catalog request on a continuation that intentionally ignores cancellation
                if index == 0 {
                    return await withCheckedContinuation { continuation in
                        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                            s.heldContinuation = continuation
                            let w = s.arrivalWaiters
                            s.arrivalWaiters.removeAll()
                            return w
                        }
                        for waiter in waiters {
                            waiter.resume()
                        }
                    }
                }

                return immediateHandler(request)
            }

            func waitForHeldRequestArrival() async {
                await withCheckedContinuation { continuation in
                    let alreadyHeld = state.withLock { s -> Bool in
                        if s.heldContinuation != nil {
                            return true
                        }
                        s.arrivalWaiters.append(continuation)
                        return false
                    }
                    if alreadyHeld {
                        continuation.resume()
                    }
                }
            }

            func releaseHeldRequest(with response: HomebrewHTTPResponse) {
                let cont = state.withLock { s -> CheckedContinuation<HomebrewHTTPResponse, Never>? in
                    let c = s.heldContinuation
                    s.heldContinuation = nil
                    return c
                }
                cont?.resume(returning: response)
            }

            func catalogRequestCount() -> Int {
                state.withLock { $0.recordedCatalogRequests.count }
            }
        }

        let catalogAData = Data("[\(sampleCaskJSON(token: "catalog-a", name: "Catalog A"))]".utf8)
        let catalogBData = Data("[\(sampleCaskJSON(token: "catalog-b", name: "Catalog B"))]".utf8)

        // Subtest 1: Obsolete refresh A completes with 200 (older data + ETag A) after replacement refresh B saved B + ETag B
        do {
            let tempDir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let mutationCounts = OSAllocatedUnfairLock<(removeETag: Int, writeBody: Int, writeETag: Int)>(
                initialState: (0, 0, 0)
            )
            let cache = HomebrewCaskCache(
                directoryURL: tempDir,
                hooks: .init(
                    writeBody: { data, url in
                        mutationCounts.withLock { $0.writeBody += 1 }
                        try data.write(to: url, options: .atomic)
                    },
                    writeETag: { data, url in
                        mutationCounts.withLock { $0.writeETag += 1 }
                        try data.write(to: url, options: .atomic)
                    },
                    removeETag: { url in
                        mutationCounts.withLock { $0.removeETag += 1 }
                        if FileManager.default.fileExists(atPath: url.path) {
                            try FileManager.default.removeItem(at: url)
                        }
                    }
                )
            )
            let transport = NonCancellingHeldTransport { _ in
                HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-B\""], data: catalogBData)
            }
            let client = HomebrewAPIClient(configuration: .production, transport: transport, cache: cache)

            let taskA = Task { await client.search(query: "Catalog B") }
            await transport.waitForHeldRequestArrival()

            taskA.cancel()
            #expect(await taskA.value == .failure(.cancelled))

            // Start and complete replacement refresh B
            let resultB = await client.search(query: "Catalog B")
            guard case .success(.singleCask(let caskB)) = resultB else {
                Issue.record("Expected replacement refresh B to succeed, got \(resultB)")
                return
            }
            #expect(caskB.token == "catalog-b")
            let countsAfterB = mutationCounts.withLock { $0 }
            #expect(countsAfterB.writeBody == 1)
            #expect(countsAfterB.writeETag == 1)

            // Release obsolete refresh A with stale body A + ETag A: must perform ZERO disk mutations
            transport.releaseHeldRequest(
                with: HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-A\""], data: catalogAData)
            )
            await client.refreshCoordinator.waitForAllRefreshes()

            let countsAfterA = mutationCounts.withLock { $0 }
            #expect(countsAfterA.removeETag == countsAfterB.removeETag)
            #expect(countsAfterA.writeBody == countsAfterB.writeBody)
            #expect(countsAfterA.writeETag == countsAfterB.writeETag)

            let finalState = cache.readConditionalState()
            #expect(finalState.etag == "\"etag-B\"")
            #expect(finalState.validatedSnapshot?.casks.map(\.token) == ["catalog-b"])
        }

        // Subtest 2: Obsolete refresh A hits 304 with missing-cache snapshot after replacement refresh B populated B + ETag B
        do {
            let tempDir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let mutationCounts = OSAllocatedUnfairLock<(removeETag: Int, writeBody: Int, writeETag: Int)>(
                initialState: (0, 0, 0)
            )
            let cache = HomebrewCaskCache(
                directoryURL: tempDir,
                hooks: .init(
                    writeBody: { data, url in
                        mutationCounts.withLock { $0.writeBody += 1 }
                        try data.write(to: url, options: .atomic)
                    },
                    writeETag: { data, url in
                        mutationCounts.withLock { $0.writeETag += 1 }
                        try data.write(to: url, options: .atomic)
                    },
                    removeETag: { url in
                        mutationCounts.withLock { $0.removeETag += 1 }
                        if FileManager.default.fileExists(atPath: url.path) {
                            try FileManager.default.removeItem(at: url)
                        }
                    }
                )
            )
            // Seed stale ETag without cask-index.json body so refresh A reads validatedSnapshot == nil
            try Data("\"etag-stale\"".utf8).write(to: cache.etagFileURL)

            let transport = NonCancellingHeldTransport { _ in
                HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-B\""], data: catalogBData)
            }
            let client = HomebrewAPIClient(configuration: .production, transport: transport, cache: cache)

            let taskA = Task { await client.search(query: "Catalog B") }
            await transport.waitForHeldRequestArrival()

            taskA.cancel()
            #expect(await taskA.value == .failure(.cancelled))

            // Replacement refresh B populates cache with B + ETag B
            let resultB = await client.search(query: "Catalog B")
            guard case .success(.singleCask(let caskB)) = resultB else {
                Issue.record("Expected replacement refresh B to succeed, got \(resultB)")
                return
            }
            #expect(caskB.token == "catalog-b")
            let countBeforeRelease = transport.catalogRequestCount()
            let countsAfterB = mutationCounts.withLock { $0 }

            // Release obsolete refresh A with 304: must NOT clear B's ETag, touch disk, or issue a retry request
            transport.releaseHeldRequest(with: HomebrewHTTPResponse(statusCode: 304))
            await client.refreshCoordinator.waitForAllRefreshes()

            let countsAfterA = mutationCounts.withLock { $0 }
            #expect(countsAfterA.removeETag == countsAfterB.removeETag)
            #expect(countsAfterA.writeBody == countsAfterB.writeBody)
            #expect(countsAfterA.writeETag == countsAfterB.writeETag)

            let finalState = cache.readConditionalState()
            #expect(finalState.etag == "\"etag-B\"")
            #expect(finalState.validatedSnapshot?.casks.map(\.token) == ["catalog-b"])
            #expect(transport.catalogRequestCount() == countBeforeRelease)
        }

        // Subtest 3: Generation validation and cache mutation execute atomically on the coordinator with zero suspension point
        do {
            let tempDir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let enteredFirstWriteState = OSAllocatedUnfairLock<(
                entered: Bool,
                waiters: [CheckedContinuation<Void, Never>]
            )>(initialState: (false, []))
            let releaseFirstWrite = DispatchSemaphore(value: 0)
            let eventLog = OSAllocatedUnfairLock<[String]>(initialState: [])
            let catalogRequestsSent = OSAllocatedUnfairLock<Int>(initialState: 0)

            let cache = HomebrewCaskCache(
                directoryURL: tempDir,
                hooks: .init(
                    writeBody: { data, url in
                        let label = data == catalogAData ? "A" : "B"
                        eventLog.withLock { $0.append("writeBody-start:\(label)") }
                        if label == "A" {
                            let waiters = enteredFirstWriteState.withLock { state -> [CheckedContinuation<Void, Never>] in
                                state.entered = true
                                let pending = state.waiters
                                state.waiters.removeAll()
                                return pending
                            }
                            for waiter in waiters {
                                waiter.resume()
                            }
                            _ = releaseFirstWrite.wait(timeout: .now() + 5)
                        }
                        try data.write(to: url, options: .atomic)
                        eventLog.withLock { $0.append("writeBody-end:\(label)") }
                    },
                    writeETag: { data, url in
                        let tag = String(decoding: data, as: UTF8.self)
                        try data.write(to: url, options: .atomic)
                        eventLog.withLock { $0.append("writeETag:\(tag)") }
                    }
                )
            )

            let transport = StubTransport { request, _ in
                guard request.url?.path.hasSuffix("/cask.json") == true else {
                    return HomebrewHTTPResponse(statusCode: 404)
                }
                let index = catalogRequestsSent.withLock { count -> Int in
                    let current = count
                    count += 1
                    return current
                }
                if index == 0 {
                    return HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-A\""], data: catalogAData)
                }
                return HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"etag-B\""], data: catalogBData)
            }

            let client = HomebrewAPIClient(configuration: .production, transport: transport, cache: cache)
            let taskA = Task { await client.search(query: "Catalog A") }

            await withCheckedContinuation { continuation in
                let alreadyEntered = enteredFirstWriteState.withLock { state -> Bool in
                    if state.entered {
                        return true
                    }
                    state.waiters.append(continuation)
                    return false
                }
                if alreadyEntered {
                    continuation.resume()
                }
            }

            // While refresh A is mid-save inside finishRefresh, cancel taskA and issue refresh B.
            // Because finishRefresh has zero suspension points between generation check and cache mutation,
            // neither cancelWaiter nor fetchCatalog(B) can interleave until A finishes writing both body and ETag.
            taskA.cancel()
            let taskB = Task { await client.search(query: "Catalog B") }
            try await Task.sleep(for: .milliseconds(30))

            #expect(catalogRequestsSent.withLock { $0 } == 1)
            #expect(eventLog.withLock { $0 } == ["writeBody-start:A"])

            releaseFirstWrite.signal()

            let resultA = await taskA.value
            let resultB = await taskB.value
            await client.refreshCoordinator.waitForAllRefreshes()

            guard case .success(.singleCask(let caskA)) = resultA else {
                Issue.record("Expected in-flight atomic finishRefresh A to complete cleanly, got \(resultA)")
                return
            }
            #expect(caskA.token == "catalog-a")

            guard case .success(.singleCask(let caskB)) = resultB else {
                Issue.record("Expected replacement refresh B to succeed after A's atomic save, got \(resultB)")
                return
            }
            #expect(caskB.token == "catalog-b")

            #expect(
                eventLog.withLock { $0 } == [
                    "writeBody-start:A",
                    "writeBody-end:A",
                    "writeETag:\"etag-A\"",
                    "writeBody-start:B",
                    "writeBody-end:B",
                    "writeETag:\"etag-B\""
                ]
            )

            let finalState = cache.readConditionalState()
            #expect(finalState.etag == "\"etag-B\"")
            #expect(finalState.validatedSnapshot?.casks.map(\.token) == ["catalog-b"])
        }
    }

    @Test("Concurrent catalog searches coalesce into one refresh and cancelling one waiter preserves the other")
    func concurrentCatalogCoalescing() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let catalogFetchCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let catalogData = Data("[\(sampleCaskJSON(token: "shared-one", name: "Shared One")),\(sampleCaskJSON(token: "shared-two", name: "Shared Two"))]".utf8)

        let transport = StubTransport { request, _ in
            if request.url?.path.hasSuffix("/cask.json") == true {
                catalogFetchCount.withLock { $0 += 1 }
                try await Task.sleep(for: .milliseconds(80))
                return HomebrewHTTPResponse(statusCode: 200, headers: ["ETag": "\"shared\""], data: catalogData)
            }
            return HomebrewHTTPResponse(statusCode: 404)
        }

        let client = HomebrewAPIClient(
            configuration: .production,
            transport: transport,
            cache: HomebrewCaskCache(directoryURL: tempDir)
        )

        async let search1 = client.search(query: "Shared One")
        async let search2 = client.search(query: "Shared Two")

        let (result1, result2) = await (search1, search2)
        guard case .success(.singleCask(let c1)) = result1,
              case .success(.singleCask(let c2)) = result2 else {
            Issue.record("Expected both concurrent searches to succeed, got \(result1) and \(result2)")
            return
        }
        #expect(c1.token == "shared-one")
        #expect(c2.token == "shared-two")
        #expect(catalogFetchCount.withLock { $0 } == 1)

        // Cancelling one waiter while another waiter shares the in-flight catalog refresh
        let tempDir2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir2) }
        let client2 = HomebrewAPIClient(
            configuration: .production,
            transport: transport,
            cache: HomebrewCaskCache(directoryURL: tempDir2)
        )

        let cancelledTask = Task { await client2.search(query: "Shared One") }
        let survivingTask = Task { await client2.search(query: "Shared Two") }
        try await Task.sleep(for: .milliseconds(20))
        cancelledTask.cancel()

        #expect(await cancelledTask.value == .failure(.cancelled))
        guard case .success(.singleCask(let survivor)) = await survivingTask.value else {
            Issue.record("Expected surviving waiter to succeed after peer cancellation")
            return
        }
        #expect(survivor.token == "shared-two")
    }

    @Test("Production config blocks non-HTTPS URLs and real URLSessionHomebrewTransport deterministically blocks off-origin/non-HTTPS redirects")
    func strictOriginAndRedirectEnforcement() async throws {
        // Production rejects HTTP URLs (including loopback)
        #expect(throws: HomebrewLookupError.disallowedURL) {
            _ = try HomebrewConfiguration.validated(
                baseURL: URL(string: "http://formulae.brew.sh/api")!,
                allowInsecureLocalhost: false
            )
        }
        #expect(throws: HomebrewLookupError.disallowedURL) {
            _ = try HomebrewConfiguration.validated(
                baseURL: URL(string: "http://127.0.0.1:8080/api")!,
                allowInsecureLocalhost: false
            )
        }

        // Start a real loopback HTTP fixture server
        let caskBody = Data(sampleCaskJSON(token: "same-origin-target", name: "Same Origin Target").utf8)
        let server = try LoopbackHTTPServer { path, _ in
            switch path {
            case "/api/cask/off-origin.json":
                return .init(
                    statusLine: "302 Found",
                    headers: [("Location", "https://evil.example/api/cask/off-origin.json")],
                    body: Data()
                )
            case "/api/cask/different-port.json":
                return .init(
                    statusLine: "302 Found",
                    headers: [("Location", "http://127.0.0.1:1/api/cask/different-port.json")],
                    body: Data()
                )
            case "/api/cask/bad-scheme.json":
                return .init(
                    statusLine: "302 Found",
                    headers: [("Location", "ftp://127.0.0.1/cask.json")],
                    body: Data()
                )
            case "/api/cask/same-origin-redirect.json":
                return .init(
                    statusLine: "302 Found",
                    headers: [("Location", "/api/cask/same-origin-target.json")],
                    body: Data()
                )
            case "/api/cask/same-origin-target.json":
                return .init(
                    statusLine: "200 OK",
                    headers: [("Content-Type", "application/json")],
                    body: caskBody
                )
            default:
                return .init(statusLine: "404 Not Found", headers: [], body: Data())
            }
        }
        defer { server.stop() }

        let baseURL = URL(string: "http://127.0.0.1:\(server.port)/api")!
        let config = try HomebrewConfiguration.validated(baseURL: baseURL, allowInsecureLocalhost: true)
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let client = HomebrewAPIClient(
            configuration: config,
            transport: URLSessionHomebrewTransport(),
            cache: HomebrewCaskCache(directoryURL: tempDir)
        )

        // Off-origin redirect deterministically returns .disallowedRedirect
        #expect(await client.search(query: "off-origin") == .failure(.disallowedRedirect))

        // Different-port redirect deterministically returns .disallowedRedirect
        #expect(await client.search(query: "different-port") == .failure(.disallowedRedirect))

        // Non-HTTP/HTTPS redirect deterministically returns .disallowedRedirect
        #expect(await client.search(query: "bad-scheme") == .failure(.disallowedRedirect))

        // Same-origin redirect succeeds cleanly
        let sameOriginResult = await client.search(query: "same-origin-redirect")
        guard case .success(.singleCask(let cask)) = sameOriginResult else {
            Issue.record("Expected same-origin redirect to succeed, got \(sameOriginResult)")
            return
        }
        #expect(cask.token == "same-origin-target")
    }
}
