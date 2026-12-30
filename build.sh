#!/bin/bash
set -euo pipefail
unset CDPATH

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
build_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/katasumi-build.XXXXXX")
built_app="$build_dir/$app_name"
stage_dir=
previous_app=
installed=false

move_to_output() {
    # Both sources have the final basename. Target the parent so an existing
    # .app directory or symlink can never become the parent of a nested app.
    mv -n -- "$1" "$output_dir/" || return 1
    # mv -n also returns success when it skips a conflicting destination.
    if [[ -e "$1" || -L "$1" ]]; then
        printf 'Refusing to overwrite an unexpected item at %s\n' "$app_path" >&2
        return 1
    fi
}

cleanup() {
    if [[ "$installed" == false && ( -e "$previous_app" || -L "$previous_app" ) ]]; then
        if [[ -e "$app_path" || -L "$app_path" ]] || ! move_to_output "$previous_app"; then
            printf 'Previous application saved at %s\n' "$previous_app" >&2
            rm -rf -- "$staged_app" || printf 'Could not remove %s\n' "$staged_app" >&2
            stage_dir=
        fi
    fi
    if [[ -n "$stage_dir" ]]; then
        rm -rf -- "$stage_dir" || printf 'Could not remove %s\n' "$stage_dir" >&2
    fi
    rm -rf -- "$build_dir" || printf 'Could not remove %s\n' "$build_dir" >&2
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Sign locally before exFAT can introduce AppleDouble (._*) files in the bundle.
module_cache=${KATASUMI_CLOCK_MODULE_CACHE:-"$build_dir/module-cache"}
mkdir -p -- "$module_cache" "$built_app/Contents/MacOS"
bundle_plist="$built_app/Contents/Info.plist"
cp -- "$project_dir/Info.plist" "$bundle_plist"
if [[ -f "$project_dir/Resources/AppIcon.icns" ]]; then
    mkdir -p "$built_app/Contents/Resources"
    cp -- "$project_dir/Resources/AppIcon.icns" "$built_app/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon.icns' "$bundle_plist"
fi

/usr/bin/xcrun swiftc \
    -O \
    -target "$(/usr/bin/uname -m)-apple-macosx13.0" \
    -module-cache-path "$module_cache" \
    "$project_dir/Sources/KatasumiClock.swift" \
    -o "$built_app/Contents/MacOS/KatasumiClock"

/usr/bin/codesign --sign - "$built_app"
/usr/bin/codesign --verify --strict "$built_app"

# Finish the cross-volume copy and verify it before moving the old app.
stage_dir=$(mktemp -d "$output_dir/.katasumi-build.XXXXXX")
staged_app="$stage_dir/$app_name"
previous_app="$stage_dir/previous/$app_name"
cp -R -- "$built_app" "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app"

# Lock the output directory only for replacement and rollback. The shell keeps
# the same open descriptor as the Swift process until the EXIT trap finishes.
exec 9<"$output_dir"
TMPDIR="$build_dir" /usr/bin/xcrun swift -module-cache-path "$module_cache" -e '
    import Darwin
    if flock(STDIN_FILENO, LOCK_EX) != 0 { perror("flock"); exit(1) }
' <&9

if [[ -e "$app_path" || -L "$app_path" ]]; then
    # Only replace a previous build of this app, never an unrelated item.
    if [[ -L "$app_path" || ! -d "$app_path" || ! -x "$app_path/Contents/MacOS/KatasumiClock" ]] ||
       [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app_path/Contents/Info.plist" 2>/dev/null)" != 'local.katasumi.clock' ]]; then
        printf 'Refusing to replace an unrecognized item at %s\n' "$app_path" >&2
        exit 1
    fi
    mkdir -- "$stage_dir/previous"
    mv -- "$app_path" "$previous_app"
fi
move_to_output "$staged_app"
installed=true
printf '%s\n' "$app_path"
