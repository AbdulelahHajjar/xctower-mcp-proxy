#!/bin/bash
# Exercise the actual release payload locally. Only an explicit Developer ID can produce a candidate.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# == 1 && $1 == --verify ]]; then
    identity=-
    timestamp=--timestamp=none
elif [[ $# == 2 && $1 == --sign && $2 =~ ^[a-fA-F0-9]{40}$ ]]; then
    identity=$2
    timestamp=--timestamp
else
    echo 'Usage: Scripts/stage-release.sh --verify | --sign DEVELOPER_ID_APPLICATION_SHA1' >&2
    exit 2
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
payload="$work/payload"
mkdir "$payload"
binary="$payload/xctower"
build=(swift build -c release --arch arm64 --arch x86_64 --scratch-path "$work/build")
"${build[@]}"
products=$("${build[@]}" --show-bin-path)
cp "$products/xctower" "$binary"
helper="$payload/xctower-approver"
cp "$products/xctower-approver" "$helper"
lipo "$helper" -verify_arch arm64
lipo "$helper" -verify_arch x86_64
lipo "$binary" -verify_arch arm64
lipo "$binary" -verify_arch x86_64
identifier=io.github.sevenbitstools.xctower
codesign --force --sign "$identity" "$timestamp" --identifier "$identifier" --options runtime "$binary"
requirement="identifier \"$identifier\""
if [[ $identity != - ]]; then
    developer="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf = H\"$identity\""
    requirement="$requirement and $developer"
fi
codesign --verify --strict --all-architectures "-R=$requirement" "$binary"
codesign --force --sign "$identity" "$timestamp" --identifier "$identifier.approver" --options runtime "$helper"
codesign --verify --strict --all-architectures "-R=${requirement/$identifier/$identifier.approver}" "$helper"
for arch in arm64 x86_64; do
    for file in "$binary" "$helper"; do
        otool -arch "$arch" -l "$file" | awk '$1 == "minos" { print $2 }' | grep -qx '26[.]0'
        entitlements=$(codesign -d --arch "$arch" --entitlements - --xml "$file")
        if [[ "$entitlements" == *com.apple.security.automation.apple-events* ]]; then
            echo "Unexpected Automation entitlement in $file" >&2
            exit 1
        fi
    done
done

image="$work/XCTower.dmg"
hdiutil create -quiet -format UDZO -fs HFS+ -volname 'XCTower' -srcfolder "$payload" "$image"
hdiutil verify -quiet "$image"
if [[ $identity == - ]]; then
    export HOME="$work/test-home"
    export CFFIXED_USER_HOME="$HOME"
    mkdir "$HOME"
    "$binary" install
    "$binary" install
    cmp "$binary" "$HOME/bin/xctower"
    cmp "$helper" "$HOME/.xctower/libexec/xctower-approver"
    test ! -e "$HOME/Library/LaunchAgents/io.github.sevenbitstools.xctower.approver.plist"
    "$HOME/bin/xctower" --help | grep -F 'doctor '
    echo 'Local packaging check passed. No release artifact was saved.'
else
    codesign --sign "$identity" --timestamp --identifier "$identifier.disk" "$image"
    codesign --verify --strict "-R=$developer" "$image"
    mkdir -p "$PWD/.build"
    out=$(mktemp -d "$PWD/.build/candidate.XXXXXX")
    mv "$image" "$out/"
    echo "Staged $out/XCTower.dmg. Not notarized. Do not distribute yet."
fi
