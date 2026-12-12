#!/usr/bin/env bash
# 在任意一台装了 Xcode 的 Mac 上，打一个「未签名」的 .ipa。
# 未签名 ipa 不能直接装到普通 iPhone，需要 Sideloadly / AltStore 用 Apple ID 重签后再安装。
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "==> 安装 XcodeGen"
  brew install xcodegen
fi

echo "==> 生成 Xcode 工程"
xcodegen generate

echo "==> 归档（关闭签名）"
rm -rf build
mkdir -p build
xcodebuild archive \
  -project LocalLLMDemo.xcodeproj \
  -scheme LocalLLMDemo \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$PWD/build/LocalLLMDemo.xcarchive" \
  -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_ENTITLEMENTS="" \
  | tee build/archive.log | tail -n 30

APP="build/LocalLLMDemo.xcarchive/Products/Applications/LocalLLMDemo.app"
test -d "$APP" || { echo "找不到 .app，请检查上面的日志"; exit 1; }

echo "==> 打包 ipa"
rm -rf build/Payload
mkdir -p build/Payload
cp -R "$APP" build/Payload/
( cd build && zip -qry LocalLLMDemo-unsigned.ipa Payload )

ls -lh build/LocalLLMDemo-unsigned.ipa
echo "完成：$(pwd)/build/LocalLLMDemo-unsigned.ipa"
