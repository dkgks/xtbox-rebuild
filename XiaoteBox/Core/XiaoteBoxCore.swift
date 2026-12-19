//
//  XiaoteBoxCore.swift
//  Xiaote Box 2.0
//
//  协议层：UUID / 帧编解码 / 官方 CRC32 / 开关位 / 状态页解码 / OTA 帧
//  依据：设备实测应答 + 协议字段定义
//

import Foundation

// MARK: - 常量

enum XTO {

    // 设备 ATT 表里登记的是厂商 128bit UUID，不是 Bluetooth-base 展开式
    static let uuidData       = "3fc5b87c-bcc1-11ee-a506-0242ac120002"
    static let uuidDataWrite  = "3fc5b4a0-bcc1-11ee-a506-0242ac120002"
    static let uuidDataNotify = "3fc5b5c2-bcc1-11ee-a506-0242ac120002"
    static let uuidOTA        = "3fc5c678-bcc1-11ee-a506-0242ac120002"
    static let uuidOTAWrite   = "3fc5b67c-bcc1-11ee-a506-0242ac120002"
    static let uuidOTANotify  = "3fc5b721-bcc1-11ee-a506-0242ac120002"
    static let uuidNUS        = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
    static let uuidNUSRX      = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
    static let uuidNUSTX      = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"
    static let uuidVendor3    = "02f00000-0000-0000-0000-00000000fe00"

    enum Cmd: UInt8 {
        case box  = 0x90
        case ota  = 0x72
        case dial = 0xFE
    }

    enum OtaState: String {
        case idle        = "IDLE"
        case enteringOTA = "ENTERING_OTA"
        case flashing    = "FLASHING"
        case rebooting   = "REBOOTING"
        case verifying   = "VERIFYING"
        case recovering  = "RECOVERING"
    }

    /// 状态页（开关镜像）应答长度：'XT' + page + pages + ver + rsv + 12 字节数据
    static let swRespLen  = 18
    static let swPageData = 12
    static let swPages    = 4
    static let swPagesMax = 8
    static let swImageLen = 48
    static let swProtoVer = 3
    static let swPageTag0: UInt8 = 0x58   // 'X'
    static let swPageTag1: UInt8 = 0x54   // 'T'
    static let swMagic: UInt32   = 0x5854_3430   // "XT40"

    /// 协议上限：65535 包 × 256 字节
    static let maxFirmwareBytes = 65535 * 256

    // MARK: 开关位（flags 单字节）
    static let flag293: UInt8      = 0x01   // 0x293 转向灯变道注入链闸门
    static let flag3FD: UInt8      = 0x02   // 0x3FD 红绿灯启停
    static let flagTLSSC: UInt8    = 0x02   //   同上（新版命名的别名）
    static let flagDND: UInt8      = 0x04   // 0x3C2 免打扰
    static let flag3FDB38: UInt8   = 0x08   // 0x3FD mux0 b38 绿灯续行（反向位）
    static let flagHWY: UInt8      = 0x10   // 0x238 高速自动暂停闸门
    static let flagUSRegions: UInt8 = 0x20  // EAP / 区域层级注入
    static let flagR79: UInt8      = 0x40   // 召唤解锁（r79 版固件位）
    static let flagAll: UInt8      = 0x7F
    static let flagAllR79: UInt8   = 0x7F

    // 授权握手（2026-11-30 起的新版固件）
    static let authProtoVer: UInt8 = 0x03
    static let authTypeUID: UInt8    = 0xFE
    static let authTypeChunk: UInt8  = 0xFD
    static let authTypeCommit: UInt8 = 0xFC
    static let capAuth: UInt8      = 0x01
    static let capLicensed: UInt8  = 0x02

    static let minNewProtoVersion = "MCU_V0.1.17_250422"
}

// MARK: - 帧

enum XTFrame {

