import Foundation
import QuickSHACore
import Testing

@Suite("Quick Action workflow and bundle metadata")
struct QuickActionWorkflowTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // QuickSHACoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private static var appInfoPlistURL: URL {
        repoRoot.appendingPathComponent("Resources/Info.plist")
    }

    private static var quickActionInfoPlistURL: URL {
        repoRoot.appendingPathComponent("Resources/QuickAction/Info.plist")
    }

    private static var documentWflowURL: URL {
        repoRoot.appendingPathComponent("Resources/QuickAction/document.wflow")
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quicksha-workflow-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadPlistDictionary(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let dict = plist as? [String: Any] else {
            throw NSError(domain: "QuickActionWorkflowTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Expected dictionary plist at \(url.path)"
            ])
        }
        return dict
    }

    private func extractWorkflowCommandString() throws -> String {
        let root = try loadPlistDictionary(at: Self.documentWflowURL)
        let actions = root["actions"] as? [[String: Any]]
        let firstAction = actions?.first?["action"] as? [String: Any]
        let params = firstAction?["ActionParameters"] as? [String: Any]
        guard let command = params?["COMMAND_STRING"] as? String, !command.isEmpty else {
            throw NSError(domain: "QuickActionWorkflowTests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not extract COMMAND_STRING from document.wflow"
            ])
        }
        return command
    }

    private struct ScriptExecutionResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let openedURLs: [String]
    }

    private func runWorkflowScript(
        arguments: [String],
        osascriptStubBody: String? = nil
    ) throws -> ScriptExecutionResult {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let openLogURL = tempDir.appendingPathComponent("opened-urls.log")
        let openStubURL = tempDir.appendingPathComponent("stub-open.sh")
        let openStubContent = """
        #!/bin/sh
        printf '%s\\n' "$1" >> '\(openLogURL.path)'
        """
        try openStubContent.write(to: openStubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: openStubURL.path)

        var command = try extractWorkflowCommandString()
        #expect(command.contains("/usr/bin/open"))
        #expect(command.contains("/usr/bin/osascript"))

        command = command.replacingOccurrences(of: "/usr/bin/open", with: "'\(openStubURL.path)'")

        if let osascriptStubBody {
            let osascriptStubURL = tempDir.appendingPathComponent("stub-osascript.sh")
            try osascriptStubBody.write(to: osascriptStubURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: osascriptStubURL.path)
            command = command.replacingOccurrences(of: "/usr/bin/osascript", with: "'\(osascriptStubURL.path)'")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command, "--"] + arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdout = String(decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        let openedURLs: [String]
        if FileManager.default.fileExists(atPath: openLogURL.path) {
            let rawLog = try String(contentsOf: openLogURL, encoding: .utf8)
            openedURLs = rawLog
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
        } else {
            openedURLs = []
        }

        return ScriptExecutionResult(
            exitCode: process.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            openedURLs: openedURLs
        )
    }

    @Test("plutil -lint passes for app Info.plist, Quick Action Info.plist, and document.wflow")
    func plutilLintPassesForAllPlists() throws {
        let targets = [
            Self.appInfoPlistURL,
            Self.quickActionInfoPlistURL,
            Self.documentWflowURL
        ]

        for url in targets {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
            process.arguments = ["-lint", url.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(process.terminationStatus == 0, "plutil failed for \(url.path): \(output)")
        }
    }

    @Test("Resources/Info.plist registers quicksha URL scheme and omits CFBundleDocumentTypes")
    func appInfoPlistMetadata() throws {
        let plist = try loadPlistDictionary(at: Self.appInfoPlistURL)

        #expect(plist["CFBundleDisplayName"] as? String == "Quick SHA")
        #expect(plist["CFBundleName"] as? String == "Quick SHA")
        #expect(plist["CFBundleIdentifier"] as? String == "local.quicksha.app")
        #expect(plist["CFBundleExecutable"] as? String == "QuickSHA")
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(plist["CFBundleDocumentTypes"] == nil)

        let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        #expect(schemes == ["quicksha"])
    }

    @Test("Resources/QuickAction/Info.plist scopes Quick Action to Finder with public.item")
    func quickActionInfoPlistMetadata() throws {
        let plist = try loadPlistDictionary(at: Self.quickActionInfoPlistURL)
        let services = try #require(plist["NSServices"] as? [[String: Any]])
        #expect(services.count == 1)

        let service = services[0]
        #expect(service["NSMessage"] as? String == "runWorkflowAsService")
        #expect(service["NSIconName"] as? String == "NSActionTemplate")
        #expect(service["NSBackgroundColorName"] as? String == "background")

        let menuItem = try #require(service["NSMenuItem"] as? [String: Any])
        #expect(menuItem["default"] as? String == "Quick SHA")

        let requiredContext = try #require(service["NSRequiredContext"] as? [String: Any])
        #expect(requiredContext["NSApplicationIdentifier"] as? String == "com.apple.finder")

        let sendFileTypes = try #require(service["NSSendFileTypes"] as? [String])
        #expect(sendFileTypes == ["public.item"])
    }

    @Test("Resources/QuickAction/document.wflow contains macOS 27.2 Finder servicesMenu metadata")
    func workflowDocumentMetadata() throws {
        let root = try loadPlistDictionary(at: Self.documentWflowURL)
        let meta = try #require(root["workflowMetaData"] as? [String: Any])

        #expect(meta["workflowTypeIdentifier"] as? String == "com.apple.Automator.servicesMenu")
        #expect(meta["applicationBundleID"] as? String == "com.apple.finder")
        #expect(meta["applicationPath"] as? String == "/System/Library/CoreServices/Finder.app")
        #expect(meta["applicationPaths"] as? [String] == ["/System/Library/CoreServices/Finder.app"])
        let bundleByPath = try #require(meta["applicationBundleIDsByPath"] as? [String: String])
        #expect(bundleByPath["/System/Library/CoreServices/Finder.app"] == "com.apple.finder")
        #expect(meta["serviceApplicationBundleID"] as? String == "com.apple.finder")
        #expect(meta["serviceApplicationPath"] as? String == "/System/Library/CoreServices/Finder.app")
        #expect(meta["inputTypeIdentifier"] as? String == "com.apple.Automator.fileSystemObject")
        #expect(meta["serviceInputTypeIdentifier"] as? String == "com.apple.Automator.fileSystemObject")
        #expect(meta["outputTypeIdentifier"] as? String == "com.apple.Automator.nothing")
        #expect(meta["serviceOutputTypeIdentifier"] as? String == "com.apple.Automator.nothing")
        #expect(meta["presentationMode"] as? Int == 15)
        #expect(meta["processesInput"] as? Bool == false)
        #expect(meta["serviceProcessesInput"] as? Bool == false)
        #expect(meta["useAutomaticInputType"] as? Bool == false)

        let actions = try #require(root["actions"] as? [[String: Any]])
        #expect(actions.count == 1)
        let action = try #require(actions[0]["action"] as? [String: Any])
        let params = try #require(action["ActionParameters"] as? [String: Any])
        #expect(params["shell"] as? String == "/bin/zsh")
        #expect(params["inputMethod"] as? Int == 1)
        #expect(params["CheckedForUserDefaultShell"] as? Bool == true)
    }

    @Test("Workflow script exits 0 without calling open when invoked with zero arguments")
    func zeroArgumentsDoesNotCallOpen() throws {
        let result = try runWorkflowScript(arguments: [])
        #expect(result.exitCode == 0)
        #expect(result.openedURLs.isEmpty)
    }

    @Test("Workflow script exits non-zero without calling open when encoder exits non-zero")
    func failingEncoderDoesNotCallOpen() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sample.dmg")
        try Data("hello".utf8).write(to: fileURL)

        let result = try runWorkflowScript(
            arguments: [fileURL.path],
            osascriptStubBody: "#!/bin/sh\nexit 1\n"
        )
        #expect(result.exitCode != 0)
        #expect(result.openedURLs.isEmpty)
    }

    @Test("Workflow script exits non-zero without calling open when encoder returns empty output")
    func emptyEncoderOutputDoesNotCallOpen() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sample.dmg")
        try Data("hello".utf8).write(to: fileURL)

        let result = try runWorkflowScript(
            arguments: [fileURL.path],
            osascriptStubBody: "#!/bin/sh\nexit 0\n"
        )
        #expect(result.exitCode != 0)
        #expect(result.openedURLs.isEmpty)
    }

    @Test("Workflow script handles regular file, folder-only, and mixed folder+file selections")
    func selectionFilteringAndExtraCount() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderURL = tempDir.appendingPathComponent("SomeFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let firstFileURL = tempDir.appendingPathComponent("first.dmg")
        let secondFileURL = tempDir.appendingPathComponent("second.pkg")
        try Data("1".utf8).write(to: firstFileURL)
        try Data("2".utf8).write(to: secondFileURL)

        // Single regular file
        let singleFile = try runWorkflowScript(arguments: [firstFileURL.path])
        #expect(singleFile.exitCode == 0)
        #expect(singleFile.openedURLs.count == 1)
        let parsedSingle = try QuickSHAURLParser.parse(urlString: singleFile.openedURLs[0]).get()
        #expect(parsedSingle == QuickSHARequest(rawPath: firstFileURL.path, extraCount: 0))

        // Folder-only selection passes the first folder so Quick SHA displays inline error
        let folderOnly = try runWorkflowScript(arguments: [folderURL.path])
        #expect(folderOnly.exitCode == 0)
        #expect(folderOnly.openedURLs.count == 1)
        let parsedFolder = try QuickSHAURLParser.parse(urlString: folderOnly.openedURLs[0]).get()
        #expect(parsedFolder == QuickSHARequest(rawPath: folderURL.path, extraCount: 0))

        // Mixed folder + files selects the first regular file and counts remaining items
        let mixed = try runWorkflowScript(arguments: [folderURL.path, firstFileURL.path, secondFileURL.path])
        #expect(mixed.exitCode == 0)
        #expect(mixed.openedURLs.count == 1)
        let parsedMixed = try QuickSHAURLParser.parse(urlString: mixed.openedURLs[0]).get()
        #expect(parsedMixed == QuickSHARequest(rawPath: firstFileURL.path, extraCount: 2))
    }

    @Test("Workflow script encodes tricky filenames once and round-trips through QuickSHAURLParser")
    func trickyFilenamesRoundTripThroughURLParser() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let trickyNames = [
            "My Installer 5.2.3.dmg",
            "café 日本語 1.0.dmg",
            "A&B#1.dmg",
            "Literal%20Spaces.dmg",
            "C++ Tool+2.pkg",
            "Line1\nLine2.zip"
        ]

        for name in trickyNames {
            let fileURL = tempDir.appendingPathComponent(name)
            try Data("payload".utf8).write(to: fileURL)

            let result = try runWorkflowScript(arguments: [fileURL.path])
            #expect(result.exitCode == 0, "Script failed for \(name): \(result.stderr)")
            #expect(result.openedURLs.count == 1, "Expected 1 open call for \(name)")

            let parsed = try QuickSHAURLParser.parse(urlString: result.openedURLs[0]).get()
            #expect(parsed.rawPath == fileURL.path)
            #expect(parsed.extraCount == 0)
        }
    }
}
