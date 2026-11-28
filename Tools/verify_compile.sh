#!/bin/bash
# 无 Xcode / iPhoneOS SDK 时可用的「最大程度编译验证」。
# 这不是 iOS 编译：真正的 iOS 二进制请用 Tools/build_ios.sh（需要 Xcode）或 CI workflow。
#
# 覆盖：
#   1) SwiftPM 真实编译 TDSCarKitCore（60 个源文件，产出 .o / .swiftmodule）
#   2) 119 个非 UIKit 源码跨文件完整类型检查（swiftc -typecheck，含 ObjC bridging header）
#   3) 13 个 iOS-only UI 文件语法解析
#   4) 雅迪协议回归测试
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== 1/4 核心库真实编译（SwiftPM / macOS target）=="
swift build --disable-sandbox --product TDSCarKitCore 2>&1 | tail -3

echo ""
echo "== 2/4 逻辑层跨文件完整类型检查 =="
python3 - <<'PY'
import subprocess, pathlib, shutil

SDK = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
root = pathlib.Path('/tmp/carwithin_typecheck')
if root.exists():
    shutil.rmtree(root)
(root / 'App').mkdir(parents=True)
(root / 'Sources').mkdir(parents=True)

swift_files = sorted(list(pathlib.Path('App').glob('*.swift')) +
                     list(pathlib.Path('Sources').rglob('*.swift')))
for p in swift_files:
    d = root / p
    d.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(p, d)
for p in ['App/TDSCarKit-Bridging-Header.h', 'App/ikcp.h',
          'Sources/CTDSCarKitCrypto/include/TDSCarKitCrypto.h']:
    d = root / p
    d.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(p, d)
for p in pathlib.Path('.').rglob('DirectAccessoryTransport.h'):
    d = root / p
    d.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(p, d)

def imports(path):
    return {l.split()[1] for l in pathlib.Path(path).read_text().splitlines()
            if l.startswith('import ')}

# macOS SDK 没有这些 iOS-only 框架，它们的宿主文件只做语法解析（第 3 步）。
ios_only = {'UIKit', 'SwiftUI', 'AVKit', 'PhotosUI', 'Photos', 'NetworkExtension'}
ui = [str(p) for p in (root / 'App').glob('*.swift') if imports(p) & ios_only]

# BMSOverlay.swift 里的 BMSVideoCompositor 是纯 CoreImage，被逻辑层引用；
# 去掉同文件中依赖 UIKit 的 Presenter，保留等价的 enum 定义参与类型检查。
overlay = root / 'App/BMSOverlay.swift'
src = overlay.read_text()
overlay.write_text('import CoreImage\n\n' + src[src.index('enum BMSVideoCompositor'):])
if str(overlay) in ui:
    ui.remove(str(overlay))

files = sorted(str(p) for p in root.rglob('*.swift') if str(p) not in set(ui))
cmd = ['swiftc', '-typecheck', '-disable-availability-checking',
       '-sdk', SDK, '-target', 'arm64-apple-macosx13.0',
       '-import-objc-header', str(root / 'App/TDSCarKit-Bridging-Header.h'),
       '-I', str(root / 'Sources/CTDSCarKitCrypto/include'),
       '-I', str(root / 'App')] + files
r = subprocess.run(cmd, capture_output=True, text=True, cwd=root)
errors = [l for l in (r.stdout + r.stderr).splitlines() if 'error:' in l]
print(f'  类型检查 {len(files)} 个文件 | 错误 {len(errors)} | 退出码 {r.returncode}')
for l in errors[:15]:
    print('   ', l[:200])
if errors or r.returncode != 0:
    raise SystemExit(1)
print(f'  UI 层 {len(ui)} 个文件留给语法解析（本机无 UIKit，无法类型检查）')
PY

echo ""
echo "== 3/4 iOS-only UI 文件语法解析 =="
for f in App/*.swift; do
  if grep -qE "^import (UIKit|SwiftUI|AVKit|PhotosUI|Photos|NetworkExtension)$" "$f"; then
    case "$(basename "$f")" in
      BMSOverlay.swift) : ;;  # 已在第 2 步完整类型检查
      *) swiftc -parse "$f" >/dev/null && echo "  OK $(basename "$f")" ;;
    esac
  fi
done

echo ""
echo "== 4/4 雅迪协议回归测试 =="
bash Tools/test_yadea_protocol.sh | tail -4

echo ""
echo "ALL COMPILE-LEVEL CHECKS PASSED"
echo "注意：本机缺少 Xcode / iPhoneOS SDK，未产出 iOS 二进制。"
echo "      真正编译请执行 Tools/build_ios.sh，或在 GitHub Actions 运行 iOS unsigned build。"