    /// 55 AA | cmd | sub | len(BE16) | payload | chk(=前所有字节和 & 0xFF)
    static func build(_ cmd: UInt8, _ sub: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x55, 0xAA, cmd, sub,
                            UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)]
        out.append(contentsOf: payload)
        let chk = out.reduce(UInt8(0)) { $0 &+ $1 }
        out.append(chk)
        return out
    }

    struct Inspected {
        let cmd: UInt8
        let sub: UInt8
        let len: Int
        /// 帧头 + 载荷的累加和，即帧末校验字节「应当」等于的值。
        let computedChecksum: UInt8
        /// 帧末实际携带的校验字节。
        let declaredChecksum: UInt8
        let gateBytes: [UInt8]

        var checksumMatches: Bool { computedChecksum == declaredChecksum }
    }

    /// 校验和策略（对应 docs/已知未修问题.md 第二节的「先观察、再收紧」）：
    /// - `.observe`：校验和不符只告警放行。用途是拿到真机原始收发记录，确认盒子实际
    ///   发出的校验和口径与本地一致。
    /// - `.enforce`：校验和不符的帧直接丢弃。
    ///
    /// 切到 `.enforce` 前必须有一次真机日志证明观察期没有告警，否则可能让现成可用的
    /// 链路整体失联。切法就是改这一个常量，没有第二处。
    enum ChecksumEnforcement: Equatable {
        case observe
        case enforce
    }

    static let checksumEnforcement: ChecksumEnforcement = .observe
    static var isChecksumVerified: Bool { checksumEnforcement == .enforce }

    /// 帧头与载荷的累加和。传入完整帧（含帧末校验字节）时结果不受末字节影响。
    static func computedChecksum(of bytes: [UInt8]) -> UInt8 {
        guard let len = declaredLength(of: bytes) else {
            return bytes.prefix(max(0, bytes.count - 1)).reduce(UInt8(0)) { $0 &+ $1 }
        }
        let bodyEnd = min(6 + len, bytes.count)
        guard bodyEnd > 0 else { return 0 }
        return bytes[0..<bodyEnd].reduce(UInt8(0)) { $0 &+ $1 }
    }

    /// 帧末实际携带的校验字节；帧不完整时为 nil。
    static func declaredChecksum(of bytes: [UInt8]) -> UInt8? {
        guard let len = declaredLength(of: bytes) else { return nil }
        let index = 6 + len
        guard index < bytes.count else { return nil }
        return bytes[index]
    }

    /// 帧头声明的载荷长度；不是 55 AA 帧头时为 nil。
    static func declaredLength(of bytes: [UInt8]) -> Int? {
        guard bytes.count >= 6, bytes[0] == 0x55, bytes[1] == 0xAA else { return nil }
        return Int(bytes[4]) << 8 | Int(bytes[5])
    }

    /// 声明长度与帧总长是否精确相符（不允许声明帧之后多余字节）。
    static func lengthIsExact(_ bytes: [UInt8]) -> Bool {
        guard let len = declaredLength(of: bytes) else { return false }
        return bytes.count == 6 + len + 1
    }

    /// 帧末校验字节是否等于累加和。
    static func checksumMatches(_ bytes: [UInt8]) -> Bool {
        guard let declared = declaredChecksum(of: bytes) else { return false }
        return declared == computedChecksum(of: bytes)
    }

    /// 协议解析入口。观察期只做结构解析，不按策略丢弃帧——策略集中在调用方一处判定，
    /// 这样才能在不改行为的前提下先观察。切到 `.enforce` 后这里把校验和不符、以及
    /// 声明长度之后还挂着多余字节的帧一并拒掉（原来长度判断是 `>=`）。
    static func inspect(_ bytes: [UInt8]) -> Inspected? {
        guard bytes.count >= 7, bytes[0] == 0x55, bytes[1] == 0xAA else { return nil }
        let len  = Int(bytes[4]) << 8 | Int(bytes[5])
        guard bytes.count >= 6 + len + 1 else { return nil }
        if isChecksumVerified {
            guard bytes.count == 6 + len + 1, checksumMatches(bytes) else { return nil }
        }
        let body = Array(bytes[0..<(6 + len)])
        let sum  = body.reduce(UInt8(0)) { $0 &+ $1 }
        return Inspected(cmd: bytes[2], sub: bytes[3], len: len,
                         computedChecksum: sum, declaredChecksum: bytes[6 + len],
                         gateBytes: Array(bytes[6..<(6 + len)]))
    }

    /// 危险帧守卫：0x90/0x00 隐道里，只放行授权握手与保存/查询的已知 op 编码。
    /// 其它门控字节一律视为危险帧（官方原站会拦）。
    static func isDangerousSaveBox(_ frame: [UInt8]) -> Bool {
        guard let f = inspect(frame) else { return false }
        guard f.cmd == XTO.Cmd.box.rawValue, f.sub == 0x00 else { return false }
        guard f.gateBytes.count >= 6 else { return true }
        let gate = f.gateBytes[5]
        let op = gate & 0x1F
        switch op {
        case 0x10...0x1C: return false          // 签名分块
        case 0x1E, 0x1F:  return false          // 提交 / 取 UID
        default: break
        }
        let nib = gate & 0x0F
        if (gate & 0x20) != 0 && nib <= 0x0F { return false }   // 保存
        if (gate & 0x30) == 0x30 { return false }               // 查询
        return true
    }

    /// 固件表单是否被改过：fmt 为空且未确认过隐道 → 视为改造固件
    static func fwFormIsModified(fmt: String?, covertConfirmed: Bool) -> Bool {
        let f = fmt ?? ""
        if f == "0x82 标准" { return false }
        let trimmed = f.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return !covertConfirmed }
        return true
    }

    /// OTA 期间允许下发的 cmd：只放行 0x72 与 0x90
    static func otaFrameAllowed(cmd: UInt8?, state: XTO.OtaState) -> Bool {
        guard state == .flashing || state == .enteringOTA || state == .verifying else { return true }
        guard let cmd else { return false }
        return cmd == XTO.Cmd.ota.rawValue || cmd == XTO.Cmd.box.rawValue
    }
}

