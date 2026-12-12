import CryptoKit
import Darwin
import Foundation

public struct FileIdentitySnapshot: Sendable, Equatable {
    public let device: UInt64
    public let inode: UInt64
    public let fileSize: UInt64
    public let modificationSeconds: Int64
    public let modificationNanoseconds: Int64

    public init(
        device: UInt64,
        inode: UInt64,
        fileSize: UInt64,
        modificationSeconds: Int64,
        modificationNanoseconds: Int64
    ) {
        self.device = device
        self.inode = inode
        self.fileSize = fileSize
        self.modificationSeconds = modificationSeconds
        self.modificationNanoseconds = modificationNanoseconds
    }

    internal init(statBuffer: stat) {
        self.device = UInt64(bitPattern: Int64(statBuffer.st_dev))
        self.inode = UInt64(statBuffer.st_ino)
        self.fileSize = statBuffer.st_size >= 0 ? UInt64(statBuffer.st_size) : 0
        self.modificationSeconds = Int64(statBuffer.st_mtimespec.tv_sec)
        self.modificationNanoseconds = Int64(statBuffer.st_mtimespec.tv_nsec)
    }

    public static func current(atCanonicalPath path: String) -> FileIdentitySnapshot? {
        guard !path.isEmpty, !path.utf8.contains(0) else {
            return nil
        }
        var statBuffer = stat()
        guard stat(path, &statBuffer) == 0 else {
            return nil
        }
        guard (statBuffer.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return FileIdentitySnapshot(statBuffer: statBuffer)
    }
}

public struct ResolvedFileTarget: Sendable, Equatable {
    public let originalPath: String
    public let canonicalPath: String
    public let displayName: String

    public init(originalPath: String, canonicalPath: String, displayName: String) {
        self.originalPath = originalPath
        self.canonicalPath = canonicalPath
        self.displayName = displayName
    }
}

public enum FileTargetError: Error, Sendable, Equatable {
    case invalidPath
    case fileNotFound
    case danglingSymlink
    case isDirectoryOrPackage
    case notRegularFile
    case permissionDenied
    case ioFailure(code: Int32)

    public var localizedMessage: String {
        switch self {
        case .invalidPath:
            return "The file path is invalid."
        case .fileNotFound:
            return "This file could not be found."
        case .danglingSymlink:
            return "This symbolic link points to a missing file."
        case .isDirectoryOrPackage:
            return "Quick SHA only hashes single files, not folders."
        case .notRegularFile:
            return "Quick SHA only hashes regular files."
        case .permissionDenied:
            return "Quick SHA does not have permission to read this file."
        case .ioFailure:
            return "Could not read this file."
        }
    }
}

public struct HashProgress: Sendable, Equatable {
    public let bytesRead: UInt64
    public let totalBytes: UInt64
    public let fractionCompleted: Double?

    public init(bytesRead: UInt64, totalBytes: UInt64, fractionCompleted: Double?) {
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        self.fractionCompleted = fractionCompleted
    }

    public init(bytesRead: UInt64, totalBytes: UInt64) {
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        if totalBytes > 0 {
            self.fractionCompleted = min(1.0, max(0.0, Double(bytesRead) / Double(totalBytes)))
        } else {
            self.fractionCompleted = nil
        }
    }
}

public enum HashOutcome: Sendable, Equatable {
    case completed(digest: String, snapshot: FileIdentitySnapshot)
    case fileChangedDuringHashing
    case cancelled
    case failed(FileTargetError)
}

public enum FileTargetResolver {
    public static func resolve(path: String) -> Result<ResolvedFileTarget, FileTargetError> {
        guard !path.isEmpty, path.hasPrefix("/"), !path.utf8.contains(0) else {
            return .failure(.invalidPath)
        }

        var lstatBuffer = stat()
        if Darwin.lstat(path, &lstatBuffer) != 0 {
            return .failure(mapErrno(errno, isSymlink: false))
        }

        let isSymlink = (lstatBuffer.st_mode & S_IFMT) == S_IFLNK

        guard let resolvedPointer = Darwin.realpath(path, nil) else {
            return .failure(mapErrno(errno, isSymlink: isSymlink))
        }
        defer { Darwin.free(resolvedPointer) }

        let canonicalPath = String(cString: resolvedPointer)

        var targetStat = stat()
        if stat(canonicalPath, &targetStat) != 0 {
            return .failure(mapErrno(errno, isSymlink: isSymlink))
        }

        let fileType = targetStat.st_mode & S_IFMT
        if fileType == S_IFDIR {
            return .failure(.isDirectoryOrPackage)
        }
        if fileType != S_IFREG {
            return .failure(.notRegularFile)
        }

        let displayName = URL(fileURLWithPath: canonicalPath).lastPathComponent
        return .success(
            ResolvedFileTarget(
                originalPath: path,
                canonicalPath: canonicalPath,
                displayName: displayName
            )
        )
    }

