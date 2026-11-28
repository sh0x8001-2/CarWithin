#!/bin/bash
# 雅迪 5 寸适配回归测试：协议层单元测试 + 语法解析 + 接线静态检查。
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
pbx = pathlib.Path('TDSCarKit.xcodeproj/project.pbxproj').read_text()
checks = [
    ('YadeaOutput is independent', 'mode == .yadeaFiveInch' not in nine and 'YadeaFormat' not in nine),
    ('old YadeaProfile model removed', not pathlib.Path('App/YadeaProfile.swift').exists()),
    ('protocol constants', 'controlPort: UInt16 = 8888' in pathlib.Path('App/YadeaProtocol.swift').read_text()),
    ('JPEG chunk path', 'buildImageFrames' in nr or 'buildImageFrames' in pathlib.Path('App/YadeaOutput.swift').read_text()),
    ('VC enum + title + group', 'case .yadea5: return CWL("雅迪 5 寸")' in vc and '(CWL("雅迪"), [.yadea5])' in vc),
    ('VC settings page', 'case .yadea5: return yadeaOutputSections()' in vc),
    ('VC state callback', 'receiver.onYadeaState' in vc),
    ('VC config wiring', 'config.yadeaAddress' in vc and 'config.yadeaKeyMap' in vc and 'config.yadeaBLEEnabled' in vc),
    ('config fields', all(k in cfg for k in ['var yadeaAddress: String?', 'var yadeaKeyMap:', 'var yadeaScalePercent', 'var yadeaBLEEnabled'])),
    ('config validation', '雅迪仪表真实的 IPv4' in cfg and 'YadeaFraming.scaleRange.contains' in cfg),
    ('native start', 'self.yadea.start(' in nr),
    ('native append', 'self.yadea.append(' in nr),
    ('native stop', 'yadea.stop()' in nr and 'yadeaBLE.stop()' in nr),
    ('native key handler', 'func handleYadeaKey' in nr and 'func updateYadeaFraming' in nr),
    ('project includes all 4 files', all(f'App/Yadea{n}.swift' in pbx for n in ['Protocol','Output','KeyMap','BLEScanner'])),
]
for name, ok in checks:
    print(('  OK   ' if ok else '  FAIL ') + name)
assert all(ok for _, ok in checks), 'wiring check failed'
PY

echo "ALL YADEA CHECKS PASSED"