// MARK: - CRC32（官方语义：从 packetLength 起算，前 256 字节不参与）

enum XTCrc32 {

    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    /// 逐字节：crc = (crc << 8) ^ TBL[idx]
    /// idx 取官方 JS 的写法，**不是**标准的 crc >> 8：
    ///   高位（crc >= 0x8000_0000）走 (crc + 255) / 256 —— 即 ceil(crc / 256)
    ///   低位                      走  crc / 256        —— 即 floor(crc / 256)
    /// 两边取整方向不同是原实现的真实行为，照抄才能和 bootloader、官方清单对上；
    /// 一律用 >> 8 会让高位样本算错（例：dialcompat_unlocked 应为 169EA02E）。
    static func step(_ seed: UInt32, _ block: ArraySlice<UInt8>) -> UInt32 {
        var crc = seed
        for b in block {
            let o: UInt32
            if crc >= 0x8000_0000 {
                o = ((crc &+ 255) >> 8) &+ 0xFF00_0000
            } else {
                o = crc >> 8
            }
            crc = (crc << 8) ^ table[Int((o ^ UInt32(b)) & 0xFF)]
        }
        return crc
    }

    static func compute(_ bytes: [UInt8], packetLength: Int = 256) -> UInt32 {
        let pk = max(1, packetLength)
        var crc: UInt32 = 0
        var i = pk
        while i < bytes.count {
            let end = min(i + pk, bytes.count)
            crc = step(crc, bytes[i..<end])
            i += pk
        }
        return crc
    }

    struct Info {
        let packetLength: Int
        let totalNumber: Int
        let totalLength: Int
        let crcData: UInt32
    }

    static func info(_ bytes: [UInt8], packetLength: Int = 256) -> Info {
        let pk = max(1, packetLength)
        return Info(packetLength: pk,
                    totalNumber: (bytes.count + pk - 1) / pk,
                    totalLength: bytes.count,
                    crcData: compute(bytes, packetLength: pk))
    }
}

// MARK: - 开关状态（XTSwitch）

enum XTSwitch {

    struct Page {
        let ver: Int
        let page: Int
        let pages: Int
        let data: [UInt8]
    }

    /// 144/1 应答中的原有设置；隐道查询和保存均沿用，不由 App 默认值覆盖。
    struct Settings {
        let apTime: UInt8
        let apNumber: UInt8
        let driversSeat: UInt8

        init() {
            apTime = 1
            apNumber = 1
            driversSeat = 0
        }

        init?(_ payload: [UInt8]) {
            guard payload.count >= 8 else { return nil }
            apTime = payload[4]
            apNumber = payload[5]
            driversSeat = (payload[7] >> 6) & 0x03
        }
    }

    enum DecodeError: LocalizedError {
        case badLength(Int, Int)
        case badTag(UInt8, UInt8)
        case badPrefix(UInt8, UInt8)
        case badPages(Int)
        case badVersion(Int)
        case badPageIndex(Int, Int)
        case badReserved(UInt8)
        case badMagic(UInt32)
        case badAckLength(Int)
        case pageChecksumRejected(String)
        case xdStringRejected(String)

        var errorDescription: String? {
            switch self {
            case let .badLength(expect, actual):
                return "页帧长度必须恰好 \(expect) 字节（实际 \(actual)）"
            case let .badTag(a, b):
                return String(format: "页帧标记不是 58 54，实际 %02x %02x", a, b)
            case let .badPrefix(a, b):
                return String(format: "首两字节不是 58 44 / 58 54（实际 %02x %02x）", a, b)
            case let .badPages(n):
                return "总页数应为 1..\(XTO.swPagesMax)（实际 \(n)）"
            case let .badVersion(v):
                return "协议版本应为 \(XTO.swProtoVer)（实际 \(v)）"
            case let .badPageIndex(p, n):
                return "页码非法 \(p)（共 \(n) 页）"
            case let .badReserved(v):
                return String(format: "rsv 保留位必须为 0（实际 0x%02X）", v)
            case let .badMagic(v):
                return String(format: "magic 不匹配（0x%08X）", v)
            case let .badAckLength(n):
                return "ACK 内容不足 2 字节（实际 \(n)）"
            case let .pageChecksumRejected(why):
                return "XT 前缀但页帧校验被拒：\(why)"
            case let .xdStringRejected(why):
                return "XD 前缀但串校验被拒：\(why)"
            }
        }
    }

    struct Status {
        let flags: UInt8
        let diag: UInt8
        let diag2: UInt8
        /// 状态镜像第 8 字节：本地克隆高级开关用它报告能力位与扩展字节（flags2）状态。
        let reserved: UInt8
        let ckGood: UInt16
        let can3fdBus: UInt16
        let inj293: UInt32
        let inj3fdSet: UInt32
        let inj3fdClear: UInt32
        let inj3fd: UInt32
        let txFails: UInt32
        let cnt293Can1: UInt32
        let cnt293Can2: UInt32
        let cnt3fdCan1: UInt32
        let bigEndian: Bool
        let cnt331Raw: UInt8?
        let cnt331: Int?
        let diagPatched: Bool

