#!/bin/bash
# 雅迪 6 寸（白鲨 2 代 / 艾莲电自）适配回归测试：
# 协议层单元测试 + 语法解析 + 接线静态检查。
# 不需要 iOS SDK / XCTest，可在本机直接运行。
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== 1/4 协议层单元测试（swiftc 本机编译运行）=="
BIN="${TMPDIR:-/tmp}/yadea_protocol_smoke_$$"
swiftc Tools/YadeaProtocolSmoke.swift App/YadeaProtocol.swift App/YadeaKeyMap.swift -o "$BIN"
"$BIN"
rm -f "$BIN"

echo "== 2/4 雅迪源码语法解析 =="
for f in App/YadeaProtocol.swift App/YadeaOutput.swift App/YadeaKeyMap.swift App/YadeaBLEScanner.swift \
         App/ReceiverViewController.swift App/ReceiverConfiguration.swift App/NativeReceiver.swift; do
  swiftc -parse "$f" >/dev/null
  echo "  OK $f"
done

echo "== 3/4 输出编号稳定性（末尾追加 28）=="
python3 - <<'PY'
import re, pathlib
s = pathlib.Path('App/ReceiverViewController.swift').read_text()
m = re.search(r'case (browser, carLife,.*?)\n', s)
assert m, 'HeadUnitOutput enum not found'
cases = [x.strip() for x in m.group(1).split(',')]
assert cases[-1] == 'yadea5', f'last case is {cases[-1]}, expected yadea5'
assert len(cases) == 29, f'expected 29 cases, got {len(cases)}'
assert cases[27] == 'koveInstrument', f'raw 27 changed: {cases[27]}'
order = re.search(r'static let menuOrder: \[Self\] = \[(.*?)\]', s).group(1)
assert '.yadea5' in order, 'yadea5 missing from menuOrder'
print(f'  OK {len(cases)} cases; yadea5 = rawValue 28; menuOrder contains yadea5')
PY

