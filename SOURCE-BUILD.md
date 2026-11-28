# 源码构建说明 / Build from source

本候选对应 CarWithin **1.0.6（18）**。应用版本与构建号仅来自 `App/Info.plist`。

需要 Xcode，最低部署目标为 iOS/iPadOS 16.0。项目包含中英文界面资源、浏览器接收页、支持名单资源及完整第三方许可。请从同一版本的标签或源码附件构建，不混用其他版本的 Swift 文件和资源。

```sh
python3 Tools/generate_project.py
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath build/source
```

用于自己的设备时，在 Xcode 设置自己的开发团队与 Bundle ID 并签名。生成脚本保留本地选择，也可用 `TDS_DEVELOPMENT_TEAM` 与 `TDS_BUNDLE_IDENTIFIER` 配置。源码的开发团队为空，不包含 Apple 签名材料。

源码不包含配件认证身份、私钥或证书。没有身份仍可编译，但实际本机 CarPlay 连接需要有效身份。可把自己的 `certificate.p7b`、`leaf.cer`、`private.x963` 放到 `App/BundledIdentity/` 后重新生成工程，或通过 `Documents/IdentityImport` 导入 Keychain。安装包沿用先前公开 IPA 已有的认证资源；这些资源不包含在源码附件，也不属于代码许可证的授权范围。内置文件可以从安装包提取，不应视为不可导出的秘密。

English: use the same source revision and bundled resources. Run the commands above for an unsigned arm64 Release build, or configure your own team and bundle identifier for device signing. Accessory credentials and Apple signing material are excluded. The project can compile without credentials, but a working CarPlay session requires a valid accessory identity. Local identity resources can be staged before running the generator; they must not be committed to a public repository.

The combined distribution is AGPL-3.0-only. See `LICENSE`, `THIRD_PARTY_NOTICES.txt`, `LICENSES`, `ThirdParty`, `App/KCP-LICENSE.txt` and `App/ANTBMS-LICENSE.txt`.

Public unsigned builds must specify PRODUCT_BUNDLE_IDENTIFIER=com.hanlinzhou.SameDeviceCarPlayPoC. The maintainer device build uses com.xmz28.SameDeviceCarPlayPoC independently; App/Info.plist remains the sole version source.

## 一键编译与验证脚本

**真正产出 iOS 二进制**（需要完整 Xcode + iPhoneOS SDK）：

```sh
bash Tools/build_ios.sh
# 默认输出 build/CarWithin-<版本>-<构建号>-unsigned.ipa
# 可用 OUTPUT=...、OUTDIR=...、DERIVED_DATA=...、TDS_BUNDLE_IDENTIFIER=... 覆盖
```

脚本会检查 `xcode-select -p` 是否指向 Xcode.app（CommandLineTools 会直接报错退出）、重新运行 `generate_project.py`、`xcodebuild ... -sdk iphoneos CODE_SIGNING_ALLOWED=NO`，并把 `TDSCarKit.app` 打包成未签名 IPA。产出的 IPA 需自行重签名侧载；实机 CarPlay 还需有效的配件认证身份。

**云端编译**：`.github/workflows/ios-build.yml` 在 `macos-15` runner 上手动触发（Actions → iOS unsigned build → Run workflow），自动选择最新 Xcode、重新生成工程、编译并上传未签名 IPA artifact，适合没有本地 Mac/Xcode 的情况。

**无 Xcode 环境下的编译级验证**：

```sh
bash Tools/verify_compile.sh
```

覆盖范围与边界（这不是 iOS 编译，**不产出 iOS 二进制**）：

| 项目 | 结果 |
|---|---|
| `swift build --disable-sandbox` | 从零编译 `TDSCarKitCore` 全部 60 个源文件，产出 Swift 模块与目标文件 |
| `swiftc -typecheck` | 119 个非 UIKit 源码跨文件完整类型检查（含 ObjC bridging header、`-disable-availability-checking` 绕过 macOS 上被标记 unavailable 的 iOS 音频 API），零错误 |
| `swiftc -parse` | 13 个依赖 UIKit / SwiftUI / AVKit / PhotosUI / NetworkExtension 的 UI 文件语法解析 |
| `Tools/test_yadea_protocol.sh` | 雅迪协议 80 项单元测试与接线静态检查 |

CommandLineTools 只有 `MacOSX.sdk`，缺少 `iPhoneOS.sdk`、UIKit 与 iOS 版 Swift 标准库，因此 `xcodebuild -sdk iphoneos` 和 `swiftc -target arm64-apple-ios16.0` 都无法执行（后者报 `unable to load standard library for target`）。UI 层在本机只能做语法解析，完整类型检查与链接必须在装有 Xcode 的环境下完成。