        /// 本地克隆扩展字节：bit0 自动打灯确认变道（reserved 0x10），bit1 解锁不限距离召唤（reserved 0x04）。
        var localCloneExtFlags: UInt8 {
            var out: UInt8 = 0
            if reserved & 0x10 != 0 { out |= 0x01 }
            if reserved & 0x04 != 0 { out |= 0x02 }
            return out
        }
    }

    struct XDVer {
        let e: Int
        let q: Int
        let s: Int
        let n: Int
        let d: Int
        let t: Int?
        let u: Int

        var fmt: String { "\(e).\(q).\(s).\(n).\(d)" }
        var str: String { t.map { "\(fmt).\($0).\(u)" } ?? "\(fmt)" }
    }

    enum V5Kind {
        case absent
        case legacy144          // 对应源码里的 144/0 隐道
        case v5
        case unknown
    }

    // MARK: 帧构造

    static func buildSet(flags: [UInt8], extFlags: UInt8? = nil) -> [UInt8] {
        var payload: [UInt8] = [flags.first ?? 0]
        if let extFlags { payload.append(extFlags & 0x0F) }
        return XTFrame.build(0x82, 0x01, payload)
    }

    static func buildQuery(page: [UInt8]) -> [UInt8] {
        XTFrame.build(0x82, 0x02, [page.first ?? 0])
    }

    static func buildProbeSet(flags: [UInt8]) -> [UInt8] {
        XTFrame.build(0x82, 0x00, [0x58, 0x54, 0x01, flags.first ?? 0])
    }

    /// 144/0 隐道保存：最后一字节 = (seat << 6) | 0x20 | (flags & 0x0F)。
    /// 本地克隆带扩展字节时第二字节为 `0xB0 | (extFlags & 0x0F)`，否则保持发送 0xFF。
    static func buildCovertSave(apTime: [UInt8], apNumber: [UInt8],
                                driversSeat: [UInt8], flags: [UInt8],
                                extFlags: UInt8? = nil) -> [UInt8] {
        let fl = flags.first ?? 0
        let seat = driversSeat.first ?? 0
        let t = apTime.first ?? 1
        let n = apNumber.first ?? 1
        let gate = UInt8((Int(seat & 0x03) << 6) | 0x20 | Int(fl & 0x0F))
        let extByte: UInt8 = extFlags.map { 0xB0 | ($0 & 0x0F) } ?? 0xFF
        return XTFrame.build(XTO.Cmd.box.rawValue, 0x00,
                             [0xFF, extByte, t, n, UInt8(0xA0) | ((fl >> 4) & 0x0F), gate])
    }

    static func buildCovertQuery(apTime: [UInt8], apNumber: [UInt8],
                                 driversSeat: [UInt8], page: [UInt8]) -> [UInt8] {
        let seat = driversSeat.first ?? 0
        let pg = page.first ?? 0
        let t = apTime.first ?? 1
        let n = apNumber.first ?? 1
        let gate = UInt8((Int(seat & 0x03) << 6) | 0x30 | Int(pg & 0x03))
        return XTFrame.build(XTO.Cmd.box.rawValue, 0x00, [0xFF, 0xFF, t, n, 0xFF, gate])
    }

    // MARK: 解码

    static func decodePage(_ payload: [UInt8]) -> Result<Page, DecodeError> {
        guard payload.count == XTO.swRespLen else {
            return .failure(.badLength(XTO.swRespLen, payload.count))
        }
        guard payload[0] == XTO.swPageTag0, payload[1] == XTO.swPageTag1 else {
            // 58 44 是 XD 健康串的头，不是开关页帧
            if payload[0] == 0x58, payload[1] == 0x44 {
                return .failure(.badPrefix(payload[0], payload[1]))
            }
            return .failure(.badTag(payload[0], payload[1]))
        }
        let pages = Int(payload[3])
        guard pages >= 1, pages <= XTO.swPagesMax else { return .failure(.badPages(pages)) }
        guard Int(payload[4]) == XTO.swProtoVer else { return .failure(.badVersion(Int(payload[4]))) }
        let page = Int(payload[2])
        guard page < pages else { return .failure(.badPageIndex(page, pages)) }
        let rsv = payload[5]
        guard rsv == 0x00 || rsv == 0x01 || rsv == 0x03 else {
            return .failure(.pageChecksumRejected("rsv 保留位 0x\(String(format: "%02X", rsv))"))
        }
        return .success(Page(ver: Int(payload[4]), page: page, pages: pages,
                             data: Array(payload[6..<(6 + XTO.swPageData)])))
    }

    /// 0x82/0x01、0x90/0x00 的确认应答：至少 2 字节（状态 + 回显）
    static func parseAck(_ payload: [UInt8]) -> Result<(UInt8, UInt8), DecodeError> {
        guard payload.count >= 2 else { return .failure(.badAckLength(payload.count)) }
        return .success((payload[0], payload[1]))
    }

