import Foundation

/// 与项目同签名的本地化桩，只为让 YadeaKeyMap.swift 在本机独立编译。
func CWL(_ key: String, _ arguments: [String] = []) -> String { key }

/// 雅迪 5 寸协议层冒烟测试（纯 Foundation，可在本机直接编译运行）。
///
/// 覆盖范围：外层/内层帧结构、SUM8、往返解析、命令 payload、心跳、
/// CRC16-IBM、JPEG 分片、0x20 显示配置协商、按键映射解析与匹配。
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
        expect(YadeaProtocol.parseNavDisplayConfig(config(100, 100, 0, 0, 10)).width == 800, "invalid width falls back")
        expect(YadeaProtocol.parseNavDisplayConfig([0x01]).height == 480, "short payload falls back")
        expect(YadeaProtocol.defaultWidth == 800 && YadeaProtocol.defaultHeight == 480 && YadeaProtocol.defaultFps == 10, "defaults 800x480@10")
        expect(YadeaProtocol.controlPort == 8888 && YadeaProtocol.imagePort == 8889, "TCP 8888 / UDP 8889")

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
        expect(YadeaKeyMap.token(type: 0x1A, payload: [0x01, 0x00]) == "1A 01 00", "token hex string")
        expect(YadeaKeyAction.allCases.count == 7, "seven key actions")
        expect(YadeaKeyAction.up.storageKey == "yadeaKey.up", "storage key")

        print("YadeaProtocolSmoke: \(checks) checks passed")
    }
}