echo "== 4/4 接线静态检查 =="
python3 - <<'PY'
import pathlib
vc = pathlib.Path('App/ReceiverViewController.swift').read_text()
cfg = pathlib.Path('App/ReceiverConfiguration.swift').read_text()
nr = pathlib.Path('App/NativeReceiver.swift').read_text()
nine = pathlib.Path('App/NinebotOutput.swift').read_text()
proto = pathlib.Path('App/YadeaProtocol.swift').read_text()
out = pathlib.Path('App/YadeaOutput.swift').read_text()
pbx = pathlib.Path('TDSCarKit.xcodeproj/project.pbxproj').read_text()
plist = pathlib.Path('App/Info.plist').read_text()
app = pathlib.Path('App/AppDelegate.swift').read_text()
ble = pathlib.Path('App/YadeaBLEScanner.swift').read_text()
km = pathlib.Path('App/YadeaKeyMap.swift').read_text()
checks = [
    ('YadeaOutput is independent', 'mode == .yadeaFiveInch' not in nine and 'YadeaFormat' not in nine),
    ('old YadeaProfile model removed', not pathlib.Path('App/YadeaProfile.swift').exists()),
    ('protocol constants', 'controlPort: UInt16 = 8888' in proto and 'imagePort: UInt16 = 8889' in proto),
    # 真机 0x20 回报 960×400 @ 10，不再按 5 寸 helper 的 800×400/800×480 假设。
    ('real-device defaults 960x400@10', 'defaultWidth = 960' in proto and 'defaultHeight = 400' in proto
     and 'defaultFps = 10' in proto),
    ('no hardcoded canvasHeight', 'private let canvasHeight = 400' not in out),
    ('canvas mode enum', all(k in proto for k in ['enum YadeaCanvasMode', 'case negotiated', 'case twoToOne', 'case sixteenByNine'])),
    ('fit mode enum + geometry', all(k in proto for k in ['enum YadeaFitMode', 'case contain', 'case cover', 'struct YadeaFitGeometry', 'static func canvasSize', 'static func fitGeometry'])),
    ('fitGeometry uses min for contain', 'min(safeW / sw, safeH / sh)' in proto),
    ('fitGeometry per-edge insets', 'struct YadeaInsets' in proto and 'insets: YadeaInsets' in proto),
    ('fitGeometry uses max for cover', 'max(safeW / sw, safeH / sh)' in proto),
    ('JPEG chunk path', 'buildImageFrames' in nr or 'buildImageFrames' in out),
    ('VC enum + 6-inch title + group', 'case .yadea5: return CWL("雅迪 6 寸")' in vc and '(CWL("雅迪"), [.yadea5])' in vc),
    ('VC settings page', 'case .yadea5: return yadeaOutputSections()' in vc),
    ('VC state callback', 'receiver.onYadeaState' in vc),
    # 6 寸源画面固定 1280×720（16:9），画布比例交给 YadeaOutput 处理。
    ('VC yadea5 source plan 1280x720', 'outputMode == .yadea5' in vc and 'DisplayPlan(width: 1280, height: 720' in vc),
    ('VC canvas / fit / inset controls', all(k in vc for k in ['yadeaCanvasControl', 'yadeaFitControl',
                                                               'yadeaInsetTopSlider', 'yadeaInsetRightSlider'])),
    ('VC per-edge inset sliders', all(k in vc for k in ['yadeaInsetTopSlider','yadeaInsetBottomSlider','yadeaInsetLeftSlider','yadeaInsetRightSlider'])),
    ('VC inset range bound', 'YadeaFraming.safeInsetRange' in vc),
    ('VC persistence keys', all(k in vc for k in ['yadeaCanvasMode', 'yadeaFitMode', 'yadeaInsetTop', 'yadeaInsetBottom', 'yadeaInsetLeft', 'yadeaInsetRight'])),
    ('VC section title key resolves', 'CWL("车机窗口适配")' in vc),
    ('VC config wiring', 'config.yadeaAddress' in vc and 'config.yadeaKeyMap' in vc and 'config.yadeaBLEEnabled' in vc),
    ('config new fields', all(k in cfg for k in ['var yadeaAddress: String?', 'var yadeaKeyMap:', 'var yadeaScalePercent',
                                                  'var yadeaCanvasMode = 1', 'var yadeaFitMode = 0',
                                                  'var yadeaInsetTop', 'var yadeaInsetBottom',
                                                  'var yadeaInsetLeft', 'var yadeaInsetRight', 'var yadeaBLEEnabled'])),
    ('config validation ranges', '雅迪仪表真实的 IPv4' in cfg and 'YadeaFraming.scaleRange.contains' in cfg
     and 'insets.isSane' in cfg and '(0...2).contains(yadeaCanvasMode)' in cfg),
    ('native start', 'self.yadea.start(' in nr),
    ('native append', 'self.yadea.append(' in nr),
    ('native stop', 'yadea.stop()' in nr and 'yadeaBLE.stop()' in nr),
    ('native key handler', 'func handleYadeaKey' in nr and 'func updateYadeaFraming' in nr),
    ('native passes new framing args', 'canvasMode: YadeaCanvasMode(rawValue' in nr
     and 'fitMode: YadeaFitMode(rawValue' in nr and 'insets: YadeaInsets(' in nr),
    ('native updateYadeaFraming takes struct', 'func updateYadeaFraming(_ framing: YadeaFraming)' in nr),
    ('VC calls new updateYadeaFraming', 'receiver.updateYadeaFraming(yadeaFramingValue)' in vc),
    # 诊断日志：会话参数写日志 + JPEG 编码失败不再静默。
    ('output logs framing summary', 'framingSummary(size: size)' in out and '雅迪取景：画布' in out),
    ('output logs encode failure', 'JPEG 编码失败' in out and 'lastEncodeFailureLog' in out),
    # 按键点选：上行帧回调 → VC 捕获列表 → 菜单选择。
    ('output uplink callback', 'onUplink' in out and 'reportUplink' in out),
    ('native forwards uplink', 'onYadeaUplink' in nr and 'onUplink: { [weak self] in self?.onYadeaUplink?($0) }' in nr),
    ('VC records uplink', 'receiver.onYadeaUplink' in vc and 'func recordYadeaUplink' in vc),
    ('VC key picker menu', 'yadeaKeyMenuChildren' in vc and 'showsMenuAsPrimaryAction' in vc),
    ('VC key capture buffer', 'yadeaCapturedKeys' in vc and 'yadeaKeyButtons' in vc),
    ('VC manual key entry', 'promptManualYadeaKey' in vc and 'bindYadeaKey' in vc),
    # 快捷指令自动化：必须注册 URL scheme，并在 SceneDelegate 里接住冷/热启动的 URL。
    ('Info.plist registers carwithin scheme', 'CFBundleURLSchemes' in plist and '<string>carwithin</string>' in plist),
    ('SceneDelegate handles cold start URL', 'connectionOptions.urlContexts' in app and 'handleDeepLink' in app),
    ('SceneDelegate handles warm URL', 'openURLContexts' in app),
    ('VC deep link router', 'func handleDeepLink' in vc and 'DeepLinkAction' in vc),
    ('VC deep link start is idempotent', '深链：已在运行，忽略重复的启动请求' in vc),
    ('BLE targets Yadea / HID only', 'hasPrefix("YD")' in ble and '1812' in ble and '2A4D' in ble),
    ('BLE forwards key token', 'onKeyToken' in ble),
    ('native wires BLE key', 'matchBLE(token: token)' in nr),
    ('keymap supports BLE tokens', 'isBLEToken' in km and 'matchBLE' in km),
    ('project includes all 4 files', all(f'App/Yadea{n}.swift' in pbx for n in ['Protocol','Output','KeyMap','BLEScanner'])),
]
for name, ok in checks:
    print(('  OK   ' if ok else '  FAIL ') + name)
assert all(ok for _, ok in checks), 'wiring check failed'
PY

echo "ALL YADEA CHECKS PASSED"