    /// 58 44 = "XD"：固件自检健康串，不是开关页帧
    static func looksLikeXD(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 2 else { return false }
        return bytes[0] == 0x58 && bytes[1] == 0x44
    }

    static func xdStringCheck(_ text: String) -> Result<XDVer, DecodeError> {
        guard let v = parseXD(text) else { return .failure(.xdStringRejected(text)) }
        return .success(v)
    }

    static func image(from pages: [Page?], requiredPageCount: Int? = nil) -> [UInt8]? {
        var segments: [Int: [UInt8]] = [:]
        var total: Int?
        var version: Int?
        for entry in pages {
            guard let page = entry, page.data.count == XTO.swPageData,
                  (1...XTO.swPagesMax).contains(page.pages),
                  (0..<page.pages).contains(page.page), page.ver == XTO.swProtoVer,
                  total == nil || total == page.pages,
                  version == nil || version == page.ver else { return nil }
            if let existing = segments[page.page], existing != page.data { return nil }
            total = page.pages
            version = page.ver
            segments[page.page] = page.data
        }
        guard let total else { return nil }
        let count = requiredPageCount ?? total
        guard count > 0, count <= total else { return nil }
        var image: [UInt8] = []
        for index in 0..<count {
            guard let segment = segments[index] else { return nil }
            image.append(contentsOf: segment)
        }
        return image
    }

    static func decodeStatus(_ img: [UInt8]) -> Status? {
        guard img.count >= XTO.swImageLen else { return nil }
        let le = UInt32(img[0]) | UInt32(img[1]) << 8 | UInt32(img[2]) << 16 | UInt32(img[3]) << 24
        let be = UInt32(img[3]) | UInt32(img[2]) << 8 | UInt32(img[1]) << 16 | UInt32(img[0]) << 24
        guard le == XTO.swMagic || be == XTO.swMagic else { return nil }
        let big = le != XTO.swMagic

        func u16(_ o: Int) -> UInt16 {
            if big { return UInt16(img[o]) << 8 | UInt16(img[o + 1]) }
            return UInt16(img[o + 1]) << 8 | UInt16(img[o])
        }
        func u32(_ o: Int) -> UInt32 {
            if big {
                return UInt32(img[o]) << 24 | UInt32(img[o + 1]) << 16
                    | UInt32(img[o + 2]) << 8 | UInt32(img[o + 3])
            }
            return UInt32(img[o + 3]) << 24 | UInt32(img[o + 2]) << 16
                | UInt32(img[o + 1]) << 8 | UInt32(img[o])
        }

        let cnt331Raw: UInt8? = img.count > XTO.swImageLen ? img[48] : nil
        let diagPatched = (img[5] & 0x08) != 0

        return Status(flags: img[4],
                      diag: img[5],
                      diag2: img[6],
                      reserved: img[7],
                      ckGood: u16(8),
                      can3fdBus: u16(10),
                      inj293: u32(20),
                      inj3fdSet: u32(24),
                      inj3fdClear: u32(28),
                      inj3fd: u32(24),
                      txFails: u32(32),
                      cnt293Can1: u32(36),
                      cnt293Can2: u32(40),
                      cnt3fdCan1: u32(44),
                      bigEndian: big,
                      cnt331Raw: cnt331Raw,
                      cnt331: cnt331Raw.map(Int.init),
                      diagPatched: diagPatched)
    }

    // MARK: 位判定

    static func flagOn(_ flags: UInt8, _ key: String) -> Bool {
        switch key {
        case "AP_293":    return flags & XTO.flag293 != 0
        case "TLSSC_3FD": return flags & XTO.flag3FD != 0
        case "DND":       return flags & XTO.flagDND != 0
        case "GOG":       return flags & XTO.flag3FDB38 == 0   // 反向位
        case "GOG_GATE":  return flags & XTO.flagHWY != 0
        case "EAP":       return flags & XTO.flagUSRegions != 0
        case "SUMMON":    return flags & XTO.flagR79 != 0
        default:          return false
        }
    }

    /// 反向位：清 0 表示绿灯续行开
    static func greenOn(_ flags: UInt8) -> Bool { flags & XTO.flag3FDB38 == 0 }

    // MARK: 版本串

