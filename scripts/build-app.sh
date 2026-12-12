#!/bin/bash
set -euo pipefail

config="release"
output_arg=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            config="debug"
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--debug] <output-directory>"
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            echo "Usage: $0 [--debug] <output-directory>" >&2
            exit 2
            ;;
        *)
            if [[ -n "$output_arg" ]]; then
                echo "Usage: $0 [--debug] <output-directory>" >&2
                exit 2
            fi
            output_arg="$1"
            shift
            ;;
    esac
done

if [[ -z "$output_arg" ]]; then
    echo "Usage: $0 [--debug] <output-directory>" >&2
    exit 2
fi

mkdir -p -- "$output_arg"
output_dir="$(cd -- "$output_arg" && pwd)"
repo_dir="$(cd -- "$(dirname -- "$0")/.." && pwd)"
app_name="Quick SHA.app"
app_path="$output_dir/$app_name"

cd "$repo_dir"
swift build -c "$config" --product QuickSHA
binary_dir="$(swift build -c "$config" --show-bin-path)"

stage_dir="$(mktemp -d "$output_dir/.quick-sha-build.XXXXXXXX")"
trap 'if [[ -d "$stage_dir" ]]; then /usr/bin/trash "$stage_dir"; fi' EXIT

bundle="$stage_dir/$app_name"
icon_stage="$stage_dir/icon-generation"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$icon_stage/AppIcon.iconset"

cat > "$icon_stage/main.swift" <<'SWIFT'
try GenerateAppIcon.run()
SWIFT

swiftc -D GENERATE_APP_ICON Sources/QuickSHA/IconArtwork.swift "$icon_stage/main.swift" -o "$icon_stage/generate-app-icon"
"$icon_stage/generate-app-icon" "$icon_stage/AppIcon.iconset"
/usr/bin/iconutil -c icns "$icon_stage/AppIcon.iconset" -o "$bundle/Contents/Resources/AppIcon.icns"

install -m 755 "$binary_dir/QuickSHA" "$bundle/Contents/MacOS/QuickSHA"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"

/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/trash "$icon_stage"

if [[ -e "$app_path" || -L "$app_path" ]]; then
    /usr/bin/trash "$app_path"
fi

mv -- "$bundle" "$app_path"
rmdir -- "$stage_dir"
printf '%s\n' "$app_path"
