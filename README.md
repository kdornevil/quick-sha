# Quick SHA

Verify local SHA-256 checksums from Finder on macOS.

Quick SHA is a native macOS app and Finder Quick Action that computes a file's SHA-256 checksum locally, compares it automatically against an expected checksum, and offers an optional Homebrew cask lookup with strict artifact confirmation.

## Requirements

- macOS 14 or later
- Swift 6 toolchain (Xcode or Xcode Command Line Tools) to build from source

## Build, test, and install

Run these commands from the repository root:

```sh
swift test
./scripts/install.sh
```

`./scripts/install.sh` builds a release copy of `Quick SHA.app`, validates bundle plists with `plutil -lint`, signs the app ad hoc, installs both bundles, and refreshes macOS LaunchServices and Services registration:

| Installed item | Default path |
|---|---|
| App bundle | `/Applications/Quick SHA.app` |
| Finder Quick Action | `~/Library/Services/Quick SHA.workflow` |

If either path already exists, the script moves the existing copy to macOS Trash before replacing it.

To build an ad-hoc signed `Quick SHA.app` into a chosen directory without installing the Quick Action (moving any existing app at that path to Trash first):

```sh
./scripts/build-app.sh /tmp/quick-sha-build
```

Script options:

| Script | Option | Effect |
|---|---|---|
| `scripts/build-app.sh` | `--debug` | Build a debug configuration instead of release |
| `scripts/install.sh` | `--app-dir <dir>` | Install `Quick SHA.app` into `<dir>` instead of `/Applications` (skips Services refresh) |
| `scripts/install.sh` | `--services-dir <dir>` | Install `Quick SHA.workflow` into `<dir>` instead of `~/Library/Services` (skips Services refresh) |
| `scripts/install.sh` | `--debug` | Build and install a debug bundle |
| `scripts/install.sh` | `--no-pbs` | Skip LaunchServices and Services registration refresh |

### Enable the Quick Action in Finder

If **Quick SHA** does not appear immediately under **Quick Actions** in Finder:

1. Right-click any file in Finder, point to **Quick Actions**, and choose **Customize…** (or open **System Settings → General → Login Items & Extensions → Finder** on macOS 15+, or **System Settings → Privacy & Security → Extensions → Finder** on macOS 14).
2. Enable **Quick SHA** under Quick Actions.

## Usage

### Verify a file from Finder

Right-click a file in Finder and choose **Quick Actions → Quick SHA**. Quick SHA does not register in Finder's **Open With** menu. Opening `Quick SHA.app` directly without a file displays an empty state prompting you to start from Finder.

- **One file per window:** Each distinct file opens in its own compact window. Invoking Quick SHA again on an already-open file brings that window to the front and recalculates automatically if the file changed on disk or if a previous hash failed.
- **Multiple items selected:** Quick SHA hashes the first regular file in the selection and shows a note beneath the filename reporting how many additional items were skipped.
- **Folders and non-regular files:** Quick SHA hashes single regular files only (following symbolic links to regular files). Passing only folders, package bundles, dangling symlinks, or special files displays an inline error and suppresses comparison.
- **Streaming hash and stability check:** Files are hashed locally in 1 MiB chunks on a background task so large downloads stay responsive. When hashing finishes, **Calculated SHA-256** shows the lowercase 64-character hex digest in selectable monospace text. If the file is modified or replaced during hashing, Quick SHA discards the digest, shows a warning, and provides a **Recalculate** button. Closing a window cancels any in-flight hash or lookup.

### Compare an expected checksum

Paste or type a 64-character hexadecimal SHA-256 value into **Expected SHA-256**. Leading and trailing whitespace are trimmed and hex letters are compared case-insensitively. Comparison updates automatically on every edit and as soon as local hashing finishes, with no separate Compare button.

- **Checksum matches:** The calculated and expected SHA-256 values are identical.
- **Checksum does not match:** The two values differ.
- **Not compared:** Shown while hashing is in progress, while **Expected SHA-256** is empty, or when the entered text is not exactly 64 hexadecimal characters.