    private static let xdPattern = try! NSRegularExpression(pattern: #"XD[Vv]?([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)(?:\.([0-9]+))?\.([0-9]+)?"#)

    static func parseXD(_ s: String) -> XDVer? {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        guard let m = xdPattern.firstMatch(in: s, range: range) else { return nil }
        func g(_ i: Int) -> Int? {
            guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
            return Int(s[r])
        }
        guard let e = g(1), let q = g(2), let st = g(3), let n = g(4), let d = g(5) else { return nil }
        return XDVer(e: e, q: q, s: st, n: n, d: d, t: g(6), u: g(7) ?? 0)
    }

    static func xdFromBytes(_ bytes: [UInt8]) -> XDVer? {
        guard let text = String(bytes: bytes, encoding: .ascii) else { return nil }
        return parseXD(text)
    }

    static func classifyV5(_ bytes: [UInt8]) -> V5Kind {
        if bytes.isEmpty { return .absent }
        if bytes.count >= 6, bytes[0] == 0xFF, bytes[1] == 0xFF { return .legacy144 }
        if bytes.contains(0x58), bytes.contains(0x54) { return .v5 }
        return .unknown
    }

    static func isVr3b(_ v: String) -> Bool {
        let body = v.replacingOccurrences(of: "MCU_V", with: "")
            .split(separator: "_").first.map(String.init)?.uppercased() ?? ""
        return body.contains("R3B") || body.contains("R3C") || body.contains("R3D")
    }

    static func isVr4(_ v: String) -> Bool {
        let body = v.replacingOccurrences(of: "MCU_V", with: "")
            .split(separator: "_").first.map(String.init)?.uppercased() ?? ""
        return body.contains("R4")
    }
}

// MARK: - OTA

enum XTOTA {

    static func beBytes(_ n: Int, _ width: Int) -> [UInt8] {
        let v = UInt32(truncatingIfNeeded: n)
        return (0..<width).reversed().map { UInt8((v >> (8 * $0)) & 0xFF) }
    }

    static func versionFrame(type: [UInt8]) -> [UInt8] {
        XTFrame.build(XTO.Cmd.ota.rawValue, 0x00, [type.first ?? 0])
    }

    static func infoFrame(type: [UInt8], info: XTCrc32.Info) -> [UInt8] {
        var p: [UInt8] = [type.first ?? 0]
        p += beBytes(info.packetLength, 2)
        p += beBytes(info.totalNumber, 2)
        p += beBytes(info.totalLength, 4)
        p += beBytes(Int(info.crcData), 4)
        return XTFrame.build(XTO.Cmd.ota.rawValue, 0x02, p)
    }

    static func dataFrame(type: [UInt8], seq: Int, chunk: [UInt8]) -> [UInt8] {
        var p: [UInt8] = [type.first ?? 0]
        p += beBytes(chunk.count, 2)
        p += beBytes(seq, 2)
        p += chunk
        return XTFrame.build(XTO.Cmd.ota.rawValue, 0x03, p)
    }

    static func resultFrame() -> [UInt8] {
        XTFrame.build(XTO.Cmd.ota.rawValue, 0x04, [])
    }

    /// 0x72/0x04 应答里若带 4 字节 CRC，取出来和小地端/大端都比一次
    static func crcFromResult(_ payload: [UInt8]) -> UInt32? {
        guard payload.count >= 5 else { return nil }
        return UInt32(payload[1]) << 24 | UInt32(payload[2]) << 16
            | UInt32(payload[3]) << 8 | UInt32(payload[4])
    }

    static func resultMeaning(_ status: UInt8) -> String {
        switch status {
        case 2: return "升级失败"
        case 3: return "升级超时"
        case 0, 1: return "升级成功"
        default: return String(format: "未知状态 0x%02x", status)
        }
    }

    /// 逐包应答的「接受」白名单。
    ///
    /// 协议按 0/1 接受、2 失败、3 超时定义。改成白名单是为了让未定义值（例如 0xFF、
    /// 或解析错位读到的垃圾字节）不再被当成「这一包收下了」——刷写是破坏性操作，
    /// 误报成功的代价高于报错。
    static func packetAccepted(_ status: UInt8) -> Bool {
        switch status {
        case 0x00, 0x01: return true
        default: return false
        }
    }

    /// 结果帧的「成功」白名单。口径与 `packetAccepted` 一致。
    static func resultSucceeded(_ status: UInt8) -> Bool {
        switch status {
        case 0x00, 0x01: return true
        default: return false
        }
    }
}

// MARK: - 收流分帧

final class XTRxDemux {
    private var buf: [UInt8] = []
    private let maxBuffer = 8192

    /// 一帧切分结果。结构合法与否单独带出来，是否按策略丢弃由调用方决定。
    struct Frame {
        let bytes: [UInt8]
        let checksumMatches: Bool
    }

    func reset() { buf.removeAll(keepingCapacity: true) }

    /// 按 55 AA 切帧，处理分包 / 粘包。只切不判，校验结论随帧返回。
    func feed(_ bytes: [UInt8]) -> [Frame] {
        buf.append(contentsOf: bytes)
        var out: [Frame] = []
        while true {
            while buf.count >= 2 && !(buf[0] == 0x55 && buf[1] == 0xAA) {
                buf.removeFirst()
            }
            if buf.count < 7 { break }
            let len = Int(buf[4]) << 8 | Int(buf[5])
            let total = 6 + len + 1
            if buf.count < total { break }
            let frame = Array(buf[0..<total])
            out.append(Frame(bytes: frame,
                             checksumMatches: XTFrame.checksumMatches(frame)))
            buf.removeFirst(total)
        }
        if buf.count > maxBuffer { buf.removeFirst(buf.count - maxBuffer) }
        return out
    }

