#!/bin/sh
set -eu

root_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
configuration=${1:-release}
output_dir="$root_dir/build/MikuCode.app"

case "$configuration" in
    debug|release) ;;
    *)
        echo "usage: $0 [debug|release]" >&2
        exit 64
        ;;
esac

cd "$root_dir"
bin_dir=$(swift build --configuration "$configuration" --show-bin-path)

rm -rf "$output_dir"
mkdir -p "$output_dir/Contents/MacOS" "$output_dir/Contents/Resources"
cp "$bin_dir/MikuCodeApp" "$output_dir/Contents/MacOS/MikuCodeApp"
cp -R "$bin_dir/MikuCodeApp_MikuCodeApp.bundle" \
    "$output_dir/MikuCodeApp_MikuCodeApp.bundle"
cp -R "$bin_dir/MikuCodeApp_MikuCodeApp.bundle" \
    "$output_dir/Contents/Resources/MikuCodeApp_MikuCodeApp.bundle"
cp "$root_dir/Sources/MikuCodeApp/Assets/MikuCodeIcon.icns" \
    "$output_dir/Contents/Resources/MikuCodeIcon.icns"

cat > "$output_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>MikuCode</string>
    <key>CFBundleExecutable</key>
    <string>MikuCodeApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.animepics.mikucode</string>
    <key>CFBundleIconFile</key>
    <string>MikuCodeIcon.icns</string>
    <key>CFBundleName</key>
    <string>MikuCode</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "$output_dir"