    internal static func mapErrno(_ code: Int32, isSymlink: Bool) -> FileTargetError {
        switch code {
        case ENOENT, ENOTDIR:
            return isSymlink ? .danglingSymlink : .fileNotFound
        case ELOOP:
            return isSymlink ? .danglingSymlink : .ioFailure(code: code)
        case EISDIR:
            return .isDirectoryOrPackage
        case EACCES, EPERM:
            return .permissionDenied
        case ENXIO:
            return .notRegularFile
        default:
            return .ioFailure(code: code)
        }
    }
}

public protocol FileHashing: Sendable {
    func hashFile(
        atCanonicalPath canonicalPath: String,
        onStarted: (@Sendable (FileIdentitySnapshot) -> Void)?,
        onChunkRead: (@Sendable () async -> Void)?,
        onProgress: @escaping @Sendable (HashProgress) -> Void
    ) async -> HashOutcome
}

public extension FileHashing {
    func hashFile(
        atCanonicalPath canonicalPath: String,
        onStarted: (@Sendable (FileIdentitySnapshot) -> Void)? = nil,
        onChunkRead: (@Sendable () async -> Void)? = nil,
        onProgress: @escaping @Sendable (HashProgress) -> Void = { _ in }
    ) async -> HashOutcome {
        await hashFile(
            atCanonicalPath: canonicalPath,
            onStarted: onStarted,
            onChunkRead: onChunkRead,
            onProgress: onProgress
        )
    }
}

public struct FileHasher: FileHashing, Sendable {
    public let chunkSize: Int

    public init(chunkSize: Int = 1_048_576) {
        self.chunkSize = max(1, chunkSize)
    }

    public func hashFile(
        atCanonicalPath canonicalPath: String,
        onStarted: (@Sendable (FileIdentitySnapshot) -> Void)? = nil,
        onChunkRead: (@Sendable () async -> Void)? = nil,
        onProgress: @escaping @Sendable (HashProgress) -> Void = { _ in }
    ) async -> HashOutcome {
        if Task.isCancelled {
            return .cancelled
        }

        let effectiveChunkSize = self.chunkSize
        let workerTask = Task.detached(priority: .userInitiated) { () -> HashOutcome in
            await Self.performHash(
                canonicalPath: canonicalPath,
                chunkSize: effectiveChunkSize,
                onStarted: onStarted,
                onChunkRead: onChunkRead,
                onProgress: onProgress
            )
        }

        return await withTaskCancellationHandler {
            await workerTask.value
        } onCancel: {
            workerTask.cancel()
        }
    }

    private static func performHash(
        canonicalPath: String,
        chunkSize: Int,
        onStarted: (@Sendable (FileIdentitySnapshot) -> Void)?,
        onChunkRead: (@Sendable () async -> Void)?,
        onProgress: @escaping @Sendable (HashProgress) -> Void
    ) async -> HashOutcome {
        guard !canonicalPath.isEmpty, canonicalPath.hasPrefix("/"), !canonicalPath.utf8.contains(0) else {
            return .failed(.invalidPath)
        }

        if Task.isCancelled {
            return .cancelled
        }

        let fd = Darwin.open(canonicalPath, O_RDONLY | O_NONBLOCK)
        if fd < 0 {
            return .failed(FileTargetResolver.mapErrno(errno, isSymlink: false))
        }
        defer { Darwin.close(fd) }

        var initialStat = stat()
        if Darwin.fstat(fd, &initialStat) != 0 {
            return .failed(FileTargetResolver.mapErrno(errno, isSymlink: false))
        }

        let fileType = initialStat.st_mode & S_IFMT
        if fileType == S_IFDIR {
            return .failed(.isDirectoryOrPackage)
        }
        if fileType != S_IFREG {
            return .failed(.notRegularFile)
        }

        let initialSnapshot = FileIdentitySnapshot(statBuffer: initialStat)

        let currentFlags = Darwin.fcntl(fd, F_GETFL)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK)
        }

        if Task.isCancelled {
            return .cancelled
        }

        onStarted?(initialSnapshot)

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var hasher = SHA256()
        var totalBytesRead: UInt64 = 0

        while true {
            if Task.isCancelled {
                return .cancelled
            }

            let readCount: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return Darwin.read(fd, baseAddress, chunkSize)
            }

            if readCount < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                return .failed(FileTargetResolver.mapErrno(err, isSymlink: false))
            }

            if readCount == 0 {
                break
            }

            buffer.withUnsafeBytes { rawBuffer in
                if let baseAddress = rawBuffer.baseAddress {
                    let slice = UnsafeRawBufferPointer(start: baseAddress, count: readCount)
                    hasher.update(bufferPointer: slice)
                }
            }

            totalBytesRead += UInt64(readCount)
            onProgress(HashProgress(bytesRead: totalBytesRead, totalBytes: initialSnapshot.fileSize))

            if let onChunkRead {
                await onChunkRead()
            }
        }

        if Task.isCancelled {
            return .cancelled
        }

        var endStat = stat()
        if Darwin.fstat(fd, &endStat) != 0 {
            return .failed(FileTargetResolver.mapErrno(errno, isSymlink: false))
        }
        let endSnapshot = FileIdentitySnapshot(statBuffer: endStat)

        guard endSnapshot == initialSnapshot, totalBytesRead == initialSnapshot.fileSize else {
            return .fileChangedDuringHashing
        }

        var pathStat = stat()
        guard stat(canonicalPath, &pathStat) == 0 else {
            return .fileChangedDuringHashing
        }
        let pathSnapshot = FileIdentitySnapshot(statBuffer: pathStat)
        guard pathSnapshot.device == initialSnapshot.device,
              pathSnapshot.inode == initialSnapshot.inode,
              pathSnapshot == initialSnapshot else {
            return .fileChangedDuringHashing
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return .completed(digest: digest, snapshot: initialSnapshot)
    }
}
