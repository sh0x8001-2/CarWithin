import CoreBluetooth
import Foundation

/// 车把按键的 BLE 采集器。
///
/// 实机日志确认：仪表广播名形如 `YD68100426`（与 Wi-Fi SSID 同名），
/// 广播服务包含 **`0x1812`（HID over GATT）**，而 TCP 8888 通道在整个投屏期间
/// 一条按键上行都没有 —— 结论是**车把按键走蓝牙 HID，不走 Wi-Fi**。
///
/// 因此这里不再「连最先发现的 6 台随机设备」（那样永远轮不到仪表），而是：
/// 1. 只挑名字以 `YD` 开头、或广播里带 `0x1812` 的设备；
/// 2. 连上后订阅全部 notify/indicate 特征值（含 HID Report `0x2A4D`）；
/// 3. 每条通知转成一个 token（`BLE <hex>`）交给设置页做候选，用户点选即绑定。
///
/// 不解析 HID 语义：按键的字节含义因固件而异，直接把原始报文当「按键指纹」
/// 反而更稳，也符合「让用户自己挑一条」的交互。
final class YadeaBLEScanner: NSObject {
    private var central: CBCentralManager?
    private var log: (String) -> Void = { _ in }
    private var onKeyToken: ((String) -> Void)?
    private var running = false
    /// 已经报过的设备，避免同一台反复刷。
    private var seenDevices: Set<String> = []
    /// 已经报过的上行数据，避免 notify 每秒刷屏。
    private var seenValues: Set<String> = []
    /// 正在连接/已连接的雅迪设备。
    private var connecting: Set<UUID> = []
    private var connected: Set<UUID> = []

    /// HID over GATT 服务与 Report 特征值。
    private static let hidService = CBUUID(string: "1812")
    private static let hidReport = CBUUID(string: "2A4D")

    func start(log: @escaping (String) -> Void, onKeyToken: @escaping (String) -> Void) {
        guard !running else { return }
        running = true
        self.log = log
        self.onKeyToken = onKeyToken
        log(CWL("蓝牙按键：正在查找仪表（名字以 YD 开头或带 0x1812 HID 服务）…"))
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    func stop() {
        guard running else { return }
        running = false
        central?.stopScan()
        central = nil
        connecting.removeAll()
        connected.removeAll()
    }

    /// 名字像雅迪仪表，或广播里明确带 HID 服务。
    private func isCandidate(name: String?, advertisement: [String: Any]) -> Bool {
        if let name, name.uppercased().hasPrefix("YD") { return true }
        let services = (advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        return services.contains(Self.hidService)
    }
}

extension YadeaBLEScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            log(CWL("蓝牙按键：App 没有蓝牙权限，请到系统设置里允许。"))
        case .poweredOff:
            log(CWL("蓝牙按键：系统蓝牙未打开。"))
        case .unsupported:
            log(CWL("蓝牙按键：本机不支持蓝牙。"))
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        let candidate = isCandidate(name: name, advertisement: advertisementData)
        let displayName = name ?? "未命名"
        let key = peripheral.identifier.uuidString + "|" + displayName
        if seenDevices.insert(key).inserted {
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
                .map(\.uuidString).joined(separator: ",") ?? "-"
            if candidate {
                log(CWL("蓝牙按键：找到仪表 {1} · 信号 {2} · 广播服务 {3}",
                        [displayName, "\(RSSI)", services]))
            }
        }
        guard candidate, !connecting.contains(peripheral.identifier),
              !connected.contains(peripheral.identifier) else { return }
        connecting.insert(peripheral.identifier)
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connecting.remove(peripheral.identifier)
        connected.insert(peripheral.identifier)
        log(CWL("蓝牙按键：已连接 {1}，读取服务…",
                [peripheral.name ?? peripheral.identifier.uuidString]))
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connecting.remove(peripheral.identifier)
        log(CWL("蓝牙按键：连接 {1} 失败：{2}",
                [peripheral.name ?? "仪表", error?.localizedDescription ?? "未知原因"]))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connecting.remove(peripheral.identifier)
        connected.remove(peripheral.identifier)
        // 仪表重启或走远后自动重连，投屏期间不必手动重开。
        if running, error != nil {
            log(CWL("蓝牙按键：{1} 已断开：{2}",
                    [peripheral.name ?? "仪表", error?.localizedDescription ?? ""]))
            central.connect(peripheral, options: nil)
            connecting.insert(peripheral.identifier)
        }
    }
}

extension YadeaBLEScanner: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services, !services.isEmpty else {
            log(CWL("蓝牙按键：{1} 没有可读服务。", [peripheral.name ?? "仪表"]))
            return
        }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristics = service.characteristics else { return }
        for characteristic in characteristics {
            let properties = characteristic.properties
            guard properties.contains(.notify) || properties.contains(.indicate) else { continue }
            peripheral.setNotifyValue(true, for: characteristic)
            let isHID = service.uuid == Self.hidService || characteristic.uuid == Self.hidReport
            log(CWL("蓝牙按键：订阅 {1}{2}",
                    [characteristic.uuid.uuidString, isHID ? "（HID 报告）" : ""]))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let error {
            log(CWL("蓝牙按键：订阅失败 {1}：{2}",
                    [characteristic.uuid.uuidString, error.localizedDescription]))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        let hex = data.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ")
        // HID 报文的第 1 字节常是 reportID，偶尔全是零（空闲态），这两类不当按键。
        guard data.contains(where: { $0 != 0 }) else { return }
        let token = "BLE " + hex
        guard seenValues.insert(token).inserted else { return }
        log(CWL("蓝牙按键：收到 {1}（{2}）", [hex, characteristic.uuid.uuidString]))
        onKeyToken?(token)
    }
}
