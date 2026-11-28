#!/bin/bash
# 真正的 iOS 编译：在装有完整 Xcode 的 Mac 上生成未签名 arm64 Release 构建并打包 IPA。
#
#   bash Tools/build_ios.sh                     # 默认输出到 build/CarWithin-<version>-unsigned.ipa
#   OUTPUT=/path/to/out.ipa bash Tools/build_ios.sh
#   TDS_DEVELOPMENT_TEAM=XXXXXXXXXX TDS_BUNDLE_IDENTIFIER=com.example.CarWithin bash Tools/build_ios.sh
#
# 需要：Xcode（不是 CommandLineTools）、iPhoneOS SDK、python3、zip。
# 未签名 IPA 需自行签名后侧载；本机 CarPlay 会话还需要有效的配件认证身份。
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "ERROR: $*" >&2; exit 1; }

echo "== 1/5 检查 Xcode 与 iPhoneOS SDK =="
DEV=$(xcode-select -p 2>/dev/null || true)
case "$DEV" in
  *Xcode*.app/Contents/Developer|*Xcode.app/Contents/Developer) ;;
  *) fail "当前开发者目录是 '$DEV'（CommandLineTools）。请先安装完整 Xcode 并执行：
       sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
     仅安装 CommandLineTools 无法编译 iOS：缺少 iPhoneOS.sdk、UIKit 与 iOS 版 Swift 标准库。" ;;
esac
command -v xcodebuild >/dev/null 2>&1 || fail "找不到 xcodebuild"
SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null) || fail "找不到 iPhoneOS SDK"
SDK_VER=$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo "?")
echo "  Xcode: $DEV"
echo "  iPhoneOS SDK: $SDK_VER ($SDK_PATH)"

echo "== 2/5 生成 Xcode 工程（会重新纳入 App/ 下所有 Swift 文件）=="
python3 Tools/generate_project.py

echo "== 3/5 xcodebuild Release / iphoneos / 未签名 =="
DERIVED="${DERIVED_DATA:-build/source}"
OUTDIR="${OUTDIR:-build}"
mkdir -p "$OUTDIR"
rm -rf "$DERIVED"
EXTRA=()
if [[ -n "${TDS_BUNDLE_IDENTIFIER:-}" ]]; then
  EXTRA+=("PRODUCT_BUNDLE_IDENTIFIER=$TDS_BUNDLE_IDENTIFIER")
fi
xcodebuild -project TDSCarKit.xcodeproj \
  -scheme TDSCarKit \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  -derivedDataPath "$DERIVED" \
  ${EXTRA[@]+"${EXTRA[@]}"} \
  build

echo "== 4/5 定位 .app 并打包 IPA =="
APP=$(find "$DERIVED/Build/Products" -type d -name "TDSCarKit.app" -print -quit 2>/dev/null || true)
[[ -n "$APP" ]] || fail "未找到 TDSCarKit.app，请检查上面的 xcodebuild 输出"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" App/Info.plist 2>/dev/null || echo "unknown")
BUILD_NO=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" App/Info.plist 2>/dev/null || echo "0")
IPA="${OUTPUT:-$OUTDIR/CarWithin-${VERSION}-${BUILD_NO}-unsigned.ipa}"
IPA_DIR=$(cd "$(dirname "$IPA")" 2>/dev/null && pwd) || { mkdir -p "$(dirname "$IPA")"; IPA_DIR=$(cd "$(dirname "$IPA")" && pwd); }
IPA_ABS="$IPA_DIR/$(basename "$IPA")"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
(cd "$STAGE" && zip -qry "$IPA_ABS" Payload)

echo "== 5/5 校验产物 =="
unzip -l "$IPA_ABS" | grep -E "Payload/TDSCarKit.app/(TDSCarKit|Info.plist)" | head -5
echo ""
echo "iOS 编译完成（未签名）：$IPA_ABS"
echo "  大小: $(du -h "$IPA_ABS" | cut -f1)"
echo "  架构: $(lipo -info "$APP/TDSCarKit" 2>/dev/null | head -1 || echo '见 .app 内二进制')"
echo ""
echo "提示：此 IPA 未签名，需用自己的开发证书重签名后侧载；"
echo "      实机 CarPlay 还需要在 App/BundledIdentity 放置有效的配件认证身份。"
