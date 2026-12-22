#!/bin/bash
set -euo pipefail

repo_dir="$(git rev-parse --show-toplevel)"
commit="$(git -C "$repo_dir" rev-parse --verify HEAD)"
output_dir="${1:-$repo_dir/dist}/$commit"
build_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/msvn-build.XXXXXX")"
trap 'rm -rf -- "$build_dir"' EXIT

source_dir="$build_dir/source"
mkdir "$source_dir"
git -C "$repo_dir" archive "$commit" | tar -xf - -C "$source_dir"

xcodebuild -project "$source_dir/MSvn.xcodeproj" -scheme MSvn -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$build_dir/derived" CODE_SIGN_IDENTITY=- build

app="$build_dir/derived/Build/Products/Release/MSvn.app"
extension="$app/Contents/PlugIns/MSvnFinder.appex"
for bundle in "$app" "$extension"; do
    runtime="$bundle/Contents/Frameworks/Subversion"
    test -f "$runtime/libsvn_client-1.0.dylib"
    test -d "$bundle/Contents/Resources/SubversionLicenses"
    test "$(plutil -extract LSMinimumSystemVersion raw "$bundle/Contents/Info.plist")" = "15.0"
    for binary in "$bundle/Contents/MacOS/"* "$runtime"/*.dylib; do
        lipo -verify_arch arm64 "$binary"
        minimum=$(otool -arch arm64 -l "$binary" | awk '$1 == "minos" {print $2}')
        if [[ "$minimum" != 15.0 ]]; then
            echo "Expected macOS 15.0 deployment target for $binary, found $minimum" >&2
            exit 1
        fi
    done
done
codesign --verify --deep --strict "$app"

archive="MSvn-macOS-arm64-${commit:0:7}.zip"
ditto -c -k --keepParent "$app" "$build_dir/$archive"
(
    cd "$build_dir"
    shasum -a 256 "$archive" > "$archive.sha256"
)
mkdir -p "$output_dir"
mv "$build_dir/$archive" "$build_dir/$archive.sha256" "$output_dir/"
printf 'Created %s/%s\n' "$output_dir" "$archive"
