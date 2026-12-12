import Foundation
import os
import QuickSHACore
import Testing

@Suite("VerificationSessionCoordinator")
@MainActor
struct VerificationSessionCoordinatorTests {
    private let shaA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let shaB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    private let snap1 = FileIdentitySnapshot(device: 1, inode: 10, fileSize: 1000, modificationSeconds: 100, modificationNanoseconds: 1)
    private let snap2 = FileIdentitySnapshot(device: 1, inode: 10, fileSize: 2000, modificationSeconds: 101, modificationNanoseconds: 2)

    private var sampleTarget: ResolvedFileTarget {
        ResolvedFileTarget(
            originalPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg",
            canonicalPath: "/Users/ked/Downloads/qBittorrent-5.2.3.dmg",
            displayName: "qBittorrent-5.2.3.dmg"
        )
    }

    private var matchingCask: HomebrewCask {
        HomebrewCask(
            token: "qbittorrent",
            name: ["qBittorrent"],
            version: "5.2.3",
            sha256: shaA,
            url: "https://example.com/qBittorrent-5.2.3.dmg"
        )
    }

    // MARK: - Controlled test doubles

    private final class ControlledHasher: FileHashing, Sendable {
        struct Call: Sendable {
            let index: Int
            let onStarted: (@Sendable (FileIdentitySnapshot) -> Void)?
            let onProgress: @Sendable (HashProgress) -> Void
            let continuation: CheckedContinuation<HashOutcome, Never>
        }

        private let state = OSAllocatedUnfairLock<(
            nextIndex: Int,
            registeredCount: Int,
            calls: [Call],
            cancelledIndices: Set<Int>,
            callWaiters: [CheckedContinuation<Int, Never>]
        )>(initialState: (0, 0, [], [], []))

