#!/bin/zsh
set -euo pipefail

cd -- "${0:A:h:h}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
fixture=$(mktemp -d "${TMPDIR:-/tmp}/msvn-roadmap.XXXXXX")
build="${1:-$fixture/build}"
app="$fixture/RoadmapAcceptance.app"
sandboxApp="$fixture/RoadmapSandboxMenus.app"
config="$fixture/config"
testIdentifier="org.msvn.fixture.RoadmapAcceptance.${fixture:t}"
languageDomain="$testIdentifier.InterfaceLanguage"
mkdir -p "$config" "$fixture/seed/trunk" "$fixture/seed/branches" "$fixture/seed/tags"
printf 'first\nkeep\n' > "$fixture/seed/trunk/one.txt"
printf 'other\n' > "$fixture/seed/trunk/other.txt"
printf 'original\nkeep\n' > "$fixture/seed/trunk/old.txt"
printf 'removed later\n' > "$fixture/seed/trunk/delete.txt"
printf 'removable\n' > "$fixture/seed/trunk/clean.txt"
printf '\000\001\\SVN\377' > "$fixture/seed/trunk/binary.dat"
svnadmin create "$fixture/repo"
localURL="file://${fixture// /%20}/repo"
svn --config-dir "$config" -q import "$fixture/seed" "$localURL" -m seed
printf 'second\nkeep\n' > "$fixture/second"
printf 'second\nfinal\n' > "$fixture/third"
printf 'remote other\n' > "$fixture/remote"
printf 'feature\nkeep\n' > "$fixture/feature"
svnmucc --config-dir "$config" -m feature cp 1 "$localURL/trunk" "$localURL/branches/feature" > /dev/null
svnmucc --config-dir "$config" -m change put "$fixture/second" "$localURL/trunk/old.txt" > /dev/null
svnmucc --config-dir "$config" -m rename mv "$localURL/trunk/old.txt" "$localURL/trunk/renamed.txt" > /dev/null
svnmucc --config-dir "$config" -m remote put "$fixture/third" "$localURL/trunk/renamed.txt" put "$fixture/remote" "$localURL/trunk/other.txt" > /dev/null
svnmucc --config-dir "$config" -m merge-me put "$fixture/feature" "$localURL/branches/feature/one.txt" > /dev/null
svnmucc --config-dir "$config" -m leave-out put "$fixture/feature" "$localURL/branches/feature/later.txt" > /dev/null
svn --config-dir "$config" -q checkout -r3 "$localURL/trunk" "$fixture/local 状态"
svn --config-dir "$config" -q checkout "$localURL/trunk" "$fixture/peer"
svn --config-dir "$config" -q checkout "$localURL/trunk" "$fixture/patch"
svn --config-dir "$config" -q checkout "$localURL/trunk" "$fixture/conflict"
mkdir "$fixture/plain"
printf 'local other\n' > "$fixture/local 状态/other.txt"
printf 'local edit\n' > "$fixture/local 状态/one.txt"
printf 'keep new\n' > "$fixture/local 状态/added.txt"
printf 'untracked\n' > "$fixture/local 状态/untracked.txt"
printf 'ignored\n' > "$fixture/local 状态/ignored.tmp"
svn --config-dir "$config" -q propset svn:ignore '*.tmp' "$fixture/local 状态"
svn --config-dir "$config" -q add "$fixture/local 状态/added.txt"
svn --config-dir "$config" -q delete "$fixture/local 状态/delete.txt"
rm "$fixture/local 状态/clean.txt"

paginationURL="file://${fixture// /%20}/pagination-repo"
svnadmin create "$fixture/pagination-repo"
svnmucc --config-dir "$config" -m 'Pagination fixture' \
    mkdir "$paginationURL/trunk" mkdir "$paginationURL/other" \
    put "$fixture/second" "$paginationURL/trunk/history.txt" > /dev/null
for (( entry = 2; entry <= 125; entry++ )); do
    if (( entry % 20 == 0 )); then
        svnmucc --config-dir "$config" -m 'Unrelated change' \
            propset fixture-entry "$entry" "$paginationURL/other" > /dev/null
    fi
    svnmucc --config-dir "$config" -m "Log entry $entry" \
        propset fixture-entry "$entry" "$paginationURL/trunk/history.txt" > /dev/null
done
svn --config-dir "$config" -q checkout "$paginationURL/trunk" "$fixture/pagination-copy"

