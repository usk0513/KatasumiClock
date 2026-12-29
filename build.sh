#!/bin/bash
set -euo pipefail

if (( $# > 1 )); then
    printf 'Usage: %s [output-directory]\n' "$0" >&2
    exit 2
fi

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
output_dir=${1:-"$project_dir/dist"}
mkdir -p -- "$output_dir"
output_dir=$(cd -- "$output_dir" && pwd -P)

app_name='かたすみ時計.app'
app_path="$output_dir/$app_name"
temp_dir=${TMPDIR:-/private/tmp}
build_dir=$(mktemp -d "${temp_dir%/}/katasumi-build.XXXXXX")
staged_app="$build_dir/$app_name"
previous_app="$build_dir/previous.app"

cleanup() {
    if [[ -e "$previous_app" || -L "$previous_app" ]]; then
        if [[ ! -e "$app_path" && ! -L "$app_path" ]]; then
            if ! mv -- "$previous_app" "$app_path"; then
                printf 'Previous application saved at %s\n' "$previous_app" >&2
                return
            fi
        fi
    fi
    rm -rf -- "$build_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

module_cache=${KATASUMI_CLOCK_MODULE_CACHE:-"$build_dir/module-cache"}
mkdir -p -- "$module_cache" "$staged_app/Contents/MacOS"
bundle_plist="$staged_app/Contents/Info.plist"
cp -- "$project_dir/Info.plist" "$bundle_plist"
if [[ -f "$project_dir/Resources/AppIcon.icns" ]]; then
    mkdir -p "$staged_app/Contents/Resources"
    cp -- "$project_dir/Resources/AppIcon.icns" "$staged_app/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon.icns' "$bundle_plist"
fi

/usr/bin/xcrun swiftc \
    -O \
    -target "$(/usr/bin/uname -m)-apple-macosx13.0" \
    -module-cache-path "$module_cache" \
    "$project_dir/Sources/KatasumiClock.swift" \
    -o "$staged_app/Contents/MacOS/KatasumiClock"

/usr/bin/codesign --sign - "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app"

if [[ -e "$app_path" || -L "$app_path" ]]; then
    # Only replace a previous build of this app, never an unrelated item.
    if [[ -L "$app_path" || ! -d "$app_path" || ! -x "$app_path/Contents/MacOS/KatasumiClock" ]] ||
       [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app_path/Contents/Info.plist" 2>/dev/null)" != 'local.katasumi.clock' ]]; then
        printf 'Refusing to replace an unrecognized item at %s\n' "$app_path" >&2
        exit 1
    fi
    mv -- "$app_path" "$previous_app"
fi
mv -- "$staged_app" "$app_path"
printf '%s\n' "$app_path"