    /// 从缓冲里找第一条 cmd/sub 匹配的 payload
    func payload(cmd: UInt8, sub: UInt8) -> [UInt8]? {
        var i = 0
        while i + 7 <= buf.count {
            guard buf[i] == 0x55, buf[i + 1] == 0xAA else { i += 1; continue }
            let len = Int(buf[i + 4]) << 8 | Int(buf[i + 5])
            guard i + 6 + len + 1 <= buf.count else { return nil }
            let frame = Array(buf[i..<(i + 6 + len + 1)])
            if buf[i + 2] == cmd, buf[i + 3] == sub,
               !XTFrame.isChecksumVerified || XTFrame.checksumMatches(frame) {
                return Array(buf[(i + 6)..<(i + 6 + len)])
            }
            i += 6 + len + 1
        }
        return nil
    }
}

// MARK: - 面向使用者的中文日志（只影响展示，不参与协议和状态判定）

enum XTLogLevel: String {
    case info = "提示"
    case success = "完成"
    case warning = "注意"
    case error = "失败"
}

struct XTLogEntry: Identifiable {
    let id: Int
    let date: Date
    var lastDate: Date
    let level: XTLogLevel
    let message: String
    var repetitions = 1

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var timeText: String { Self.clock.string(from: lastDate) }
    var exportLine: String {
        let times = repetitions > 1
            ? "\(Self.clock.string(from: date))–\(timeText)"
            : timeText
        let repeatText = repetitions > 1 ? "（重复 \(repetitions) 次）" : ""
        return "[\(times)] [\(level.rawValue)] \(message)\(repeatText)"
    }
}

struct XTLogStore {
    static let diagnosticLimit = 8000
    static let summaryLimit = 200

    private(set) var entries: [XTLogEntry] = []
    private(set) var diagnosticLines: [String] = []
    private(set) var receivedFrames = 0
    private(set) var sentFrames = 0
    private(set) var hiddenRoutineCount = 0
    private(set) var droppedDiagnosticLines = 0
    private(set) var droppedSummaryEntries = 0
    private(set) var summaryRevision = 0
    private var nextID = 0

    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"
        return formatter
    }()

    mutating func append(_ original: String, at date: Date = Date()) {
        // 两套独立缓冲：后台上报再多，也不会挤掉关键事件。
        diagnosticLines.append("[\(Self.timestamp.string(from: date))] \(original)")
        if diagnosticLines.count > Self.diagnosticLimit {
            let removed = diagnosticLines.count - Self.diagnosticLimit
            diagnosticLines.removeFirst(removed)
            droppedDiagnosticLines += removed
        }
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("RX 55 AA "), Self.isWireLine(text) {
            receivedFrames += 1
            hiddenRoutineCount += 1
            return
        }
        if text.hasPrefix("TX 55 AA "), Self.isWireLine(text) {
            sentFrames += 1
            hiddenRoutineCount += 1
            return
        }
        guard let event = Self.present(text) else {
            hiddenRoutineCount += 1
            return
        }
        if let last = entries.last,
           last.message == event.message, last.level == event.level,
           date.timeIntervalSince(last.lastDate) >= 0,
           date.timeIntervalSince(last.lastDate) <= 10 {
            entries[entries.count - 1].repetitions += 1
            entries[entries.count - 1].lastDate = date
        } else {
            nextID += 1
            entries.append(XTLogEntry(id: nextID, date: date, lastDate: date,
                                      level: event.level, message: event.message))
            if entries.count > Self.summaryLimit {
                entries.removeFirst()
                droppedSummaryEntries += 1
            }
        }
        summaryRevision += 1
    }

    private static func isWireLine(_ text: String) -> Bool {
        let bytes = text.dropFirst(3).split(separator: " ")
        return bytes.count >= 7 && bytes.allSatisfy { $0.count == 2 && UInt8($0, radix: 16) != nil }
    }

