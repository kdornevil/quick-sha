import Darwin
import Foundation
import os
import QuickSHACore
import Testing

@Suite("FileHasher and FileTargetResolver")
struct FileHasherTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quicksha-filehasher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shasum256(forPath path: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
        return String(output.prefix(64))
    }

    @Test("Streaming SHA-256 matches /usr/bin/shasum -a 256 on multi-chunk file")
    func multiChunkMatchesShasum() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("sample.bin")
        let payload = Data((0..<150_000).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()
        let expected = try shasum256(forPath: resolved.canonicalPath)

        let progressUpdates = OSAllocatedUnfairLock<[HashProgress]>(initialState: [])
        let hasher = FileHasher(chunkSize: 16_384)
        let outcome = await hasher.hashFile(
            atCanonicalPath: resolved.canonicalPath,
            onProgress: { progress in
                progressUpdates.withLock { $0.append(progress) }
            }
        )

        guard case .completed(let digest, let snapshot) = outcome else {
            Issue.record("Expected completed outcome, got \(outcome)")
            return
        }

        #expect(digest == expected)
        #expect(snapshot.fileSize == UInt64(payload.count))
        let updates = progressUpdates.withLock { $0 }
        #expect(updates.count > 1)
        #expect(updates.last?.bytesRead == UInt64(payload.count))
        #expect(updates.last?.fractionCompleted == 1.0)
    }

    @Test("Empty file hashes to standard SHA-256 of empty bytes")
    func emptyFileHash() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("empty.dmg")
        try Data().write(to: fileURL)

        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()
        let outcome = await FileHasher().hashFile(atCanonicalPath: resolved.canonicalPath)

        guard case .completed(let digest, let snapshot) = outcome else {
            Issue.record("Expected completed outcome, got \(outcome)")
            return
        }
        #expect(digest == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(snapshot.fileSize == 0)
    }

    @Test("onStarted emits initial metadata snapshot before first chunk read")
    func onStartedPrecedesChunkRead() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("ordered.bin")
        try Data(repeating: 0x41, count: 1024).write(to: fileURL)
        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()

        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        let startedSnapshot = OSAllocatedUnfairLock<FileIdentitySnapshot?>(initialState: nil)

        let hasher = FileHasher(chunkSize: 256)
        let outcome = await hasher.hashFile(
            atCanonicalPath: resolved.canonicalPath,
            onStarted: { snapshot in
                startedSnapshot.withLock { $0 = snapshot }
                events.withLock { $0.append("started") }
            },
            onChunkRead: {
                events.withLock { $0.append("chunk") }
            },
            onProgress: { _ in
                events.withLock { $0.append("progress") }
            }
        )

        guard case .completed(_, let finalSnapshot) = outcome else {
            Issue.record("Expected completed outcome, got \(outcome)")
            return
        }

        let recordedEvents = events.withLock { $0 }
        #expect(recordedEvents.first == "started")
        #expect(recordedEvents.filter { $0 == "chunk" }.count == 4)
        #expect(startedSnapshot.withLock { $0 } == finalSnapshot)
    }

    @Test("Mid-stream in-place overwrite is detected as fileChangedDuringHashing")
    func midStreamInPlaceOverwrite() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("mutating.bin")
        try Data(repeating: 0x11, count: 4096).write(to: fileURL)
        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()

        let didMutate = OSAllocatedUnfairLock<Bool>(initialState: false)
        let canonicalPath = resolved.canonicalPath
        let hasher = FileHasher(chunkSize: 512)

        let outcome = await hasher.hashFile(
            atCanonicalPath: canonicalPath,
            onChunkRead: {
                let shouldMutate = didMutate.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                if shouldMutate {
                    try? await Task.sleep(for: .milliseconds(10))
                    if let handle = FileHandle(forUpdatingAtPath: canonicalPath) {
                        try? handle.seek(toOffset: 0)
                        try? handle.write(contentsOf: Data(repeating: 0x22, count: 64))
                        try? handle.close()
                    }
                }
            }
        )

        #expect(outcome == .fileChangedDuringHashing)
    }

    @Test("Mid-stream atomic rename replacement is detected as fileChangedDuringHashing")
    func midStreamAtomicReplacement() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("atomic.bin")
        let replacementURL = tempDir.appendingPathComponent("replacement.bin")
        try Data(repeating: 0x33, count: 4096).write(to: fileURL)
        try Data(repeating: 0x44, count: 4096).write(to: replacementURL)
        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()

        let didReplace = OSAllocatedUnfairLock<Bool>(initialState: false)
        let canonicalPath = resolved.canonicalPath
        let replacementPath = replacementURL.path
        let hasher = FileHasher(chunkSize: 512)

        let outcome = await hasher.hashFile(
            atCanonicalPath: canonicalPath,
            onChunkRead: {
                let shouldReplace = didReplace.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                if shouldReplace {
                    _ = Darwin.rename(replacementPath, canonicalPath)
                }
            }
        )

        #expect(outcome == .fileChangedDuringHashing)
    }

    @Test("Task cancellation cancels mid-stream cleanly")
    func midStreamCancellation() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("large.bin")
        try Data(repeating: 0x55, count: 16_384).write(to: fileURL)
        let resolved = try FileTargetResolver.resolve(path: fileURL.path).get()

        let chunkCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let hasher = FileHasher(chunkSize: 512)

        let task = Task {
            await hasher.hashFile(
                atCanonicalPath: resolved.canonicalPath,
                onChunkRead: {
                    let count = chunkCount.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if count == 2 {
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
            )
        }

        // Wait until first chunk has been read, then cancel.
        while chunkCount.withLock({ $0 }) < 2 {
            await Task.yield()
        }
        task.cancel()

        let outcome = await task.value
        #expect(outcome == .cancelled)
        #expect(chunkCount.withLock({ $0 }) < 32)
    }

    @Test("Resolver and hasher reject directories, package bundles, missing files, dangling symlinks, and FIFOs")
    func fileTargetErrorHandling() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Directory
        let dirURL = tempDir.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        #expect(FileTargetResolver.resolve(path: dirURL.path) == .failure(.isDirectoryOrPackage))
        #expect(await FileHasher().hashFile(atCanonicalPath: dirURL.path) == .failed(.isDirectoryOrPackage))

        // Package bundle (.app directory)
        let appBundleURL = tempDir.appendingPathComponent("Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundleURL, withIntermediateDirectories: true)
        #expect(FileTargetResolver.resolve(path: appBundleURL.path) == .failure(.isDirectoryOrPackage))

        // Missing file
        let missingPath = tempDir.appendingPathComponent("does-not-exist.dmg").path
        #expect(FileTargetResolver.resolve(path: missingPath) == .failure(.fileNotFound))
        #expect(await FileHasher().hashFile(atCanonicalPath: missingPath) == .failed(.fileNotFound))

        // Dangling symlink
        let danglingURL = tempDir.appendingPathComponent("dangling.dmg")
        try FileManager.default.createSymbolicLink(atPath: danglingURL.path, withDestinationPath: missingPath)
        #expect(FileTargetResolver.resolve(path: danglingURL.path) == .failure(.danglingSymlink))

        // Valid symlink resolves to canonical target
        let targetURL = tempDir.appendingPathComponent("real-file.dmg")
        try Data("hello".utf8).write(to: targetURL)
        let validLinkURL = tempDir.appendingPathComponent("link-file.dmg")
        try FileManager.default.createSymbolicLink(atPath: validLinkURL.path, withDestinationPath: targetURL.path)
        let resolvedLink = try FileTargetResolver.resolve(path: validLinkURL.path).get()
        let resolvedTarget = try FileTargetResolver.resolve(path: targetURL.path).get()
        #expect(resolvedLink.canonicalPath == resolvedTarget.canonicalPath)
        #expect(resolvedLink.displayName == "real-file.dmg")

        // Relative path rejected
        #expect(FileTargetResolver.resolve(path: "relative/file.dmg") == .failure(.invalidPath))

        // FIFO rejected without blocking
        let fifoPath = tempDir.appendingPathComponent("test.fifo").path
        #expect(Darwin.mkfifo(fifoPath, 0o600) == 0)
        #expect(FileTargetResolver.resolve(path: fifoPath) == .failure(.notRegularFile))
        let fifoOutcome = await FileHasher().hashFile(atCanonicalPath: fifoPath)
        #expect(fifoOutcome == .failed(.notRegularFile))
    }
}
