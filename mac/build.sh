#!/bin/bash
# Build VDH Snap.app ngay trên máy Mac này (cần Xcode / Command Line Tools).
set -e
cd "$(dirname "$0")"
exec > >(tee build-log.txt) 2>&1

echo "=== Build VDH Snap Mac ==="
if ! command -v swiftc >/dev/null 2>&1; then
  echo "Chưa có swiftc. Đang mở trình cài Command Line Tools của Apple..."
  xcode-select --install || true
  echo "Cài xong thì bấm đúp build.command lại."
  exit 1
fi
swiftc --version

rm -rf build "VDH Snap.app"
mkdir -p build
echo "--- Biên dịch arm64 (Apple Silicon)..."
swiftc -O -target arm64-apple-macos13.0 src/*.swift -o build/VDHSnap-arm64
echo "--- Biên dịch x86_64 (Intel)..."
swiftc -O -target x86_64-apple-macos13.0 src/*.swift -o build/VDHSnap-x86_64

mkdir -p "VDH Snap.app/Contents/MacOS" "VDH Snap.app/Contents/Resources"
lipo -create build/VDHSnap-arm64 build/VDHSnap-x86_64 -output "VDH Snap.app/Contents/MacOS/VDHSnap"
cp Info.plist "VDH Snap.app/Contents/Info.plist"

echo "--- Tạo icon..."
rm -rf build/AppIcon.iconset
mkdir -p build/AppIcon.iconset
for s in 16 32 64 128 256 512; do
  sips -z $s $s app.png --out "build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d app.png --out "build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "VDH Snap.app/Contents/Resources/AppIcon.icns"

echo "--- Ký ad-hoc..."
# Ký với định danh cố định để quyền Ghi màn hình không bị macOS coi là app mới sau mỗi bản build
codesign --force --deep --sign - --identifier vn.vinhdh.vdhsnap \
  --requirements '=designated => identifier "vn.vinhdh.vdhsnap"' "VDH Snap.app"
codesign -d -r- "VDH Snap.app" || true
echo "=== XONG: VDH Snap.app đã sẵn sàng ==="
ls -la "VDH Snap.app/Contents/MacOS/"
