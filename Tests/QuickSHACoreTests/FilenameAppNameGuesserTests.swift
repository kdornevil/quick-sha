import QuickSHACore
import Testing

@Suite("FilenameAppNameGuesser")
struct FilenameAppNameGuesserTests {
    @Test("Strips extensions, version tokens, and arch tags while preserving product casing")
    func standardGuesses() {
        #expect(FilenameAppNameGuesser.guess(fromFilename: "qBittorrent-5.2.3.dmg") == "qBittorrent")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Firefox 162.0.dmg") == "Firefox")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "vlc-3.0.24-intel64.dmg") == "vlc")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Obsidian-1.7.7-universal.dmg") == "Obsidian")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "App_v1.2.0_x86_64.pkg") == "App")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Docker-4.35.0-arm64.tar.gz") == "Docker")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "MyTool-2.1.0-macos-arm64.tgz") == "MyTool")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "VisualStudioCode-darwin-universal.app.zip") == "VisualStudioCode")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Ubuntu-24.04-arm64.iso") == "Ubuntu")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "1Password-8.10.2.dmg") == "1Password")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "iTerm2-3_5_0.zip") == "iTerm2")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "SomeApp (arm64).dmg") == "SomeApp")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Archive.1.2.3.tar.bz2") == "Archive")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Archive-1.2.3.tar.xz") == "Archive")
    }

    @Test("Handles edge cases cleanly without returning empty for non-empty names")
    func edgeCases() {
        #expect(FilenameAppNameGuesser.guess(fromFilename: "") == "")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "   ") == "")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "1.2.3.dmg") == "1.2.3")
        #expect(FilenameAppNameGuesser.guess(fromFilename: "Maccy-2.0.0.dmg") == "Maccy")
    }
}