addURL="file://${fixture// /%20}/add-repo"
addCopy="$fixture/add-copy"
printf 'export const name: string = "地图";\n' > "$fixture/MapActor.ts"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAADAAAAAgCAIAAADbtmxLAAAAN0lEQVR4nO3OQQ0AMAgEMIShCcUTMxccjyYV0Op5p1R8ICQkJJQeCAkJCaUHQkJCQumBkJDQsg9suSSILk8aawAAAABJRU5ErkJggg==' | /usr/bin/base64 -D > "$fixture/preview.png"
svnadmin create "$fixture/add-repo"
svnmucc --config-dir "$config" -m 'Add fixture' \
    mkdir "$addURL/main" mkdir "$addURL/main/docs" \
    put "$fixture/second" "$addURL/main/tracked.txt" \
    put "$fixture/preview.png" "$addURL/main/preview.png" \
    put "$fixture/MapActor.ts" "$addURL/main/MapActor.ts" \
    propset svn:ignore direct-only "$addURL/main/docs" \
    propset svn:global-ignores $'*.msvn-cache\ncache-dir' "$addURL/main" \
    propset svn:auto-props '*.msvn-text = svn:eol-style=native' "$addURL/main" > /dev/null
svn --config-dir "$config" -q checkout "$addURL/main" "$addCopy"
mkdir -p "$addCopy/docs/direct-only" "$addCopy/docs/新目录/子目录/cache-dir" "$addCopy/projs/gameProj"
printf 'selected\n' > "$addCopy/docs/新目录/子目录/选择 @.msvn-text"
printf 'unselected\n' > "$addCopy/docs/新目录/子目录/sibling.txt"
printf 'local ignore only applies one level\n' > "$addCopy/docs/新目录/子目录/direct-only"
touch "$addCopy/docs/新目录/子目录/.DS_Store" "$addCopy/docs/新目录/ignored.msvn-cache"
touch "$addCopy/docs/新目录/子目录/cache-dir/nested.txt" "$addCopy/docs/direct-only/nested.txt"
svn --config-dir "$config" -q checkout "$addURL/main/docs" "$addCopy/docs/新目录/another-copy"
ln -s "$fixture/plain" "$addCopy/docs/新目录/link"
printf 'added only\n' > "$addCopy/projs/gameProj/select.msvn-text"
printf 'leave untracked\n' > "$addCopy/projs/gameProj/leave.txt"
touch "$addCopy/a-first.txt" "$addCopy/z-stale.txt"

ignoreURL="file://${fixture// /%20}/ignore-repo"
svnadmin create "$fixture/ignore-repo"
svnmucc --config-dir "$config" -m 'Ignore fixture' \
    mkdir "$ignoreURL/generated" mkdir "$ignoreURL/generated/tracked" > /dev/null
svn --config-dir "$config" -q checkout "$ignoreURL" "$fixture/ignore-copy"

staleURL="file://${fixture// /%20}/stale-repo"
staleCopy="$fixture/stale-copy"
svnadmin create "$fixture/stale-repo"
svn --config-dir "$config" -q import "$fixture/seed" "$staleURL" -m seed
svn --config-dir "$config" -q checkout "$staleURL/trunk" "$staleCopy"
cp "$fixture/third" "$staleCopy/one.txt"
svn --config-dir "$config" -q commit "$staleCopy/one.txt" -m 'Change a file while its directory stays at r1'
svn --config-dir "$config" -q propset svn:ignore bin "$staleCopy"
cp "$fixture/second" "$staleCopy/new.txt"
svn --config-dir "$config" -q add "$staleCopy/new.txt"