Use `Tab` to move through controls, `Return` to submit a Homebrew search, `Cmd+W` to close a window, and `Cmd+Q` to quit.

### Optional Homebrew cask lookup

**Find checksum in Homebrew** starts collapsed. Quick SHA makes no network requests on launch, when opening a file, or when expanding the section.

When expanded, **App name or Homebrew cask** is prefilled with a cleaned guess derived from the local filename (stripping common extensions, version numbers, and architecture tags) without auto-searching. Edit the query if needed, then press `Return` or click **Search**.

Quick SHA queries the official Homebrew cask JSON API (`https://formulae.brew.sh/api/cask/<token>.json`) first and falls back to the public cask index (`https://formulae.brew.sh/api/cask.json`) on HTTP 404. If multiple casks match (up to 5), select one from the list to inspect it. Editing the search box cancels any in-flight lookup and clears previous results.

To prevent comparing against the wrong file, **Use this checksum** is enabled only when every confirmation rule passes:

1. Homebrew publishes a pinned 64-character hexadecimal SHA-256 (casks with `no_check` are blocked).
2. Homebrew publishes a pinned version (casks with `latest` are blocked).
3. The cask's URL-decoded download filename has a recognized archive or installer extension and matches your local filename case-insensitively (opaque download endpoints without a concrete filename are blocked).
4. All matching macOS variants resolve to one unique SHA-256 (conflicting variants for the same filename are blocked as ambiguous).
5. Your local filename includes a matching version token without a conflicting build identifier (versionless filenames and version or build mismatches are blocked).

When a cask fails any check, Quick SHA displays **Can't confirm this artifact** with the specific reason and does not show **Use this checksum**. Paste a verified checksum manually into **Expected SHA-256** instead.

When a result is confirmed, the card shows the cask name, version, variant (file type and macOS architecture coverage), artifact filename, API source, and SHA-256. Clicking **Use this checksum** fills **Expected SHA-256**, adds a source note beneath the field, runs the comparison, and moves keyboard focus to **Expected SHA-256**. Editing **Expected SHA-256** manually clears the source note.

### Launch from Terminal

To open a file directly without Finder (for example, during local testing), pass `--file`:

```sh
"/Applications/Quick SHA.app/Contents/MacOS/QuickSHA" --file /path/to/file.dmg
```

## Privacy and local-only boundary

- File contents and local file paths never leave your Mac.
- Zero network calls happen unless you expand **Find checksum in Homebrew** and submit a search.
- Lookups send only the search term you submit (or fetch the public cask index) over HTTPS to `https://formulae.brew.sh/api/...`. Release builds reject non-HTTPS URLs and redirects outside `https://formulae.brew.sh`, and Quick SHA never fetches a cask's download URL.
- Index searches cache `cask-index.json` and `cask-index.etag` locally in `~/Library/Caches/Quick SHA/` for conditional `If-None-Match` revalidation.
- The `quicksha://` URL scheme used by the Finder Quick Action accepts only a local file path (`quicksha://verify?path=<encoded-path>` and optional `extraCount`) and cannot populate **Expected SHA-256**, change the API endpoint, or start a network request.

## Signing, Gatekeeper, and security scope

- **Ad-hoc local signing and Gatekeeper:** `scripts/build-app.sh` and `scripts/install.sh` sign `Quick SHA.app` ad hoc (`codesign --force --sign -`) and verify the signature with `codesign --verify --strict`. Quick SHA is not Developer ID signed or Apple notarized; building from source on your Mac avoids download quarantine, whereas an unnotarized binary downloaded from the web would be blocked by Gatekeeper.
- **Security scope:** A checksum match proves only that the file's bytes match the expected SHA-256 value. It does not verify Apple notarization, establish trust in the software vendor, or mean the file is safe to open.

Last updated: 2026-12-12