    private static func present(_ text: String) -> (message: String, level: XTLogLevel)? {
        guard !text.isEmpty else { return nil }
        // 先识别问题，再折叠明细，避免把“CRC 校验失败”等错误当作校验参数隐藏。
        let problemMarkers = ["❌", "⚠", "失败", "错误", "超时", "不符", "被拒", "未同步", "拒绝",
                              "已中止", "缺少", "空文件", "未获得", "未开启", "断开", "未确认", "未读到", "已停止"]
        let lowercased = text.lowercased()
        let englishFailure = ["error", "failed", "failure", "timeout"].contains { lowercased.contains($0) }
        // 警告符号可能附带文本/表情变体选择符，按基础 Unicode 标量识别。
        let hasWarningSymbol = text.unicodeScalars.contains { $0.value == 0x26A0 }
        let hasProblem = hasWarningSymbol || englishFailure || problemMarkers.contains(where: { text.contains($0) })
        if !hasProblem {
            if text.hasPrefix("跳过 "), text.contains("不是小特盒子") { return nil }
            if text.hasPrefix("已扫到的设备：") || text.hasPrefix("发现设备 ") { return nil }
            if text.hasPrefix("CRC ") || (text.contains(" 字节 · CRC ") && text.contains("md5t")) { return nil }
        }

        if text.hasPrefix("开始搜索 XiaoteBox"), !hasProblem { return ("正在搜索小特盒子…", .info) }
        if text == "已连接，正在发现服务…" { return ("蓝牙已连上，正在准备通信…", .info) }
        if text.hasPrefix("服务与通知就绪"), !hasProblem { return ("盒子已连接，通信已就绪", .success) }
        if text == "bootloader 已确认" { return ("盒子已进入升级模式，开始发送固件", .info) }
        if text.contains("读取成功，flags="), !hasProblem { return ("开关状态已同步，可以查看当前设置", .success) }
        if text == "已同步基础开关状态；扩展诊断页不参与开关判定" { return nil }
        if text.hasPrefix("回读一致 ✓"), !hasProblem { return ("设置已保存，并已核对盒子实际状态", .success) }
        if text.hasPrefix("回读 0x"), text.contains("≠") {
            return ("保存后的状态与预期不同，当前固件可能未支持此项；请刷新后核对", .warning)
        }
        if text.hasPrefix("144/0 查询失败：") || text.hasPrefix("0x82/2 查询失败：") {
            let reason = text.components(separatedBy: "查询失败：").dropFirst().joined(separator: "查询失败：")
            return ("开关状态暂未读到：\(reason)", .warning)
        }
        if text == "用户发起固件更新" { return ("开始刷写所选固件，正在请求升级模式…", .info) }
        if text == "数据包已发完" { return ("固件数据已发完，正在等待盒子校验", .info) }
        if text.hasPrefix("✅ 固件更新完成"), !hasProblem {
            return ("固件发送流程已完成，等待盒子重启并重新连接", .info)
        }
        if text.hasPrefix("末包已明确确认，校验连接结束") {
            return ("末包已确认，校验连接已结束；暂按盒子重启处理，等待重新连接", .warning)
        }
        if text.hasPrefix("危险帧守卫拦下") {
            return ("已拦截一条不符合要求的保存指令，本次设置未发送", .warning)
        }

        let message = text
            .replacingOccurrences(of: "❌ ", with: "")
            .replacingOccurrences(of: "⚠️ ", with: "")
            .replacingOccurrences(of: "\u{26A0}\u{FE0E} ", with: "")
            .replacingOccurrences(of: "⚠ ", with: "")
            .replacingOccurrences(of: "✅ ", with: "")
            .replacingOccurrences(of: "🔓 ", with: "")
            .replacingOccurrences(of: "status=", with: "盒子应答码=")
            .replacingOccurrences(of: "bootloader", with: "升级程序")
        let fatal = ["❌", "错误", "校验失败", "更新失败", "校验未确认", "连接失败", "服务发现失败",
                     "通知订阅失败", "特征发现失败", "未获得蓝牙权限", "蓝牙未开启",
                     "所选文件是空", "是空文件", "固件过大", "已中止", "页帧被拒", "日志导出失败", "数据通知已停止"]
        if englishFailure || fatal.contains(where: { text.contains($0) }) { return (message, .error) }
        let caution = ["⚠", "失败", "超时", "不符", "被拒", "未同步", "拒绝", "尚未",
                       "没发现", "没找到", "不支持", "缺少", "未连接", "断开", "拦截", "重试", "未确认"]
        if hasWarningSymbol || caution.contains(where: { text.contains($0) }) { return (message, .warning) }
        let success = ["读取完成", "读取成功", "已重新连接", "全部关闭完成"]
        if success.contains(where: { text.contains($0) }) { return (message, .success) }
        return (message, .info)
    }

    var exportText: String {
        let header = """
        小特盒子 · 诊断日志
        导出时间：\(Self.timestamp.string(from: Date()))
        关键事件与原始数据分别保留；关键事件按发生顺序排列，短时间重复项合并计数。
        已折叠详细记录 \(hiddenRoutineCount) 条（收到 \(receivedFrames) 帧，发出 \(sentFrames) 帧）。
        关键事件最多保留 \(Self.summaryLimit) 项，更早 \(droppedSummaryEntries) 项已移出。
        原始记录最多保留 \(Self.diagnosticLimit) 条，更早 \(droppedDiagnosticLines) 条已移出；这不是无限期的完整记录。
        
        ===== 中文关键事件 =====
        """
        let summary = entries.isEmpty ? "暂无关键事件" : entries.map(\.exportLine).joined(separator: "\n")
        return header + "\n" + summary + "\n\n===== 原始诊断数据（保留原文）=====\n"
            + diagnosticLines.joined(separator: "\n") + "\n"
    }
}
