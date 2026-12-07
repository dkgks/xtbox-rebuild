//
//  XTBoxEngine.swift
//  小特盒子2.0
//
//  业务层：能力判定 / 开关读写 / OTA 状态机 / 固件清单
//

import Foundation
import Combine

@MainActor
final class XTBoxEngine: ObservableObject {

    // MARK: 能力

    enum Support: String {
        case unknown
        case v5          // 新版 0x82 标准通道
        case covert      // 144/0 隐道
        case none
    }

    enum Channel: String {
        case none
        case v5
        case covert
    }

    // MARK: 固件

    /// 默认预选固件：稳定版·表盘兼容（保留官方版本号 1.1.49、支持官方表盘、已实车验证）
    static let defaultFirmwareID = "mcu_1.1.49_dialcompat"

    struct Firmware: Identifiable, Equatable {
        let id: String
        let label: String
        let note: String
        let group: String
        let url: URL?
        let data: [UInt8]
        var size: Int { data.count }
        var crcHex: String { String(format: "%08X", XTCrc32.compute(data)) }
        /// 固件头 0x25A..0x269 的 16 个 ASCII 十六进制字符（整包 MD5[8:24] 大写）
        var md5t: String {
            guard data.count >= 0x26A else { return "—" }
            return String(bytes: data[0x25A..<0x26A], encoding: .ascii) ?? "—"
        }
        var version: String {
            guard let head = String(bytes: data[0..<min(0x400, data.count)], encoding: .ascii) else { return "—" }
            guard let r = head.range(of: "MCU_") else { return "—" }
            let tail = head[r.lowerBound...].prefix(28)
            return String(tail.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." })
        }
    }

    // MARK: 对外状态

    var ble: XTBoxBLE? { didSet { bind() } }

    @Published private(set) var support: Support = .unknown
    @Published private(set) var isR3b = false
    @Published private(set) var isVr4 = false
    @Published private(set) var channel: Channel = .none

    @Published private(set) var flags: UInt8 = 0
    @Published private(set) var intentFlags: UInt8 = 0
    @Published private(set) var status: XTSwitch.Status?

    @Published private(set) var pendingSwitch: String?
    @Published private(set) var allOffBusy = false
    @Published private(set) var isReading = false
    @Published private(set) var readStage = "读取开关状态"

    /// 刷写参数，对齐镜像站「4 · 刷写」的每包重试 / 包间延时
    @Published var flashRetries: Int = 8
    @Published var flashGapMs: Int = 0

    @Published private(set) var otaState: XTO.OtaState = .idle
    @Published private(set) var otaProgress: Double = 0
    @Published private(set) var otaMessage = ""
    @Published private(set) var isRecoveringWriteChannel = false

    @Published private(set) var dangerBlocked = 0
    @Published private(set) var r79Unlocked = false

    @Published var selectedFirmware: Firmware?

    /// 随 App 打包的 12 个固件（Resources/Firmware/），启动后按目录读入
    @Published private(set) var bundledVerified = 0   // 长度/CRC32/md5t 三项都对得上的个数
    @Published private(set) var bundledFirmware: [Firmware] = []
    @Published private(set) var bundledLoaded = false

    private var bag = Set<AnyCancellable>()
    private var rebootWatchdog: Task<Void, Never>?

    init(ble: XTBoxBLE? = nil) {
        self.ble = ble
        bind()
    }

    private func bind() {
        bag.removeAll()
        resetSwitchState()
        guard let ble else { return }
        ble.$state
            .removeDuplicates()
            .sink { [weak self] st in
                guard let self else { return }
                if st == .ready {
                    let wasWaitingForReboot = self.otaState == .rebooting
                    Task { @MainActor in
                        await self.readState()
                        if wasWaitingForReboot, self.otaState == .rebooting,
                           self.ble?.state == .ready {
                            self.rebootWatchdog?.cancel()
                            self.setOtaState(.idle, "小特盒子已重新连接")
                            self.ble?.log("小特盒子已重新连接，刷写锁定已解除")
                        }
                    }
                } else {
                    self.resetSwitchState()
                }
            }
            .store(in: &bag)

        ble.$dangerBlockedCount
            .assign(to: &$dangerBlocked)
    }

    // MARK: 读状态