conflictURL="file://${fixture// /%20}/conflict-repo"
conflictCopy="$fixture/conflict-copy"
conflictPeer="$fixture/conflict-peer"
svnadmin create "$fixture/conflict-repo"
svn --config-dir "$config" -q checkout "$conflictURL" "$conflictPeer"
(
    cd "$conflictPeer"
    mkdir props gone moved
    for item in same-text reverse-text pure-prop draft.txt unchecked.txt props/child gone/child moved/child; do
        printf 'original\n' > "$item"
    done
    printf '\000before' > binary
    svn --config-dir "$config" -q add --force .
    svn --config-dir "$config" -q propset svn:mime-type application/octet-stream binary
    svn --config-dir "$config" -q propset test:color base props same-text reverse-text pure-prop
    svn --config-dir "$config" -q propset test:remove base props
    svn --config-dir "$config" -q commit -m base
)
svn --config-dir "$config" -q checkout "$conflictURL" "$conflictCopy"
(
    cd "$conflictPeer"
    svn --config-dir "$config" -q delete gone
    svn --config-dir "$config" -q move moved relocated
    mkdir same-dir obstruction overlap obstruction/incoming-nested
    printf 'incoming\n' > same-dir/incoming
    printf 'incoming nested\n' > obstruction/incoming-nested/child
    printf 'incoming collision\n' > overlap/common
    svn --config-dir "$config" -q add same-dir obstruction overlap
    svn --config-dir "$config" -q propset test:color '' props
    svn --config-dir "$config" -q propdel test:remove props
    svn --config-dir "$config" -q propset test:color incoming same-text reverse-text pure-prop
    printf 'incoming\n' > same-text
    printf 'incoming\n' > reverse-text
    printf '\000incoming' > binary
    svn --config-dir "$config" -q commit -m incoming
)
(
    cd "$conflictCopy"
    mkdir same-dir obstruction overlap obstruction/local-nested
    printf 'local addition\n' > same-dir/local
    printf 'untracked\n' > same-dir/untracked
    printf 'untracked nested\n' > obstruction/local-nested/child
    printf 'local collision\n' > overlap/common
    svn --config-dir "$config" -q add --depth empty same-dir
    svn --config-dir "$config" -q add same-dir/local
    svn --config-dir "$config" -q propset test:color local props same-text reverse-text pure-prop
    svn --config-dir "$config" -q propset test:remove local props
    for item in gone/child gone/untracked moved/child same-text reverse-text draft.txt unchecked.txt; do
        printf 'local\n' > "$item"
    done
    printf '\000local' > binary
    svn --config-dir "$config" -q update --accept postpone
)

maintenanceURL="file://${fixture// /%20}/maintenance-repo"
maintenance="$fixture/maintenance"
svnadmin create "$fixture/maintenance-repo"
printf 'original baseline\n' > "$fixture/maintenance-old"
printf 'updated baseline\n' > "$fixture/maintenance-new"
svnmucc --config-dir "$config" -m 'Maintenance fixture' \
    mkdir "$maintenanceURL/main" mkdir "$maintenanceURL/lib" mkdir "$maintenanceURL/leaf" \
    put "$fixture/maintenance-old" "$maintenanceURL/main/tracked.txt" \
    propset svn:ignore '*.tmp' "$maintenanceURL/main" \
    propset svn:externals '^/lib container/library' "$maintenanceURL/main" \
    propset svn:externals '^/leaf nested' "$maintenanceURL/lib" > /dev/null
svn --config-dir "$config" -q checkout "$maintenanceURL/main" "$maintenance"
svnmucc --config-dir "$config" -m 'Update maintenance baseline' \
    put "$fixture/maintenance-new" "$maintenanceURL/main/tracked.txt" > /dev/null
svn --config-dir "$config" -q update "$maintenance"
mkdir "$maintenance/protected-copy" "$maintenance/untracked-directory"
svn --config-dir "$config" -q checkout "$maintenanceURL/leaf" "$maintenance/protected-copy/nested-copy"
printf 'keep local\n' > "$maintenance/keep.txt"
printf 'throwaway ignored file\n' > "$maintenance/fixture-ignored.tmp"
printf 'throwaway untracked file\n' > "$maintenance/fixture-untracked.txt"
printf 'changed after preview\n' > "$maintenance/stale.txt"
printf 'directory contents\n' > "$maintenance/untracked-directory/child.txt"

cat > "$fixture/repo/conf/svnserve.conf" <<'CONF'
[general]
anon-access = none
auth-access = write
password-db = passwd
realm = MSvn roadmap temporary fixture
CONF
cat > "$fixture/repo/conf/passwd" <<'CONF'
[users]
acceptance-a = temporary-a
acceptance-b = temporary-b
CONF

