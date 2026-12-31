#!/bin/sh
# Builds KyoSign.ipa, with xtool on Linux or Xcode on a Mac. The sources are copied to a neutral
# folder first, so no home folder or user name ends up in the binary.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=${KYOSIGN_BUILD_DIR:-/tmp/kyosign-build}
app="$work/xtool/KyoSign.app"
mkdir -p "$work/docs"
rm -rf "$work/Sources"   # so deleted files do not linger
cp -a "$here/Sources" "$here/Vendor" "$here/Resources" "$here/Package.swift" "$here/xtool.yml" \
      "$here/Info.plist" "$here/AppIcon.png" "$work/"
cp "$here/docs/kyosign-icon.png" "$work/docs/"

if [ "$(uname)" = Darwin ]; then
    # xtool hangs on GitHub's Macs. All it adds is this package, which makes the library an app.
    mkdir -p "$work/app/Sources/App"
    : > "$work/app/Sources/App/stub.c"
    cat > "$work/app/Package.swift" <<'END'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "App",
    platforms: [.iOS("26.0")],
    dependencies: [.package(name: "Blitz", path: "..")],
    targets: [.executableTarget(name: "App", dependencies: [.product(name: "Blitz", package: "Blitz")])]
)
END
    build() {
        # Not "xcrun swift", which would point the linker at the macOS SDK.
        "$(xcrun --find swift)" build --package-path "$work/app" -c release --triple arm64-apple-ios26.0 \
            --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" "$@"
    }
    build
    python3 "$here/bundle.py" "$(build --show-bin-path)/App" "$app"
else
    (cd "$work" && xtool dev build -c release)
    if [ -d "$work/xtool/Blitz.app" ]; then
        rm -rf "$app"
        mv "$work/xtool/Blitz.app" "$app"
    fi
fi

# Bundle KyoSign primary and alternate app icon PNGs and verify Info.plist references.
python3 "$here/icon.py" add "$app"

# Rename executable binary to KyoSign if xtool emitted Blitz.
if [ -f "$app/Blitz" ]; then
    mv "$app/Blitz" "$app/KyoSign"
fi
if [ -f "$app/KyoSign" ]; then
    chmod +x "$app/KyoSign"
fi

# Align bundle name, display name, and executable name.
python3 - "$app/Info.plist" <<'END'
import plistlib
import sys

plist_path = sys.argv[1]
with open(plist_path, "rb") as f:
    plist = plistlib.load(f)
plist["CFBundleName"] = "KyoSign"
plist["CFBundleDisplayName"] = "KyoSign"
plist["CFBundleExecutable"] = "KyoSign"
with open(plist_path, "wb") as f:
    plistlib.dump(plist, f)
END

cd "$work/xtool"
rm -rf Payload KyoSign.ipa
mkdir Payload
cp -R KyoSign.app Payload/
zip -qry KyoSign.ipa Payload
rm -rf Payload
cp KyoSign.ipa "$here/KyoSign.ipa"
echo "Built $here/KyoSign.ipa"