    private var readRequestID: UUID?
    private var recoveryRequestID: UUID?
    private var connectionID = UUID()
    private var switchSettings: XTSwitch.Settings?

    private func resetSwitchState() {
        if isRecoveringWriteChannel {
            setOtaState(.recovering, "恢复未完成：连接已变化，请重新连接后重试")
        }
        recoveryRequestID = nil
        isRecoveringWriteChannel = false
        connectionID = UUID()
        readRequestID = nil
        isReading = false
        writeRequestID = nil
        pendingSwitch = nil
        allOffBusy = false
        r79Unlocked = false
        isR3b = false
        isVr4 = false
        status = nil
        flags = 0
        intentFlags = 0
        support = .unknown
        channel = .none
        switchSettings = nil
        readStage = "等待连接后读取开关状态"
        ble?.covertConfirmed = false
    }

    private func readIsCurrent(_ id: UUID, on transport: XTBoxBLE) -> Bool {
        readRequestID == id && ble === transport && transport.state == .ready
    }

    /// 只查询盒子的实际状态；连接、刷新与写入后回读均不发送设置探针。
    @discardableResult
    func readState() async -> Bool {
        guard let ble, ble.state == .ready, !isReading,
              otaState != .enteringOTA, otaState != .flashing,
              otaState != .verifying else { return false }
        let id = UUID()
        readRequestID = id
        isReading = true
        status = nil
        switchSettings = nil
        defer {
            if readRequestID == id {
                isReading = false
                readRequestID = nil
            }
        }

        readStage = "正在校验固件版本"
        if let payload = try? await ble.request(frame: XTOTA.versionFrame(type: [0]),
                                                expect: [(0x72, 0x01), (0x72, 0x00)],
                                                timeoutMs: 1500) {
            guard readIsCurrent(id, on: ble) else { return false }
            let text = String(bytes: payload.filter { (0x20...0x7E).contains($0) }, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { ble.updateFirmwareVersion(text) }
        }
        guard readIsCurrent(id, on: ble) else { return false }
        firmwareVersionCheck(ble.firmwareVersion)

        // 隐道查询/保存复用设备原有设置，避免硬编码覆盖其它客户端的配置。
        readStage = "正在读取盒子基础设置"
        if let payload = try? await ble.request(frame: XTFrame.build(0x90, 0x01, []),
                                                expect: [(0x90, 0x01)], timeoutMs: 1500) {
            guard readIsCurrent(id, on: ble) else { return false }
            switchSettings = XTSwitch.Settings(payload)
        }
        guard readIsCurrent(id, on: ble) else { return false }

        if await readSwitchPages(channel: .covert, id: id, on: ble) { return true }
        guard readIsCurrent(id, on: ble) else { return false }
        if await readSwitchPages(channel: .v5, id: id, on: ble) { return true }
        guard readIsCurrent(id, on: ble) else { return false }
        status = nil
        intentFlags = flags
        support = .none
        channel = .none
        readStage = "状态未同步：未读到完整开关状态，请刷新重试"
        ble.log(readStage)
        return false
    }

    private func firmwareVersionCheck(_ v: String) {
        isR3b = XTSwitch.isVr3b(v)
        isVr4 = XTSwitch.isVr4(v)
    }

    private func readSwitchPages(channel ch: Channel, id: UUID, on ble: XTBoxBLE) async -> Bool {
        let covert = ch == .covert
        readStage = covert ? "正在查询开关状态（144/0）" : "正在查询开关状态（0x82/2）"
        var pages: [XTSwitch.Page?] = []
        var total: Int?
        // flags 与现有诊断字段位于前 48 字节。扩展固件报 5–8 页时，
        // 读取完整基础四页，不猜测隐道仅两位页码之外的扩展编码。
        for index in 0..<XTO.swPages {
            guard readIsCurrent(id, on: ble) else { return false }
            let settings = switchSettings ?? XTSwitch.Settings()
            let frame = covert
                ? XTSwitch.buildCovertQuery(apTime: [settings.apTime], apNumber: [settings.apNumber],
                                            driversSeat: [settings.driversSeat], page: [UInt8(index)])
                : XTSwitch.buildQuery(page: [UInt8(index)])
            do {
                let payload = try await ble.request(frame: frame,
                                                    expect: [(0x90, 0x00), (0x82, 0x02)], timeoutMs: 2200)
                guard readIsCurrent(id, on: ble) else { return false }
                switch XTSwitch.decodePage(payload) {
                case let .success(page):
                    guard page.page == index, page.pages >= XTO.swPages,
                          total == nil || total == page.pages else {
                        ble.log("状态页序号或总页数不一致，放弃本次回读")
                        return false
                    }
                    total = page.pages
                    pages.append(page)
                case let .failure(error):
                    ble.log("页帧被拒：\(error.localizedDescription)")
                    return false
                }
            } catch {
                if readIsCurrent(id, on: ble) {
                    ble.log("\(covert ? "144/0" : "0x82/2") 查询失败：\(error.localizedDescription)")
                }
                return false
            }
        }
        guard readIsCurrent(id, on: ble),
              let image = XTSwitch.image(from: pages, requiredPageCount: XTO.swPages),
              let actual = XTSwitch.decodeStatus(image) else { return false }
        apply(actual, channel: ch)
        ble.covertConfirmed = covert
        ble.log(String(format: "%@ 读取成功，flags=0x%02X", covert ? "144/0" : "0x82/2", actual.flags))
        if (total ?? 0) > XTO.swPages {
            ble.log("已同步基础开关状态；扩展诊断页不参与开关判定")
        }
        return true
    }

    private func apply(_ st: XTSwitch.Status, channel ch: Channel) {
        flags = st.flags
        intentFlags = st.flags
        channel = ch
        support = ch == .v5 ? .v5 : .covert
        r79Unlocked = st.diagPatched
        readStage = "读取完成"
        status = st
    }

    // MARK: 写开关

    private func sendFlags(_ f: UInt8) async throws {
        guard let ble else { throw XTBLEError.notReady }
        let frame: [UInt8]
        if channel == .v5 {
            frame = XTSwitch.buildSet(flags: [f])
        } else {
            guard channel == .covert, let settings = switchSettings else {
                throw XTBLEError.unexpected("未读到盒子基础设置，请刷新后重试；本次未写入开关")
            }
            frame = XTSwitch.buildCovertSave(apTime: [settings.apTime], apNumber: [settings.apNumber],
                                             driversSeat: [settings.driversSeat], flags: [f])
        }
        do {
            _ = try await ble.request(frame: frame, expect: [(0x82, 0x01), (0x90, 0x00)])
        } catch XTBLEError.timeout {
            // 部分网站兼容固件只执行保存、不返回 ACK；结果由随后纯查询确认，绝不重发保存。
            ble.log("保存应答超时，正在回读盒子实际状态确认结果")
        }
    }

    // MARK: 开关位映射（对齐镜像站 lib/xtbox-protocol.js 的 FLAG 表）

    static func flagMask(_ key: String) -> UInt8? {
        switch key {
        case "AP_293":    return XTO.flag293      // 0x01
        case "TLSSC_3FD": return XTO.flag3FD      // 0x02
        case "DND":       return XTO.flagDND      // 0x04
        case "GOG":       return XTO.flag3FDB38   // 0x08 反向位：清 0 才是开
        case "GOG_GATE":  return XTO.flagHWY      // 0x10 绿灯续行的前置闸门
        case "EAP":       return XTO.flagUSRegions // 0x20 EAP 层级注入 / 自动泊车总闸
        case "SUMMON":    return XTO.flagR79      // 0x40 召唤解锁
        default:          return nil
        }
    }

    /// 反向位只有 GOG 一个：位清 0 表示"开"
    static func isInverted(_ key: String) -> Bool { key == "GOG" }

    static func isSwitchOn(_ flags: UInt8, _ key: String) -> Bool {
        guard let mask = flagMask(key) else { return false }
        return isInverted(key) ? (flags & mask) == 0 : (flags & mask) != 0
    }

    /// 纯位运算与设备识别分离；反向位和联动算法不构成允许写入的依据。
    static func switchTarget(_ flags: UInt8, _ key: String, on desiredOn: Bool) -> UInt8? {
        guard let mask = flagMask(key) else { return nil }
        var target = flags
        let setBit = desiredOn != isInverted(key)
        if setBit { target |= mask } else { target &= ~mask }
        if key == "GOG", desiredOn { target |= XTO.flagHWY }
        return target
    }

    // MARK: 逐项识别（界面与用户操作入口共用）

    /// 完整 XT40 状态同步后，保守策略仅开放四个基础配置位；其余功能还需要设备能力证据。
    /// 当前协议没有逐项能力表，不能把待刷固件、版本名称或位值 0 当作支持证明。
    var recognizedSwitchMask: UInt8 {
        guard ble?.state == .ready, status != nil, channel == .v5 || channel == .covert else { return 0 }
        return XTO.flag293 | XTO.flag3FD | XTO.flagDND | XTO.flagHWY
    }

    /// nil 沿用未连接时的未知占位；false 是已识别且确认为关闭，两者不能混用。
    func recognizedSwitchValue(_ key: String) -> Bool? {
        guard let mask = Self.flagMask(key), recognizedSwitchMask & mask == mask else { return nil }
        return Self.isSwitchOn(flags, key)
    }

    var canEditRecognizedSwitches: Bool {
        canStartSwitchWrite && recognizedSwitchMask != 0
            && (channel != .covert || switchSettings != nil)
    }

    // MARK: 写开关

    private var writeRequestID: UUID?
    private var swBusy: Bool { writeRequestID != nil }

    private var canStartSwitchWrite: Bool {
        ble?.state == .ready && status != nil && !isReading && !swBusy
            && pendingSwitch == nil && !allOffBusy && !isRecoveringWriteChannel
            && otaState != .enteringOTA && otaState != .flashing
            && otaState != .verifying && otaState != .rebooting
    }

    /// 用户写入串行执行；成功与否只看随后的设备回读，不把本地意图当作设备状态。
    @discardableResult
    private func applySwitches(_ target: UInt8) async -> Bool {
        guard let ble, ble.state == .ready, status != nil, !swBusy else { return false }
        let id = UUID()
        let session = connectionID
        writeRequestID = id
        intentFlags = target
        defer {
            if writeRequestID == id {
                writeRequestID = nil
                intentFlags = flags
            }
        }
        do {
            try await sendFlags(target)
            try await Task.sleep(nanoseconds: 400_000_000)
            guard session == connectionID, writeRequestID == id, ble.state == .ready else { return false }
            guard await readState() else {
                if session == connectionID {
                    readStage = "写入已发送，但回读未完成；请刷新确认实际状态"
                    ble.log(readStage)
                }
                return false
            }
            guard session == connectionID, writeRequestID == id else { return false }
            if flags == target {
                ble.log(String(format: "回读一致 ✓ flags=0x%02X", flags))
                return true
            }
            ble.log(String(format: "回读 0x%02X ≠ 期望 0x%02X（该固件可能不支持这一位）", flags, target))
        } catch {
            guard session == connectionID else { return false }
            intentFlags = flags
            readStage = "写开关失败：\(error.localizedDescription)"
            ble.log(readStage)
        }
        return false
    }

    func toggle(_ id: String) async {
        guard canEditRecognizedSwitches, recognizedSwitchValue(id) != nil else { return }
        let desiredOn = !Self.isSwitchOn(flags, id)
        let session = connectionID
        pendingSwitch = id
        defer {
            if session == connectionID { pendingSwitch = nil }
        }
        // 写入前再查询一次，基于盒子最新 flags 保留其它网站设置的无关位。
        guard await readState(), session == connectionID else { return }
        guard recognizedSwitchValue(id) != nil,
              let target = Self.switchTarget(flags, id, on: desiredOn) else { return }
        await applySwitches(target)
    }

    func allOff() async {
        guard canEditRecognizedSwitches else { return }
        let session = connectionID
        allOffBusy = true
        defer {
            if session == connectionID { allOffBusy = false }
        }
        guard await readState(), session == connectionID else { return }
        // 只关闭已识别功能；模式位、未识别功能位和保留位均沿用设备实际值。
        let keep = UInt8(XTO.flagHWY | XTO.flag3FDB38)
        let clear = recognizedSwitchMask & ~keep
        guard clear != 0 else { return }
        if await applySwitches(flags & ~clear) {
            ble?.log("全部关闭完成（保留模式位和未识别项）")
        }
    }

    func setR79Flag(_ bit: UInt8, on: Bool) async {
        guard canEditRecognizedSwitches, bit != 0,
              bit & ~recognizedSwitchMask == 0 else { return }
        let session = connectionID
        pendingSwitch = "R79"
        defer {
            if session == connectionID { pendingSwitch = nil }
        }
        guard await readState(), session == connectionID,
              bit & ~recognizedSwitchMask == 0 else { return }
        var target = flags
        if on { target |= bit } else { target &= ~bit }
        await applySwitches(target)
    }

    /// 仅恢复异常结束后的通道；正在刷写或另有设备操作时保持互锁。
    var canRecoverWriteChannel: Bool {
        otaState == .recovering && ble?.state == .ready
            && !isRecoveringWriteChannel && !isReading && !swBusy
            && pendingSwitch == nil && !allOffBusy
    }

    /// 复位过期状态并读取设备确认，不发送设置、授权或继续刷写指令。
    @discardableResult
    func unlockWriteChannel() async -> Bool {
        guard canRecoverWriteChannel, let transport = ble else { return false }
        rebootWatchdog?.cancel()
        rebootWatchdog = nil
        // 失效上一轮设备快照与请求代次，R79 等标志只能由下方读回重新确认。
        resetSwitchState()
        let session = connectionID
        let requestID = UUID()
        recoveryRequestID = requestID
        isRecoveringWriteChannel = true
        defer {
            if recoveryRequestID == requestID {
                recoveryRequestID = nil
                isRecoveringWriteChannel = false
            }
        }
        otaProgress = 0
        setOtaState(.recovering, "正在恢复写通道，读取盒子状态…")
        transport.log("用户手动解除")

        let confirmed = await readState()
        // 旧连接的迟到回复或上一轮恢复不得覆盖新连接、新恢复的结果。
        guard recoveryRequestID == requestID, session == connectionID,
              ble === transport, transport.state == .ready else { return false }
        guard confirmed, status != nil else {
            setOtaState(.recovering, "恢复未完成：未读到完整状态，请重新连接盒子后重试")
            transport.log(otaMessage)
            return false
        }
        setOtaState(.idle, "写通道已恢复，已读取盒子当前状态")
        transport.log("🔓 已解除写通道锁定")
        return true
    }

    // MARK: OTA

    private func setOtaState(_ s: XTO.OtaState, _ msg: String) {
        otaState = s
        if !msg.isEmpty { otaMessage = msg }
        if s == .idle { otaProgress = 0 }
    }

    func flash() async {
        guard !isRecoveringWriteChannel, let ble, let fw = selectedFirmware else { return }
        guard ble.state == .ready else {
            ble.log("未连接盒子，刷写按钮已锁定。")
            otaMessage = "未连接盒子：先连上盒子再刷写。"
            return
        }
        guard fw.size > 0 else {
            otaMessage = "所选固件是空文件（0 字节），换一个再刷。"
            ble.log("所选文件是空的（0 字节）")
            return
        }
        guard fw.size <= XTO.maxFirmwareBytes else {
            otaMessage = String(format: "固件过大（%.2f MB），协议上限 16 MB，已中止", Double(fw.size) / 1_048_576.0)
            ble.log(otaMessage)
            return
        }
        guard fw.md5t != "—" else {
            otaMessage = "这个固件头里没有 md5t，bootloader 会拒收第二段，已中止。"
            ble.log(otaMessage)
            return
        }
        // 内置固件带清单 CRC32；对不上就别进升级模式，免得盒子停在 bootloader。
        if let meta = XTFirmwareCatalog.all.first(where: { $0.id == fw.id }), meta.crcHex != fw.crcHex {
            setOtaState(.recovering, "固件 CRC32 与清单不符，已中止")
            ble.log("固件 CRC32 与清单不符，已中止（清单 \(meta.crcHex) / 实测 \(fw.crcHex)）")
            return
        }

        ble.log("用户发起固件更新")
        let info = XTCrc32.info(fw.data)
        let type: [UInt8] = [0]
        let retries = min(20, max(1, flashRetries))
        let gapMs = min(500, max(0, flashGapMs))

        // ① 信息帧就是升级入口：普通固件对 0x72/0x00 只回版本串（0x72/0x01），
        //    原版与镜像站都直接发信息帧，首字节 0x01 才表示盒子已进入升级模式。
        otaProgress = 0
        setOtaState(.enteringOTA, "进入升级模式…")
        var entered = false
        for attempt in 1...retries {
            if attempt > 1 {
                otaMessage = "进入升级模式未被确认，正在重试（第 \(attempt)/\(retries) 次）…"
            }
            do {
                let payload = try await ble.request(frame: XTOTA.infoFrame(type: type, info: info),
                                                     expect: [(0x72, 0x04), (0x72, 0x01)], timeoutMs: 3000)
                if payload.count >= 1, payload[0] == 0x01 { entered = true; break }
                let status = payload.first ?? 0xFF
                ble.log(String(format: "进入升级模式未确认（第 %d 次）：status=0x%02X", attempt, status))
            } catch {
                if attempt < retries {
                    ble.log("进入升级模式第 \(attempt) 次失败：\(error.localizedDescription)")
                }
            }
            if attempt < retries {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        guard entered else {
            setOtaState(.recovering, "固件更新失败：盒子未进入升级模式")
            ble.log("❌ 更新失败：连续 \(retries) 次没等到升级模式确认")
            return
        }
        ble.log("bootloader 已确认")

        // ② 逐包发送：序号从 1 开始，第 n 包带 bytes[(n-1)×256 ..< n×256]
        setOtaState(.flashing, "正在写入固件…")
        let pk = info.packetLength
        let total = info.totalNumber
        var lastPacketStatus: UInt8?
        var loggedProgressStep = 0
        for seq in 1...total {
            let start = (seq - 1) * pk
            let chunk = Array(fw.data[start..<min(start + pk, fw.data.count)])
            var ok = false
            for attempt in 1...retries {
                if !XTFrame.otaFrameAllowed(cmd: 0x72, state: otaState) { break }
                do {
                    let payload = try await ble.request(frame: XTOTA.dataFrame(type: type, seq: seq, chunk: chunk),
                                                         expect: [(0x72, 0x04)], timeoutMs: 4000)
                    let status = payload.first ?? 0x00
                    if status != 0x02, status != 0x03 {
                        lastPacketStatus = payload.first
                        ok = true
                        break
                    }
                    ble.log(String(format: "包 #%d 被拒（第 %d 次）：status=0x%02X", seq, attempt, status))
                } catch {
                    if attempt > 1 {
                        ble.log("包 #\(seq) 第 \(attempt) 次重试：\(error.localizedDescription)")
                    }
                }
                if attempt < retries {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
            guard ok else {
                setOtaState(.recovering, "包 #\(seq) 连续 \(retries) 次失败，已中止")
                ble.log("❌ 更新失败：包 #\(seq) 连续 \(retries) 次失败")
                return
            }
            if gapMs > 0, seq < total {
                try? await Task.sleep(nanoseconds: UInt64(gapMs) * 1_000_000)
            }
            otaProgress = Double(seq) / Double(total)
            // 关键日志最多记录约十次进度；逐包原始收发仍保留在详细日志中。
            let progressStep = seq * 10 / total
            if progressStep > loggedProgressStep {
                loggedProgressStep = progressStep
                ble.log("固件发送进度：\(seq * 100 / total)%（已确认 \(seq)/\(total) 包）")
            }
            if seq % 16 == 0 || seq == total {
                otaMessage = "已发送 \(seq)/\(total) 包，每包都等盒子确认后才发下一包，整包约 1–3 分钟。别锁屏。"
            }
        }
        ble.log("数据包已发完")

        // ③ 等校验：0/1 表示成功，2 失败，3 超时（与原版及镜像站判定一致）
        setOtaState(.verifying, "等待盒子校验…")
        do {
            let tail = try await ble.request(frame: XTOTA.resultFrame(),
                                             expect: [(0x72, 0x04)], timeoutMs: 12000)
            let status = tail.first ?? 0x01
            if status == 0x02 || status == 0x03 {
                let label = XTOTA.resultMeaning(status)
                setOtaState(.recovering, "\(label)：盒子报告 status=\(String(format: "%02X", status))")
                ble.log("❌ 更新失败：盒子回报 \(label)")
                return
            }
        } catch {
            // 仅末包明确回 0，且校验遇到超时/断连/未就绪，才采用镜像站的重启兜底。
            let rebootError: Bool
            if let bleError = error as? XTBLEError {
                switch bleError {
                case .timeout, .disconnected, .notReady: rebootError = true
                default: rebootError = false
                }
            } else {
                rebootError = false
            }
            guard lastPacketStatus == 0x00, rebootError else {
                setOtaState(.recovering, "固件校验未确认：\(error.localizedDescription)")
                ble.log("❌ 更新失败：\(otaMessage)")
                return
            }
            ble.log("末包已明确确认，校验连接结束，按盒子正在重启处理：\(error.localizedDescription)")
        }
        setOtaState(.rebooting, "数据包已发完，等待重启")
        ble.log("✅ 固件更新完成，盒子将自动重启")
        scheduleRebootWatchdog()
    }

    private func scheduleRebootWatchdog() {
        rebootWatchdog?.cancel()
        rebootWatchdog = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 180_000_000_000)   // 180s
            await MainActor.run {
                guard self.otaState == .rebooting else { return }
                self.setOtaState(.recovering, "等待重启超时")
                self.ble?.log("⚠️ 等待盒子重启超时；确认盒子正常后可手动解除锁定")
            }
        }
    }

    // MARK: 固件载入

    /// 读包内固件；每个都跟清单里的 size / CRC32 / md5t 对一遍，对不上就报警（防止打包串包）
    func loadBundledFirmware() {
        guard !bundledLoaded else { return }
        bundledLoaded = true
        var out: [Firmware] = []
        var verified = 0
        for meta in XTFirmwareCatalog.all {
            guard let bytes = XTFirmwareCatalog.data(for: meta) else {
                ble?.log("⚠️ 包内缺少固件：\(meta.file)")
                continue
            }
            let fw = Firmware(id: meta.id, label: meta.label, note: meta.note, group: meta.group,
                              url: XTFirmwareCatalog.fileURL(for: meta), data: bytes)
            var ok = true
            if fw.size != meta.size {
                ble?.log("⚠️ \(meta.file) 长度不符：包内 \(meta.size) / 实测 \(fw.size)")
                ok = false
            } else if fw.crcHex != meta.crcHex {
                ble?.log("⚠️ \(meta.file) CRC32 不符：清单 \(meta.crcHex) / 实测 \(fw.crcHex)")
                ok = false
            } else if fw.md5t != meta.md5t {
                ble?.log("⚠️ \(meta.file) md5t 不符：清单 \(meta.md5t) / 固件头 \(fw.md5t)")
                ok = false
            }
            if ok { verified += 1 }
            out.append(fw)
        }
        bundledFirmware = out
        bundledVerified = verified
        if out.isEmpty {
            ble?.log("⚠️ 内置固件一个都没读到，请用「从文件选择」导入 .bin")
        } else {
            var totalBytes = 0
            for fw in out { totalBytes += fw.size }
            ble?.log("内置固件已载入 \(out.count) 个（\(totalBytes) 字节）· 校验通过 \(verified)/\(out.count)")
        }

        // 预选一个稳的：稳定版·表盘兼容（保留官方版本号 1.1.49，已实车验证）。
        // 用户没手动选过时才会这样，避免覆盖他自己的选择。
        if selectedFirmware == nil,
           let def = out.first(where: { $0.id == Self.defaultFirmwareID }) {
            selectedFirmware = def
            ble?.log("默认已选：\(def.group) · \(def.label)")
            ble?.log("  \(def.size) 字节 · CRC \(def.crcHex) · md5t \(def.md5t)（可在固件页换）")
        }
    }

    func selectBundled(id: String) {
        loadBundledFirmware()
        guard let fw = bundledFirmware.first(where: { $0.id == id }) else {
            ble?.log("内置固件里没有 \(id)")
            return
        }
        guard fw.size > 0 else { ble?.log("\(fw.label) 是空文件"); return }
        selectedFirmware = fw
        ble?.log("已选择内置固件：\(fw.group) · \(fw.label)")
        ble?.log("  \(fw.size) 字节 · CRC \(fw.crcHex) · md5t \(fw.md5t)")
    }

    static func firmware(fromFile url: URL, data: Data) -> Firmware {
        let bytes = [UInt8](data)
        let name = url.deletingPathExtension().lastPathComponent
        let label: String
        if bytes.count < 47_000 {
            label = "⚠️ 文件只有 \(bytes.count) 字节，不像 MCU 固件（正常约 47–54 KB），确认没选错？"
        } else {
            label = name
        }
        return Firmware(id: url.lastPathComponent, label: label, note: "", group: "外部文件",
                        url: url, data: bytes)
    }
}