if [[ $# == 0 ]]; then
    xcodebuild -quiet -project MSvn.xcodeproj -scheme MSvn -configuration Debug -destination 'platform=macOS,arch=arm64'         -derivedDataPath "$build" 'OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -disable-sandbox' build > "$fixture/build.log" 2>&1
fi
product="$build/Build/Products/Debug/MSvn.app"
finderRuntime="$product/Contents/PlugIns/MSvnFinder.appex/Contents/Frameworks/Subversion/libsvn_client-1.0.dylib"
if [[ ! -f "$finderRuntime" ]]; then
    printf 'Finder extension is missing its own Subversion runtime: %s\n' "$finderRuntime" >&2
    exit 1
fi
object=$(find "$build/Build/Intermediates.noindex/MSvn.build" -name SVNCheckout.o -print -quit)
mkdir -p "$app/Contents/MacOS"
cp -R "$product/Contents/Frameworks" "$app/Contents/"
cp -R "$product/Contents/Resources" "$app/Contents/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RoadmapAcceptance</string>
<key>CFBundleIdentifier</key><string>$testIdentifier</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>MSvnLanguagePreferenceDomain</key><string>$languageDomain</string>
</dict></plist>
PLIST
sources=(MSvn/*.swift)
sources=(${sources:#MSvn/MyApp.swift})
xcrun swiftc -default-isolation MainActor -Xfrontend -disable-sandbox -module-cache-path "$fixture/modules"     -import-objc-header MSvn/SVNCheckout.h tests/RoadmapAcceptance.swift FinderCheckoutShared/*.swift MSvnFinder/*.swift     "${sources[@]}" "$object" -framework CoreFoundation -o "$app/Contents/MacOS/RoadmapAcceptance"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$product"

port=$(/usr/bin/python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
svnserve --foreground --daemon --listen-host 127.0.0.1 --listen-port "$port" -r "$fixture/repo" > "$fixture/server.log" 2>&1 &
server=$!
register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap 'kill "$server" 2>/dev/null || true; "$register" -u "$app"; if [[ -d "$sandboxApp" ]]; then "$register" -u "$sandboxApp"; fi; printf "Evidence %s\n" "$fixture"' EXIT
/usr/bin/python3 -c '
import socket, sys, time
port = int(sys.argv[1])
for _ in range(50):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.1):
            break
    except OSError:
        time.sleep(0.1)
else:
    raise SystemExit("Temporary svnserve did not start")
' "$port"
remoteURL="svn://127.0.0.1:$port"
for account in a b; do
    svn --config-dir "$config" --non-interactive --no-auth-cache -q checkout         --username "acceptance-$account" --password "temporary-$account" "$remoteURL/trunk" "$fixture/lock-$account"
done
svn --config-dir "$config" --non-interactive --no-auth-cache -q checkout \
    --username acceptance-a --password temporary-a "$remoteURL/branches/feature" "$fixture/commit-address"
printf 'local commit-address edit\n' > "$fixture/commit-address/one.txt"
open -W -a "$app" --stdout "$fixture/acceptance.log" --stderr "$fixture/acceptance.err" --args "$fixture" "$localURL" "$remoteURL"
cat "$fixture/acceptance.log" "$fixture/acceptance.err"
rg -q 'ROADMAP SMOKE PASSED' "$fixture/acceptance.log"
if rg -q 'assertion failed|Precondition failed' "$fixture/acceptance.err"; then exit 1; fi

open -W -a "$app" --stdout "$fixture/settings-restart.log" --stderr "$fixture/settings-restart.err" --args --settings-restart
cat "$fixture/settings-restart.log" "$fixture/settings-restart.err"
rg -q 'P1 SETTINGS RESTART PASSED' "$fixture/settings-restart.log"

cp -R "$app" "$sandboxApp"
mkdir -p "$sandboxApp/Contents/Resources"
cp -R "$maintenance" "$sandboxApp/Contents/Resources/recycle-fixture"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $testIdentifier.SandboxMenus" "$sandboxApp/Contents/Info.plist"
cat > "$fixture/sandbox.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.temporary-exception.shared-preference.read-only</key>
<array><string>$languageDomain</string></array>
</dict></plist>
PLIST
codesign --force --sign - --entitlements "$fixture/sandbox.plist" "$sandboxApp"
open -W -a "$sandboxApp" --stdout "$fixture/sandbox-menus.log" --stderr "$fixture/sandbox-menus.err" --args --sandbox-menus "$fixture/peer"
cat "$fixture/sandbox-menus.log" "$fixture/sandbox-menus.err"
trashedFixture=$(sed -n 's/^SANDBOX TRASH FIXTURE //p' "$fixture/sandbox-menus.log")
if [[ "$trashedFixture" == "$HOME"/.Trash/msvn-sandbox-trash-*.txt && -f "$trashedFixture" && ! -L "$trashedFixture" ]]; then
    if [[ "$(cat "$trashedFixture")" == 'MSvn sandbox Trash fixture' ]]; then
        mv -- "$trashedFixture" "$fixture/sandbox-trash-restored.txt"
    fi
fi
rg -q 'SANDBOX MENUS PASSED' "$fixture/sandbox-menus.log"
rg -q 'SANDBOX TRASH PASSED' "$fixture/sandbox-menus.log"
rg -q 'SANDBOX ADD PASSED' "$fixture/sandbox-menus.log"
