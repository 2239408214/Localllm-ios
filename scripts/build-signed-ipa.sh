#!/usr/bin/env bash
# 在装有 Xcode 且有有效签名证书的 Mac 上，导出「已签名」的 .ipa。
# 用法：
#   export DEVELOPMENT_TEAM=ABCDE12345      # 你的 Team ID
#   ./scripts/build-signed-ipa.sh           # 默认 development 方式（需设备已登记）
#   METHOD=ad-hoc ./scripts/build-signed-ipa.sh
set -euo pipefail

cd "$(dirname "$0")/.."

: "${DEVELOPMENT_TEAM:?请先 export DEVELOPMENT_TEAM=<你的 Team ID>}"
METHOD="${METHOD:-development}"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "==> 安装 XcodeGen"
  brew install xcodegen
fi

echo "==> 生成 Xcode 工程"
xcodegen generate

echo "==> 归档（自动签名，Team: $DEVELOPMENT_TEAM）"
rm -rf build && mkdir -p build
xcodebuild archive \
  -project LocalLLMDemo.xcodeproj \
  -scheme LocalLLMDemo \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$PWD/build/LocalLLMDemo.xcarchive" \
  -derivedDataPath "$PWD/build/DerivedData" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  | tee build/archive.log | tail -n 30

echo "==> 写入 teamID / method 到 ExportOptions.plist"
PLIST="build/ExportOptions.plist"
cp ExportOptions.plist "$PLIST"
/usr/libexec/PlistBuddy -c "Set :teamID $DEVELOPMENT_TEAM" "$PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :teamID string $DEVELOPMENT_TEAM" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :method $METHOD" "$PLIST"

echo "==> 导出 ipa（method: $METHOD）"
xcodebuild -exportArchive \
  -archivePath "$PWD/build/LocalLLMDemo.xcarchive" \
  -exportOptionsPlist "$PLIST" \
  -exportPath "$PWD/build/ipa" \
  -allowProvisioningUpdates

ls -lh build/ipa
echo "完成：$(pwd)/build/ipa"
