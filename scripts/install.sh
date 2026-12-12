#!/bin/bash
set -euo pipefail

app_dir="/Applications"
services_dir="$HOME/Library/Services"
custom_targets=0
no_pbs=0
build_args=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app-dir)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --app-dir" >&2
                exit 2
            fi
            app_dir="$2"
            custom_targets=1
            shift 2
            ;;
        --services-dir)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --services-dir" >&2
                exit 2
            fi
            services_dir="$2"
            custom_targets=1
            shift 2
            ;;
        --debug)
            build_args+=(--debug)
            shift
            ;;
        --no-pbs)
            no_pbs=1
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--app-dir <dir>] [--services-dir <dir>] [--debug] [--no-pbs]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Usage: $0 [--app-dir <dir>] [--services-dir <dir>] [--debug] [--no-pbs]" >&2
            exit 2
            ;;
    esac
done

repo_dir="$(cd -- "$(dirname -- "$0")/.." && pwd)"
stage_dir="$(mktemp -d)"
trap 'if [[ -d "$stage_dir" ]]; then /usr/bin/trash "$stage_dir"; fi' EXIT

# Build Quick SHA.app into temporary staging directory
app_build_dir="$stage_dir/app-build"
mkdir -p "$app_build_dir"
if [[ ${#build_args[@]} -gt 0 ]]; then
    "$repo_dir/scripts/build-app.sh" "${build_args[@]}" "$app_build_dir" >/dev/null
else
    "$repo_dir/scripts/build-app.sh" "$app_build_dir" >/dev/null
fi
staged_app="$app_build_dir/Quick SHA.app"

# Assemble and validate Quick SHA.workflow
staged_workflow="$stage_dir/Quick SHA.workflow"
mkdir -p "$staged_workflow/Contents"
install -m 644 "$repo_dir/Resources/QuickAction/Info.plist" "$staged_workflow/Contents/Info.plist"
install -m 644 "$repo_dir/Resources/QuickAction/document.wflow" "$staged_workflow/Contents/document.wflow"
/usr/bin/plutil -lint "$staged_workflow/Contents/Info.plist"
/usr/bin/plutil -lint "$staged_workflow/Contents/document.wflow"

mkdir -p -- "$app_dir" "$services_dir"
resolved_app_dir="$(cd -- "$app_dir" && pwd)"
resolved_services_dir="$(cd -- "$services_dir" && pwd)"

app_target="$resolved_app_dir/Quick SHA.app"
workflow_target="$resolved_services_dir/Quick SHA.workflow"

if [[ -e "$app_target" || -L "$app_target" ]]; then
    /usr/bin/trash "$app_target"
fi
/usr/bin/ditto "$staged_app" "$app_target"
/usr/bin/codesign --verify --strict "$app_target"

if [[ -e "$workflow_target" || -L "$workflow_target" ]]; then
    /usr/bin/trash "$workflow_target"
fi
/usr/bin/ditto "$staged_workflow" "$workflow_target"

if [[ "$no_pbs" -eq 0 && "$custom_targets" -eq 0 ]]; then
    lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [[ -x "$lsregister" ]]; then
        "$lsregister" -f "$app_target"
    fi
    if [[ -x "/System/Library/CoreServices/pbs" ]]; then
        /System/Library/CoreServices/pbs -update
    fi
fi

printf 'Installed app: %s\n' "$app_target"
printf 'Installed Quick Action: %s\n' "$workflow_target"
