import Foundation

/// 与项目同签名的本地化桩，只为让 YadeaKeyMap.swift 在本机独立编译。
func CWL(_ key: String, _ arguments: [String] = []) -> String { key }

/// 雅迪 6 寸（白鲨 2 代 / 艾莲电自）协议层冒烟测试（纯 Foundation，可在本机直接编译运行）。
///
/// 覆盖范围：外层/内层帧结构、SUM8、往返解析、命令 payload、心跳、
/// CRC16-IBM、JPEG 分片、0x20 显示配置协商、出图画布档位、等比取景几何、
/// 按键映射解析与匹配。
/// 不覆盖 YadeaOutput（依赖 VideoToolbox / UIKit，需 iOS 设备构建）。
@main
struct YadeaProtocolSmoke {
    static func main() {
        var checks = 0
        func expect(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition {
                FileHandle.standardError.write(Data("FAIL: \(label)\n".utf8))
                exit(1)
            }
        }

        // MARK: 1. 外层 / 内层帧结构
        let payload: [UInt8] = [0x05, 0x9A, 0xF0, 0xFF, 0x00, 0x00, 0x05, 0x9A]
        let frame = YadeaProtocol.buildFullFrame(type: YadeaProtocol.cmdNavStart, payload: payload)
        expect(frame.count == 23, "full frame length = 10 + inner")
        expect(Array(frame[0..<3]) == [0x59, 0x44, 0x3C], "frame head 59 44 3C")
        let declared = Int(YadeaProtocol.readUInt32BE(frame, offset: 3))
        expect(declared == 5 + payload.count + 3, "innerLen counts SUM8 + tail")
        expect(Array(frame[frame.count - 2..<frame.count]) == [0x4B, 0x4A], "frame tail 4B 4A")
        var sum = 0
        for i in 2..<(frame.count - 3) { sum += Int(frame[i]) }
        expect(frame[frame.count - 3] == UInt8(sum & 0xFF), "SUM8 covers 3C..innerPacket")
        expect(Array(frame[7..<12]) == [0x10, 0x00, 0x00, 0x00, 0x08], "inner TYPE + BE32 length")

        // MARK: 2. 往返解析
        guard let parsed = YadeaProtocol.parseFrame(frame) else {
            FileHandle.standardError.write(Data("FAIL: parseFrame returned nil\n".utf8)); exit(1)
        }
        expect(parsed.type == YadeaProtocol.cmdNavStart, "round-trip command type")
        expect(parsed.payload == payload, "round-trip payload")
        expect(parsed.length == frame.count, "round-trip frame length")

        // 连续两帧拼接后能逐帧切分
        let second = YadeaProtocol.buildFullFrame(type: YadeaProtocol.cmdHeartbeat,
                                                  payload: YadeaProtocol.buildHeartbeatPayload())
        let stream = frame + second
        guard let first = YadeaProtocol.parseFrame(stream) else {
            FileHandle.standardError.write(Data("FAIL: parseFrame on stream\n".utf8)); exit(1)
        }
        expect(first.type == YadeaProtocol.cmdNavStart && first.length == frame.count, "first frame of stream")
        guard let rest = YadeaProtocol.parseFrame(Array(stream[first.length...])) else {
            FileHandle.standardError.write(Data("FAIL: second frame\n".utf8)); exit(1)
        }
        expect(rest.type == YadeaProtocol.cmdHeartbeat, "second frame of stream")

        // 破损帧必须拒绝
        var badHead = frame; badHead[0] = 0x00
        expect(YadeaProtocol.parseFrame(badHead) == nil, "reject bad magic")
        var badTail = frame; badTail[badTail.count - 1] = 0x00
        expect(YadeaProtocol.parseFrame(badTail) == nil, "reject bad tail")
        expect(YadeaProtocol.parseFrame([0x59, 0x44]) == nil, "reject truncated frame")

        // MARK: 3. 固定命令 payload
        expect(YadeaProtocol.buildNavStartPayload() == [0x05, 0x9A, 0xF0, 0xFF, 0x00, 0x00, 0x05, 0x9A], "NAV_START payload")
        expect(YadeaProtocol.buildNavEndPayload() == [0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], "NAV_END payload")
        let beat = YadeaProtocol.buildHeartbeatPayload()
        expect(beat.count == 8, "heartbeat payload length")
        expect(Array(beat[6..<8]) == [0xFF, 0xFF], "heartbeat trailing FF FF")
        expect((1...12).contains(Int(beat[1])), "heartbeat month in range")
        expect((0...59).contains(Int(beat[5])), "heartbeat second in range")

        // MARK: 4. CRC16-IBM（独立参考值）
        expect(YadeaProtocol.crc16Ibm([]) == 0xFFFF, "CRC16 empty = 0xFFFF")
        expect(YadeaProtocol.crc16Ibm([0x00]) == 0x40BF, "CRC16 single zero = 0x40BF")
        expect(YadeaProtocol.crc16Ibm(Array("123456789".utf8)) == 0x4B37, "CRC16 123456789 = 0x4B37")
        expect(YadeaProtocol.crc16Ibm(Array("hello".utf8)) == 0x34F6, "CRC16 hello = 0x34F6")
        expect(YadeaProtocol.crc16Ibm([1, 2, 3, 4, 5]) == 0xBB2A, "CRC16 01..05 = 0xBB2A")

        // MARK: 5. JPEG 分片
        let image = (0..<3000).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
        let crc = YadeaProtocol.crc16Ibm(image)
        let frames = YadeaProtocol.buildImageFrames(image: image, imageSeq: 42, timestamp: 0x1234_5678)
        expect(frames.count == 3, "3000 bytes -> 3 chunks of 1434")
        expect(YadeaProtocol.chunkSize == 1434, "chunk size 1434")
        for (index, chunkFrame) in frames.enumerated() {
            guard let p = YadeaProtocol.parseFrame(chunkFrame) else {
                FileHandle.standardError.write(Data("FAIL: image chunk parse \(index)\n".utf8)); exit(1)
            }
            expect(p.type == YadeaProtocol.cmdImageChunk, "chunk \(index) uses 0x12")
            let b = p.payload
            expect(b.count == 20 + min(YadeaProtocol.chunkSize, image.count - index * YadeaProtocol.chunkSize),
                   "chunk \(index) payload length")
            expect(Int(b[0]) | (Int(b[1]) << 8) == crc, "chunk \(index) carries whole-image CRC16 little-endian")
            expect(Int(YadeaProtocol.readUInt16BE(b, offset: 2)) == min(YadeaProtocol.chunkSize, image.count - index * YadeaProtocol.chunkSize),
                   "chunk \(index) chunkLen")
            expect(Int(YadeaProtocol.readUInt32BE(b, offset: 4)) == 42, "chunk \(index) imageSeq")
            expect(Int(YadeaProtocol.readUInt32BE(b, offset: 8)) == image.count, "chunk \(index) totalSize")
            expect(Int(YadeaProtocol.readUInt32BE(b, offset: 12)) == index * YadeaProtocol.chunkSize,
                   "chunk \(index) offset = index * 1434")
            expect(YadeaProtocol.readUInt32BE(b, offset: 16) == 0x1234_5678, "chunk \(index) timestamp")
            expect(Array(b[20...]) == Array(image[(index * YadeaProtocol.chunkSize)..<(index * YadeaProtocol.chunkSize) + min(YadeaProtocol.chunkSize, image.count - index * YadeaProtocol.chunkSize)]),
                   "chunk \(index) bytes")
        }
        // 正好一片 & 空图
        expect(YadeaProtocol.buildImageFrames(image: [0xAB], imageSeq: 1, timestamp: 0).count == 1, "single-byte image -> 1 chunk")
        expect(YadeaProtocol.buildImageFrames(image: [], imageSeq: 1, timestamp: 0).isEmpty, "empty image -> no chunks")

        // MARK: 6. 0x20 显示配置协商
        func config(_ w: Int, _ h: Int, _ fmt: Int, _ cap: Int, _ rate: Int) -> [UInt8] {
            var d = [UInt8](repeating: 0, count: 8)
            YadeaProtocol.writeUInt16BE(&d, offset: 0, value: UInt16(truncatingIfNeeded: w))
            YadeaProtocol.writeUInt16BE(&d, offset: 2, value: UInt16(truncatingIfNeeded: h))
            d[4] = UInt8(truncatingIfNeeded: fmt); d[6] = UInt8(truncatingIfNeeded: cap)
            d[7] = UInt8(truncatingIfNeeded: rate)
            return d
        }
        let good = YadeaProtocol.parseNavDisplayConfig(config(800, 384, 1, 0x0A, 10))
        expect(good.width == 800 && good.height == 384 && good.maxFps == 10, "0x20 valid config")
        expect(good.frameIntervalMs == 100, "10 FPS -> 100 ms interval")
        expect(good.summary == "800×384 · 10 FPS", "NavDisplayConfig.summary")
        expect(YadeaProtocol.parseNavDisplayConfig(config(1280, 640, 9, 0, 25)).imageFormat == 0, "format > 2 clamps to 0")
        expect(YadeaProtocol.parseNavDisplayConfig(config(800, 480, 0, 0, 0)).maxFps == YadeaProtocol.defaultFps, "rate 0 falls back")
        expect(YadeaProtocol.parseNavDisplayConfig(config(800, 480, 0, 0, 31)).maxFps == YadeaProtocol.defaultFps, "rate 31 falls back")
        expect(YadeaProtocol.parseNavDisplayConfig(config(100, 100, 0, 0, 10)).width == 960, "invalid width falls back to 960")
        expect(YadeaProtocol.parseNavDisplayConfig([0x01]).height == 400, "short payload falls back to 400")
        // 白鲨 2 代 / 艾莲电自实机：13 次连接 0x20 均回报 960×400 · 10 FPS，capability=0x04。
        let real = YadeaProtocol.parseNavDisplayConfig(config(960, 400, 1, 0x04, 10))
        expect(real.width == 960 && real.height == 400 && real.maxFps == 10, "real-device 0x20 960x400@10")
        expect(real.capabilities == 0x04, "real-device capability 0x04")
        expect(real.summary == "960×400 · 10 FPS", "real-device NavDisplayConfig.summary")
        expect(YadeaProtocol.defaultWidth == 960 && YadeaProtocol.defaultHeight == 400 && YadeaProtocol.defaultFps == 10, "defaults 960x400@10 (real-device fallback)")
        expect(YadeaProtocol.controlPort == 8888 && YadeaProtocol.imagePort == 8889, "TCP 8888 / UDP 8889")

        // MARK: 6b. 出图画布档位（6 寸 / 2:1 / 物理 1280×720）
        let negotiated = YadeaProtocol.parseNavDisplayConfig(config(960, 400, 1, 0x04, 10))
        expect(YadeaProtocol.canvasSize(config: negotiated, mode: .negotiated).width == 960 &&
               YadeaProtocol.canvasSize(config: negotiated, mode: .negotiated).height == 400,
               "negotiated canvas = 0x20 report 960x400")
        expect(YadeaProtocol.canvasSize(config: negotiated, mode: .twoToOne).width == 960 &&
               YadeaProtocol.canvasSize(config: negotiated, mode: .twoToOne).height == 480,
               "2:1 canvas = 960x480")
        expect(YadeaProtocol.canvasSize(config: negotiated, mode: .sixteenByNine).width == 1280 &&
               YadeaProtocol.canvasSize(config: negotiated, mode: .sixteenByNine).height == 720,
               "16:9 canvas = physical 1280x720")
        expect(YadeaCanvasMode(rawValue: 0) == .negotiated && YadeaCanvasMode(rawValue: 2) == .sixteenByNine &&
               YadeaCanvasMode(rawValue: 3) == nil, "canvas mode raw values stable")
        expect(YadeaFitMode(rawValue: 0) == .contain && YadeaFitMode(rawValue: 1) == .cover &&
               YadeaFitMode(rawValue: 2) == nil, "fit mode raw values stable")

        // MARK: 6c. 等比取景几何（纯数学，验证「不拉伸 / 不裁图标 / 四边避开 HUD」）
        func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }
        // 16:9 CarPlay 源画面 → 2:1 画布（960×480），上下各 12%、左右各 5%，等比完整。
        let realInsets = YadeaInsets(top: 12, bottom: 12, left: 5, right: 5)
        let contain = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 720, canvasWidth: 960, canvasHeight: 480,
            insets: realInsets, fitMode: .contain, scaleFactor: 1, bias: 0.5)
        expect(near(contain.safeX, 48) && near(contain.safeWidth, 864),
               "left/right insets are independent (5% each on 960)")
        expect(near(contain.safeY, 57.6) && near(contain.safeHeight, 364.8),
               "top/bottom insets are thicker (12% each on 480)")
        expect(near(contain.scale, 364.8 / 720.0), "contain uses min scale (height-bound)")
        let dw = 1280 * contain.scale, dh = 720 * contain.scale
        expect(near(dw / dh, 1280.0 / 720.0), "source aspect ratio preserved (no stretch)")
        expect(contain.x >= contain.safeX - 1e-6 && contain.y >= contain.safeY - 1e-6 &&
               contain.x + dw <= contain.safeX + contain.safeWidth + 1e-6 &&
               contain.y + dh <= contain.safeY + contain.safeHeight + 1e-6,
               "contain: whole frame inside safe box (no icon cropped)")
        // 四边可以完全不同：左右 0、上下 20%。
        let lopsided = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 720, canvasWidth: 960, canvasHeight: 480,
            insets: YadeaInsets(top: 20, bottom: 20, left: 0, right: 0),
            fitMode: .contain, scaleFactor: 1, bias: 0.5)
        expect(near(lopsided.safeX, 0) && near(lopsided.safeWidth, 960),
               "zero left/right inset uses full width")
        expect(near(lopsided.safeHeight, 480 * 0.6), "top/bottom 20% leaves 60% height")
        // 铺满裁切：填满安全框，垂直方向溢出（可切换的对比档）。
        let cover = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 720, canvasWidth: 960, canvasHeight: 480,
            insets: YadeaInsets.uniform(8), fitMode: .cover, scaleFactor: 1, bias: 0.5)
        expect(720 * cover.scale > cover.safeHeight, "cover overflows safe box vertically")
        expect(near(1280 * cover.scale / (720 * cover.scale), 1280.0 / 720.0), "cover also preserves aspect")
        // 单边上限 40%、合计上限 80%，超出要夹住，避免安全框变成 0。
        let clamped = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 720, canvasWidth: 960, canvasHeight: 480,
            insets: YadeaInsets(top: 90, bottom: 90, left: 90, right: 90),
            fitMode: .contain, scaleFactor: 1, bias: 0.5)
        expect(near(clamped.safeWidth, 960 * 0.4) && near(clamped.safeHeight, 480 * 0.4),
               "insets clamp to 30% per edge")
        expect(YadeaInsets.uniform(8).isSane && !YadeaInsets(top: 50, bottom: 50, left: 0, right: 0).isSane,
               "isSane rejects top+bottom > 80")
        // 缩放滑块线性放大；bias 在 contain 的富余空间里分配上下位置。
        let zoomed = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 720, canvasWidth: 960, canvasHeight: 480,
            insets: YadeaInsets.uniform(0), fitMode: .contain, scaleFactor: 1.5, bias: 0.5)
        expect(near(zoomed.scale, (480.0 / 720.0) * 1.5), "scaleFactor multiplies base scale")
        // 源 1280×400 → 画布 960×400：base = 0.75，缩放后高 300，垂直富余 100。
        // bias=0 贴顶（y=100）、bias=1 贴底（y=0），与设置页标签一致。
        let bias0 = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 400, canvasWidth: 960, canvasHeight: 400,
            insets: YadeaInsets.uniform(0), fitMode: .contain, scaleFactor: 1, bias: 0)
        let bias1 = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 400, canvasWidth: 960, canvasHeight: 400,
            insets: YadeaInsets.uniform(0), fitMode: .contain, scaleFactor: 1, bias: 1)
        expect(near(bias0.scale, 0.75) && near(bias0.y, 100) && near(bias1.y, 0),
               "bias 0 = top, bias 1 = bottom (CIImage lower-left origin)")
        // bias 越界要夹住，避免把画面推出画布。
        let biasClamp = YadeaProtocol.fitGeometry(
            sourceWidth: 1280, sourceHeight: 400, canvasWidth: 960, canvasHeight: 400,
            insets: YadeaInsets.uniform(0), fitMode: .contain, scaleFactor: 1, bias: 9)
        expect(near(biasClamp.y, 0), "bias clamped to 0...1")

        // MARK: 7. 按键映射
        expect(YadeaKeyMap.parse("1A 01 00") == [0x1A, 0x01, 0x00], "parse spaced hex")
        expect(YadeaKeyMap.parse("0x1a,0x01") == [0x1A, 0x01], "parse 0x prefix + comma")
        expect(YadeaKeyMap.parse("1a0100") == [0x1A, 0x01, 0x00], "parse contiguous hex")
        expect(YadeaKeyMap.parse("1A 0") == nil, "reject odd length")
        expect(YadeaKeyMap.parse("ZZ") == nil, "reject non-hex")
        expect(YadeaKeyMap.parse("") == nil, "reject empty")
        let keyMap = YadeaKeyMap(raw: ["up": "1A 01 00", "select": "0x25,0x01"])
        expect(!keyMap.isEmpty, "key map not empty")
        expect(keyMap.match(type: 0x1A, payload: [0x01, 0x00, 0xAA]) == .up, "match command prefix")
        expect(keyMap.match(type: 0x25, payload: [0x01]) == .select, "match second action")
        expect(keyMap.match(type: 0x1A, payload: [0x02]) == nil, "no partial match")
        expect(YadeaKeyMap(raw: [:]).isEmpty, "empty raw -> empty map")
        // BLE 按键：车把按键实测走蓝牙 HID（仪表广播 0x1812），token 形如 `BLE 00 04`。
        expect(YadeaKeyMap.isBLEToken("BLE 00 04") && !YadeaKeyMap.isBLEToken("25 00"),
               "BLE token detection")
        expect(YadeaKeyMap.normalizeBLEToken(" ble  00   04 ") == "BLE 00 04", "BLE token normalised")
        let bleMap = YadeaKeyMap(raw: ["down": "BLE 00 04", "up": "ble 00  02", "select": "25 01"])
        expect(!bleMap.isEmpty, "mixed map not empty")
        expect(bleMap.matchBLE(token: "BLE 00 04") == .down, "BLE token matches down")
        expect(bleMap.matchBLE(token: "BLE 00 02") == .up, "BLE token matches up (case/space tolerant)")
        expect(bleMap.matchBLE(token: "BLE 00 09") == nil, "unknown BLE token not matched")
        expect(bleMap.match(type: 0x25, payload: [0x01]) == .select, "TCP pattern still works alongside BLE")
        expect(bleMap.matchBLE(token: "25 01") == nil, "TCP pattern is not treated as BLE token")
        expect(YadeaKeyMap.token(type: 0x1A, payload: [0x01, 0x00]) == "1A 01 00", "token hex string")
        expect(YadeaKeyAction.allCases.count == 7, "seven key actions")
        expect(YadeaKeyAction.up.storageKey == "yadeaKey.up", "storage key")

        print("YadeaProtocolSmoke: \(checks) checks passed")
    }
}