        func hashFile(
            atCanonicalPath canonicalPath: String,
            onStarted: (@Sendable (FileIdentitySnapshot) -> Void)?,
            onChunkRead: (@Sendable () async -> Void)?,
            onProgress: @escaping @Sendable (HashProgress) -> Void
        ) async -> HashOutcome {
            let callIndex = state.withLock { s -> Int in
                let idx = s.nextIndex
                s.nextIndex += 1
                return idx
            }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let waitersToResume = state.withLock { s -> [CheckedContinuation<Int, Never>] in
                        s.calls.append(Call(index: callIndex, onStarted: onStarted, onProgress: onProgress, continuation: continuation))
                        s.registeredCount += 1
                        let waiters = s.callWaiters
                        s.callWaiters.removeAll()
                        return waiters
                    }
                    for waiter in waitersToResume {
                        waiter.resume(returning: callIndex)
                    }
                }
            } onCancel: {
                state.withLock { _ = $0.cancelledIndices.insert(callIndex) }
            }
        }

        func waitForCallCount(_ expectedCount: Int) async {
            while currentCallCount() < expectedCount {
                _ = await withCheckedContinuation { continuation in
                    let alreadyMet = state.withLock { s -> Bool in
                        if s.registeredCount >= expectedCount {
                            return true
                        }
                        s.callWaiters.append(continuation)
                        return false
                    }
                    if alreadyMet {
                        continuation.resume(returning: -1)
                    }
                }
            }
        }

        func currentCallCount() -> Int {
            state.withLock { $0.registeredCount }
        }

        func wasCancelled(callIndex: Int) -> Bool {
            state.withLock { $0.cancelledIndices.contains(callIndex) }
        }

        func emitStarted(callIndex: Int, snapshot: FileIdentitySnapshot) {
            let cb = state.withLock { $0.calls.first(where: { $0.index == callIndex })?.onStarted }
            cb?(snapshot)
        }

        func emitProgress(callIndex: Int, progress: HashProgress) {
            let cb = state.withLock { $0.calls.first(where: { $0.index == callIndex })?.onProgress }
            cb?(progress)
        }

        func complete(callIndex: Int, outcome: HashOutcome) {
            let cont = state.withLock { s -> CheckedContinuation<HashOutcome, Never>? in
                guard let idx = s.calls.firstIndex(where: { $0.index == callIndex }) else { return nil }
                return s.calls.remove(at: idx).continuation
            }
            cont?.resume(returning: outcome)
        }
    }

    private final class ControlledHomebrewClient: HomebrewSearching, Sendable {
        struct Call: Sendable {
            let index: Int
            let query: String
            let continuation: CheckedContinuation<Result<HomebrewSearchResult, HomebrewLookupError>, Never>
        }

        private let state = OSAllocatedUnfairLock<(
            nextIndex: Int,
            queries: [String],
            calls: [Call],
            cancelledIndices: Set<Int>,
            callWaiters: [CheckedContinuation<Int, Never>]
        )>(initialState: (0, [], [], [], []))

        func search(query: String) async -> Result<HomebrewSearchResult, HomebrewLookupError> {
            let callIndex = state.withLock { s -> Int in
                let idx = s.nextIndex
                s.nextIndex += 1
                s.queries.append(query)
                return idx
            }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let waitersToResume = state.withLock { s -> [CheckedContinuation<Int, Never>] in
                        s.calls.append(Call(index: callIndex, query: query, continuation: continuation))
                        let waiters = s.callWaiters
                        s.callWaiters.removeAll()
                        return waiters
                    }
                    for waiter in waitersToResume {
                        waiter.resume(returning: callIndex)
                    }
                }
            } onCancel: {
                state.withLock { _ = $0.cancelledIndices.insert(callIndex) }
            }
        }

        func waitForCallCount(_ expectedCount: Int) async {
            while recordedQueries().count < expectedCount {
                _ = await withCheckedContinuation { continuation in
                    let alreadyMet = state.withLock { s -> Bool in
                        if s.calls.count >= expectedCount || s.queries.count >= expectedCount {
                            return true
                        }
                        s.callWaiters.append(continuation)
                        return false
                    }
                    if alreadyMet {
                        continuation.resume(returning: -1)
                    }
                }
            }
        }

        func recordedQueries() -> [String] {
            state.withLock { $0.queries }
        }

        func wasCancelled(callIndex: Int) -> Bool {
            state.withLock { $0.cancelledIndices.contains(callIndex) }
        }

        func complete(callIndex: Int, result: Result<HomebrewSearchResult, HomebrewLookupError>) {
            let cont = state.withLock { s -> CheckedContinuation<Result<HomebrewSearchResult, HomebrewLookupError>, Never>? in
                guard let idx = s.calls.firstIndex(where: { $0.index == callIndex }) else { return nil }
                return s.calls.remove(at: idx).continuation
            }
            cont?.resume(returning: result)
        }
    }

    // MARK: - Tests

    @Test("Reinvocation during active hashing focuses when unchanged and synchronously recomputes when changed")
    func reinvocationDuringActiveHashing() async {
        let hasher = ControlledHasher()
        let currentSnap = OSAllocatedUnfairLock<FileIdentitySnapshot?>(initialState: snap1)

        let coordinator = VerificationSessionCoordinator(
            target: sampleTarget,
            extraCount: 0,
            hasher: hasher,
            homebrewClient: ControlledHomebrewClient(),
            snapshotProvider: { _ in currentSnap.withLock { $0 } }
        )

        coordinator.startHashing()
        await hasher.waitForCallCount(1)
        hasher.emitStarted(callIndex: 0, snapshot: snap1)
        await coordinator.waitForPendingCallbacks()
        #expect(coordinator.hashState == .calculating(snapshot: snap1, progress: nil))

        // Unchanged metadata during active hashing -> focusOnly, does NOT cancel call 0
        let firstReinvoke = coordinator.reinvoke(extraCount: 1)
        #expect(firstReinvoke == .focusOnly)
        #expect(coordinator.hashGeneration == 1)
        #expect(!hasher.wasCancelled(callIndex: 0))
        #expect(coordinator.skippedItemsNote == "Verifying the first selected file; 1 additional item was skipped.")

        // Metadata changes mid-hash -> focusAndRecompute cancels call 0 and starts call 1
        currentSnap.withLock { $0 = snap2 }
        let secondReinvoke = coordinator.reinvoke(extraCount: 0)
        #expect(secondReinvoke == .focusAndRecompute)
        #expect(coordinator.hashGeneration == 2)
        #expect(coordinator.hashState == .calculating(snapshot: nil, progress: nil))
        #expect(hasher.wasCancelled(callIndex: 0))

        await hasher.waitForCallCount(2)

        // Late progress and completion from cancelled call 0 must be ignored
        hasher.emitProgress(callIndex: 0, progress: HashProgress(bytesRead: 999, totalBytes: 1000))
        hasher.complete(callIndex: 0, outcome: .completed(digest: shaA, snapshot: snap1))
        await coordinator.waitForHashGeneration(1)
        #expect(coordinator.hashState == .calculating(snapshot: nil, progress: nil))

        // Call 1 completes with updated digest
        hasher.complete(callIndex: 1, outcome: .completed(digest: shaB, snapshot: snap2))
        await coordinator.waitForActiveHash()
        #expect(coordinator.hashState == .ready(digest: shaB, snapshot: snap2))
    }

    @Test("Rapid consecutive Recalculate calls synchronously clear stale green verdict and ignore superseded completions")
    func rapidRecalculateClearsStaleVerdict() async {
        let hasher = ControlledHasher()
        let coordinator = VerificationSessionCoordinator(
            target: sampleTarget,
            hasher: hasher,
            homebrewClient: ControlledHomebrewClient()
        )

        // Complete initial hash with green match
        coordinator.startHashing()
        await hasher.waitForCallCount(1)
        hasher.complete(callIndex: 0, outcome: .completed(digest: shaA, snapshot: snap1))
        await coordinator.waitForActiveHash()

        coordinator.updateExpectedInput(shaA)
        #expect(coordinator.verdict?.tone == .good)

        // Recalculate #1: synchronously clears stale green verdict before any async work runs
        coordinator.recalculate()
        #expect(coordinator.hashGeneration == 2)
        #expect(coordinator.hashState == .calculating(snapshot: nil, progress: nil))
        #expect(coordinator.verdict?.tone == .neutral)
        #expect(coordinator.verdict?.detail == "Waiting for the file's SHA-256.")

        await hasher.waitForCallCount(2)

        // Recalculate #2 immediately supersedes #1
        coordinator.recalculate()
        #expect(coordinator.hashGeneration == 3)
        #expect(hasher.wasCancelled(callIndex: 1))
        await hasher.waitForCallCount(3)

        // Late completion from superseded call 1 is discarded
        hasher.complete(callIndex: 1, outcome: .completed(digest: shaA, snapshot: snap1))
        await coordinator.waitForHashGeneration(2)
        #expect(coordinator.hashState == .calculating(snapshot: nil, progress: nil))

        // Latest call 2 finishes with shaB -> mismatch against shaA
        hasher.complete(callIndex: 2, outcome: .completed(digest: shaB, snapshot: snap2))
        await coordinator.waitForActiveHash()
        #expect(coordinator.hashState == .ready(digest: shaB, snapshot: snap2))
        #expect(coordinator.verdict?.tone == .bad)
        #expect(coordinator.verdict?.label == "Checksum does not match")
    }

    @Test("Duplicate submit suppresses second request BEFORE incrementing lookupGeneration so original completes cleanly")
    func duplicateSubmitSuppressionPreservesOriginal() async {
        let client = ControlledHomebrewClient()
        let coordinator = VerificationSessionCoordinator(
            target: sampleTarget,
            hasher: ControlledHasher(),
            homebrewClient: client
        )

        #expect(coordinator.lookupQuery == "qBittorrent")
        #expect(client.recordedQueries().isEmpty)

        // First submission starts search
        coordinator.submitLookup()
        await client.waitForCallCount(1)
        let genAfterFirst = coordinator.lookupGeneration
        #expect(genAfterFirst == 1)
        #expect(coordinator.lookupPhase == .searching(normalizedQuery: "qbittorrent"))
        #expect(coordinator.lookupStatusText == "Searching Homebrew…")

        // Duplicate submission while searching: suppressed without incrementing generation or cancelling call 0
        coordinator.submitLookup()
        #expect(coordinator.lookupGeneration == genAfterFirst)
        #expect(client.recordedQueries().count == 1)
        #expect(!client.wasCancelled(callIndex: 0))

        // Original in-flight request completes and populates confirmed result!
        client.complete(callIndex: 0, result: .success(.singleCask(matchingCask)))
        await coordinator.waitForActiveLookup()

        guard case .confirmed(let confirmed) = coordinator.lookupPhase else {
            Issue.record("Expected confirmed phase from original request, got \(coordinator.lookupPhase)")
            return
        }
        #expect(confirmed.sha256 == shaA)

        // Adopting populates expectedInput + sourceNote; manual edit clears sourceNote
        coordinator.adoptConfirmedChecksum(confirmed)
        #expect(coordinator.expectedInput == shaA)
        #expect(coordinator.expectedSourceNote == confirmed.sourceNote)

        coordinator.updateExpectedInput(shaB)
        #expect(coordinator.expectedSourceNote == nil)
    }

    @Test("Editing query cancels in-flight lookup and late responses never repopulate state")
    func queryEditCancelsAndDropsLateResponse() async {
        let client = ControlledHomebrewClient()
        let coordinator = VerificationSessionCoordinator(
            target: sampleTarget,
            hasher: ControlledHasher(),
            homebrewClient: client
        )

        // Empty query shows inline validation with zero network requests
        coordinator.updateLookupQuery("   ")
        coordinator.submitLookup()
        #expect(coordinator.lookupPhase == .emptyQueryValidation)
        #expect(coordinator.lookupStatusText == "Enter an app name or cask.")
        #expect(client.recordedQueries().isEmpty)

        // Submit real query
        coordinator.updateLookupQuery("qBittorrent")
        coordinator.submitLookup()
        await client.waitForCallCount(1)
        let searchGen = coordinator.lookupGeneration

        // User edits query while request is in flight
        coordinator.updateLookupQuery("qBittorrent 5")
        #expect(coordinator.lookupGeneration == searchGen + 1)
        #expect(client.wasCancelled(callIndex: 0))
        #expect(coordinator.lookupPhase == .idle)
        #expect(coordinator.lookupStatusText == nil)

        // Late response from cancelled call 0 arrives -> must be discarded completely
        client.complete(callIndex: 0, result: .success(.singleCask(matchingCask)))
        await coordinator.waitForLookupGeneration(searchGen)
        #expect(coordinator.lookupPhase == .idle)
        #expect(coordinator.lookupStatusText == nil)
    }

    @Test("Window close cancels both in-flight hash and lookup and blocks all late callbacks")
    func windowCloseCancelsBothTasks() async {
        let hasher = ControlledHasher()
        let client = ControlledHomebrewClient()
        let coordinator = VerificationSessionCoordinator(
            target: sampleTarget,
            hasher: hasher,
            homebrewClient: client
        )

        coordinator.startHashing()
        coordinator.submitLookup()
        await hasher.waitForCallCount(1)
        await client.waitForCallCount(1)

        // Close window
        coordinator.cancelAllTasks()
        #expect(coordinator.isClosed == true)
        #expect(hasher.wasCancelled(callIndex: 0))
        #expect(client.wasCancelled(callIndex: 0))

        // Late completions from both tasks must be discarded
        hasher.complete(callIndex: 0, outcome: .completed(digest: shaA, snapshot: snap1))
        client.complete(callIndex: 0, result: .success(.singleCask(matchingCask)))
        await coordinator.waitForHashGeneration(1)
        await coordinator.waitForLookupGeneration(1)

        #expect(coordinator.hashState == .calculating(snapshot: nil, progress: nil))
        #expect(coordinator.lookupPhase == .searching(normalizedQuery: "qbittorrent"))

        // Post-close actions are ignored
        coordinator.recalculate()
        coordinator.submitLookup()
        #expect(hasher.currentCallCount() == 1)
        #expect(client.recordedQueries().count == 1)
    }

    @Test("Routing reinvocation after file deletion or directory replacement invalidates existing window without opening a duplicate")
    func reinvocationResolutionFailureInvalidatesExistingWindow() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quicksha-reinvoke-routing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("qBittorrent-5.2.3.dmg")
        try Data("hello quick sha".utf8).write(to: fileURL)

        let registry = VerificationWindowRegistry<Int>()
        var nextWindowID = 0

        func routeRequest(_ request: QuickSHARequest) -> VerificationWindowRegistry<Int>.RouteResult {
            registry.route(
                request: request,
                makeSession: { resolution, req in
                    switch resolution {
                    case .success(let resolved):
                        return VerificationSessionCoordinator(
                            target: resolved,
                            extraCount: req.extraCount,
                            homebrewClient: ControlledHomebrewClient()
                        )
                    case .failure(let error):
                        return VerificationSessionCoordinator(
                            rawPath: req.rawPath,
                            resolutionError: error,
                            extraCount: req.extraCount,
                            homebrewClient: ControlledHomebrewClient()
                        )
                    }
                },
                registerNewWindow: { _ in
                    nextWindowID += 1
                    return nextWindowID
                }
            )
        }

        // 1. Open and hash the file to a verified green match
        let initialRoute = routeRequest(QuickSHARequest(rawPath: fileURL.path, extraCount: 0))
        guard case .createdNew(let windowID, let coordinator, let shouldStartHashing) = initialRoute else {
            Issue.record("Expected initial route to create a new window")
            return
        }
        #expect(shouldStartHashing == true)
        #expect(registry.count == 1)

        coordinator.startHashing()
        await coordinator.waitForActiveHash()

        guard case .ready(let initialDigest, _) = coordinator.hashState else {
            Issue.record("Expected ready hash state, got \(coordinator.hashState)")
            return
        }
        coordinator.updateExpectedInput(initialDigest)
        #expect(coordinator.verdict?.tone == .good)
        let genAfterInitialHash = coordinator.hashGeneration

        // 2. Delete the file and reinvoke: MUST reuse existing window and synchronously clear stale green verdict
        try FileManager.default.removeItem(at: fileURL)
        let deletedRoute = routeRequest(QuickSHARequest(rawPath: fileURL.path, extraCount: 2))
        guard case .focusedExisting(let deletedWindowID, let deletedCoordinator, let deletedAction) = deletedRoute else {
            Issue.record("Expected deleted-file reinvocation to focus existing window instead of opening a duplicate")
            return
        }
        #expect(deletedWindowID == windowID)
        #expect(deletedCoordinator === coordinator)
        #expect(deletedAction == .focusAndRecompute)
        #expect(registry.count == 1)
        #expect(nextWindowID == 1)
        #expect(coordinator.hashGeneration == genAfterInitialHash + 1)
        #expect(coordinator.hashState == .failed(.fileNotFound))
        #expect(coordinator.verdict == nil)
        #expect(coordinator.skippedItemsNote == "Verifying the first selected file; 2 additional items were skipped.")

        // 3. Recreate the file and reinvoke: MUST reuse same window and recompute back to green match
        try Data("hello quick sha".utf8).write(to: fileURL)
        let recreatedRoute = routeRequest(QuickSHARequest(rawPath: fileURL.path, extraCount: 0))
        guard case .focusedExisting(let recreatedWindowID, _, let recreatedAction) = recreatedRoute else {
            Issue.record("Expected recreated-file reinvocation to reuse existing window")
            return
        }
        #expect(recreatedWindowID == windowID)
        #expect(recreatedAction == .focusAndRecompute)
        #expect(registry.count == 1)
        await coordinator.waitForActiveHash()
        #expect(coordinator.verdict?.tone == .good)
        let genAfterRecreated = coordinator.hashGeneration

        // 4. Replace the file with a directory and reinvoke: MUST reuse existing window and replace green verdict with error
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        let directoryRoute = routeRequest(QuickSHARequest(rawPath: fileURL.path, extraCount: 0))
        guard case .focusedExisting(let directoryWindowID, _, let directoryAction) = directoryRoute else {
            Issue.record("Expected replaced-with-directory reinvocation to focus existing window")
            return
        }
        #expect(directoryWindowID == windowID)
        #expect(directoryAction == .focusAndRecompute)
        #expect(registry.count == 1)
        #expect(nextWindowID == 1)
        #expect(coordinator.hashGeneration == genAfterRecreated + 1)
        #expect(coordinator.hashState == .failed(.isDirectoryOrPackage))
        #expect(coordinator.verdict == nil)

        // 5. Symlink opened to canonical target -> target deleted -> reinvoking symlink reuses window & reports danglingSymlink
        let realTargetURL = tempDir.appendingPathComponent("real-archive.dmg")
        let symlinkURL = tempDir.appendingPathComponent("alias-archive.dmg")
        try Data("symlink payload".utf8).write(to: realTargetURL)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTargetURL)

        let symlinkInitial = routeRequest(QuickSHARequest(rawPath: symlinkURL.path, extraCount: 0))
        guard case .createdNew(let symlinkWindowID, let symlinkCoordinator, true) = symlinkInitial else {
            Issue.record("Expected symlink initial route to create a new window")
            return
        }
        #expect(registry.count == 2)
        symlinkCoordinator.startHashing()
        await symlinkCoordinator.waitForActiveHash()
        if case .ready(let digest, _) = symlinkCoordinator.hashState {
            symlinkCoordinator.updateExpectedInput(digest)
        }
        #expect(symlinkCoordinator.verdict?.tone == .good)

        try FileManager.default.removeItem(at: realTargetURL)
        let danglingRoute = routeRequest(QuickSHARequest(rawPath: symlinkURL.path, extraCount: 0))
        guard case .focusedExisting(let danglingWindowID, _, _) = danglingRoute else {
            Issue.record("Expected dangling-symlink reinvocation to reuse existing window")
            return
        }
        #expect(danglingWindowID == symlinkWindowID)
        #expect(registry.count == 2)
        #expect(symlinkCoordinator.hashState == .failed(.danglingSymlink))
        #expect(symlinkCoordinator.verdict == nil)
    }

    @Test("Reinvocation resolution failure during active hashing cancels in-flight hash and rejects its late completion")
    func reinvocationFailureCancelsInFlightHash() async {
        let hasher = ControlledHasher()
        let shouldFail = OSAllocatedUnfairLock<Bool>(initialState: false)
        let target = sampleTarget

        let resolver: @Sendable (String) -> Result<ResolvedFileTarget, FileTargetError> = { _ in
            if shouldFail.withLock({ $0 }) {
                return .failure(.fileNotFound)
            }
            return .success(target)
        }

        let registry = VerificationWindowRegistry<Int>(resolver: resolver)
        var nextWindowID = 0

        let initialRoute = registry.route(
            request: QuickSHARequest(rawPath: target.originalPath, extraCount: 0),
            makeSession: { resolution, req in
                switch resolution {
                case .success(let resolved):
                    return VerificationSessionCoordinator(
                        target: resolved,
                        extraCount: req.extraCount,
                        hasher: hasher,
                        homebrewClient: ControlledHomebrewClient(),
                        resolver: resolver
                    )
                case .failure(let error):
                    return VerificationSessionCoordinator(
                        rawPath: req.rawPath,
                        resolutionError: error,
                        extraCount: req.extraCount,
                        hasher: hasher,
                        homebrewClient: ControlledHomebrewClient(),
                        resolver: resolver
                    )
                }
            },
            registerNewWindow: { _ in
                nextWindowID += 1
                return nextWindowID
            }
        )

        guard case .createdNew(let windowID, let coordinator, true) = initialRoute else {
            Issue.record("Expected new window")
            return
        }

        coordinator.startHashing()
        await hasher.waitForCallCount(1)
        #expect(coordinator.hashGeneration == 1)

        // File vanishes while hashing is still in flight
        shouldFail.withLock { $0 = true }
        let reinvokeRoute = registry.route(
            request: QuickSHARequest(rawPath: target.originalPath, extraCount: 0),
            makeSession: { _, _ in
                Issue.record("Should not create a second session on reinvocation")
                return coordinator
            },
            registerNewWindow: { _ in
                nextWindowID += 1
                return nextWindowID
            }
        )

        guard case .focusedExisting(let matchedID, _, .focusAndRecompute) = reinvokeRoute else {
            Issue.record("Expected focusedExisting on failed reinvocation")
            return
        }
        #expect(matchedID == windowID)
        #expect(registry.count == 1)
        #expect(hasher.wasCancelled(callIndex: 0))
        #expect(coordinator.hashGeneration == 2)
        #expect(coordinator.hashState == .failed(.fileNotFound))
        #expect(coordinator.verdict == nil)

        // Late completion from cancelled call 0 arrives and must be ignored
        hasher.complete(callIndex: 0, outcome: .completed(digest: shaA, snapshot: snap1))
        await coordinator.waitForHashGeneration(1)
        #expect(coordinator.hashState == .failed(.fileNotFound))
        #expect(coordinator.verdict == nil)
    }

    @Test("Dangling unseen relative/absolute symlinks match existing canonical window and symlink loops terminate cleanly")
    func danglingUnseenSymlinkMatchesCanonicalWindowAndLoopTerminates() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quicksha-dangling-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archiveURL = tempDir.appendingPathComponent("archive.dmg")
        let relAliasURL = tempDir.appendingPathComponent("rel-alias.dmg")
        let absAliasURL = tempDir.appendingPathComponent("abs-alias.dmg")
        let hop2URL = tempDir.appendingPathComponent("hop2.dmg")
        let hop1URL = tempDir.appendingPathComponent("hop1.dmg")

        try Data("canonical archive bytes".utf8).write(to: archiveURL)
        try FileManager.default.createSymbolicLink(atPath: relAliasURL.path, withDestinationPath: "archive.dmg")
        try FileManager.default.createSymbolicLink(atPath: absAliasURL.path, withDestinationPath: archiveURL.path)
        try FileManager.default.createSymbolicLink(atPath: hop2URL.path, withDestinationPath: "archive.dmg")
        try FileManager.default.createSymbolicLink(atPath: hop1URL.path, withDestinationPath: "hop2.dmg")

        let registry = VerificationWindowRegistry<Int>()
        var nextWindowID = 0

        func routeRequest(_ request: QuickSHARequest) -> VerificationWindowRegistry<Int>.RouteResult {
            registry.route(
                request: request,
                makeSession: { resolution, req in
                    switch resolution {
                    case .success(let resolved):
                        return VerificationSessionCoordinator(
                            target: resolved,
                            extraCount: req.extraCount,
                            homebrewClient: ControlledHomebrewClient()
                        )
                    case .failure(let error):
                        return VerificationSessionCoordinator(
                            rawPath: req.rawPath,
                            resolutionError: error,
                            extraCount: req.extraCount,
                            homebrewClient: ControlledHomebrewClient()
                        )
                    }
                },
                registerNewWindow: { _ in
                    nextWindowID += 1
                    return nextWindowID
                }
            )
        }

        // 1. Open canonical /D/archive.dmg (neither alias has ever been opened) and verify green match
        let initialRoute = routeRequest(QuickSHARequest(rawPath: archiveURL.path, extraCount: 0))
        guard case .createdNew(let windowID, let coordinator, true) = initialRoute else {
            Issue.record("Expected initial canonical route to create a new window")
            return
        }
        #expect(registry.count == 1)

        coordinator.startHashing()
        await coordinator.waitForActiveHash()

        guard case .ready(let digest, _) = coordinator.hashState else {
            Issue.record("Expected ready hash state, got \(coordinator.hashState)")
            return
        }
        coordinator.updateExpectedInput(digest)
        #expect(coordinator.verdict?.tone == .good)
        let genAfterGreen = coordinator.hashGeneration

        // 2. Delete /D/archive.dmg and reinvoke through unseen relative symlink /D/rel-alias.dmg
        try FileManager.default.removeItem(at: archiveURL)
        #expect(FileTargetResolver.resolve(path: relAliasURL.path) == .failure(.danglingSymlink))

        let relRoute = routeRequest(QuickSHARequest(rawPath: relAliasURL.path, extraCount: 0))
        guard case .focusedExisting(let relWindowID, let relCoordinator, let relAction) = relRoute else {
            Issue.record("Expected unseen relative dangling symlink to match existing canonical window")
            return
        }
        #expect(relWindowID == windowID)
        #expect(relCoordinator === coordinator)
        #expect(relAction == .focusAndRecompute)
        #expect(registry.count == 1)
        #expect(nextWindowID == 1)
        #expect(coordinator.hashGeneration == genAfterGreen + 1)
        #expect(coordinator.hashState == .failed(.danglingSymlink))
        #expect(coordinator.verdict == nil)

        // 3. Recreate /D/archive.dmg, restore green match, delete again, then reinvoke through unseen absolute symlink /D/abs-alias.dmg
        try Data("canonical archive bytes".utf8).write(to: archiveURL)
        let restoredRoute = routeRequest(QuickSHARequest(rawPath: archiveURL.path, extraCount: 0))
        guard case .focusedExisting(let restoredWindowID, _, .focusAndRecompute) = restoredRoute else {
            Issue.record("Expected recreated canonical file to reuse existing window")
            return
        }
        #expect(restoredWindowID == windowID)
        await coordinator.waitForActiveHash()
        #expect(coordinator.verdict?.tone == .good)
        let genAfterRestored = coordinator.hashGeneration

        try FileManager.default.removeItem(at: archiveURL)
        #expect(FileTargetResolver.resolve(path: absAliasURL.path) == .failure(.danglingSymlink))

        let absRoute = routeRequest(QuickSHARequest(rawPath: absAliasURL.path, extraCount: 0))
        guard case .focusedExisting(let absWindowID, let absCoordinator, let absAction) = absRoute else {
            Issue.record("Expected unseen absolute dangling symlink to match existing canonical window")
            return
        }
        #expect(absWindowID == windowID)
        #expect(absCoordinator === coordinator)
        #expect(absAction == .focusAndRecompute)
        #expect(registry.count == 1)
        #expect(nextWindowID == 1)
        #expect(coordinator.hashGeneration == genAfterRestored + 1)
        #expect(coordinator.hashState == .failed(.danglingSymlink))
        #expect(coordinator.verdict == nil)

        // 4. Multi-hop unseen dangling chain (hop1 -> hop2 -> archive.dmg) also matches existing window
        let multiHopRoute = routeRequest(QuickSHARequest(rawPath: hop1URL.path, extraCount: 0))
        guard case .focusedExisting(let multiHopWindowID, _, .focusAndRecompute) = multiHopRoute else {
            Issue.record("Expected unseen multi-hop dangling symlink to match existing canonical window")
            return
        }
        #expect(multiHopWindowID == windowID)
        #expect(registry.count == 1)
        #expect(coordinator.hashState == .failed(.danglingSymlink))
        #expect(coordinator.verdict == nil)

        // 5. Symlink loop (a -> b, b -> a) terminates cleanly without hanging
        let loopAURL = tempDir.appendingPathComponent("loop-a.dmg")
        let loopBURL = tempDir.appendingPathComponent("loop-b.dmg")
        try FileManager.default.createSymbolicLink(atPath: loopAURL.path, withDestinationPath: "loop-b.dmg")
        try FileManager.default.createSymbolicLink(atPath: loopBURL.path, withDestinationPath: "loop-a.dmg")

        let loopKeys = VerificationWindowRegistry<Int>.normalizedLookupPaths(for: loopAURL.path)
        #expect(loopKeys.contains(loopAURL.path))
        #expect(loopKeys.contains(loopBURL.path))

        let loopRoute = routeRequest(QuickSHARequest(rawPath: loopAURL.path, extraCount: 0))
        guard case .createdNew(let loopWindowID, let loopCoordinator, false) = loopRoute else {
            Issue.record("Expected symlink loop to create a failed error window without hanging")
            return
        }
        #expect(loopWindowID == 2)
        #expect(loopCoordinator.hashState == .failed(.danglingSymlink))

        // Reinvoking through the other half of the loop reuses the same error window without hanging
        let loopBRoute = routeRequest(QuickSHARequest(rawPath: loopBURL.path, extraCount: 0))
        guard case .focusedExisting(let loopBWindowID, _, .focusAndRecompute) = loopBRoute else {
            Issue.record("Expected loop partner symlink to reuse loop window")
            return
        }
        #expect(loopBWindowID == loopWindowID)
        #expect(registry.count == 2)
    }
}
