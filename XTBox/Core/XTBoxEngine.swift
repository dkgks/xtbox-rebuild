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
    // 用户对当前连接中已安装支持 EAP/召唤的专属固件的声明；与待刷文件选择分离。
    @Published private var confirmedV3FirmwareVersion: String?

    var v3FirmwareConfirmed: Bool {
        guard let version = confirmedV3FirmwareVersion, let ble, ble.state == .ready else { return false }
        return version == ble.firmwareVersion
    }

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
    @Published private(set) var isFinishingFlash = false
    @Published private(set) var otaFailed = false

    @Published private(set) var dangerBlocked = 0
    @Published private(set) var r79Unlocked = false

    @Published var selectedFirmware: Firmware?

    /// 随 App 打包的 12 个固件（Resources/Firmware/），启动后按目录读入
    @Published private(set) var bundledVerified = 0   // 长度/CRC32/md5t 三项都对得上的个数
    @Published private(set) var bundledFirmware: [Firmware] = []
    @Published private(set) var bundledLoaded = false

    private var bag = Set<AnyCancellable>()
    private var rebootWatchdog: Task<Void, Never>?
    private var rebootRefreshTask: Task<Void, Never>?
    // Internal clock injection keeps regression timers deterministic; production uses 3.5s / 180s.
    var flashSleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    private var flashRequestID: UUID?
    private var finishingRequestID: UUID?
    private var lastPacketConfirmed = false
    private var expectedRebootGeneration: UUID?
    private struct RebootWait {
        let id: UUID
        let transport: XTBoxBLE
        let deviceID: UUID?
        let userDisconnectGeneration: UUID
    }
    private var rebootWait: RebootWait?
    private var rebootWaitTransportGeneration: UUID?
    private var flashUserDisconnectGeneration: UUID?

    init(ble: XTBoxBLE? = nil) {
        self.ble = ble
        bind()
    }

    private func bind() {
        bag.removeAll()
        cancelRebootWait()
        interruptFlash("连接已变化，固件更新任务已结束，请重新连接后重试")
        resetSwitchState()
        guard let ble else { return }
        ble.$state
            .removeDuplicates()
            .sink { [weak self, weak ble] st in
                guard let self, let ble, self.ble === ble else { return }
                if let wait = self.rebootWait,
                   wait.userDisconnectGeneration != ble.userDisconnectGeneration {
                    self.cancelRebootWait()
                }
                if self.rebootWait != nil {
                    self.rebootWaitTransportGeneration = ble.connectionGeneration
                }
                if st == .ready {
                    self.interruptFlash("连接已变化，固件更新任务已结束，请重新连接后重试")
                    let session = self.connectionID
                    let generation = ble.connectionGeneration
                    // @Published emits before storage changes; resume only after this event.
                    Task { @MainActor [weak self, weak ble] in
                        guard let self, let ble, self.ble === ble,
                              self.connectionID == session, ble.connectionGeneration == generation,
                              ble.state == .ready else { return }
                        if let wait = self.rebootWait {
                            guard wait.transport === ble,
                                  wait.deviceID == ble.connectedDeviceID else {
                                self.cancelRebootWait()
                                _ = await self.readState()
                                return
                            }
                            await self.refreshAfterFlash(wait)
                        } else {
                            _ = await self.readState()
                        }
                    }
                } else {
                    self.rebootRefreshTask?.cancel()
                    self.rebootRefreshTask = nil
                    // A disconnect during final verification may be the bootloader reboot.
                    // Only its exact disconnected transport generation can use the ACK=0 fallback.
                    if self.flashRequestID != nil, self.otaState == .verifying,
                       self.lastPacketConfirmed, st == .idle,
                       self.flashUserDisconnectGeneration == ble.userDisconnectGeneration {
                        self.expectedRebootGeneration = ble.connectionGeneration
                    } else {
                        self.interruptFlash("连接已变化，固件更新任务已结束，请重新连接后重试")
                    }
                    self.resetSwitchState()
                    if st == .idle, let wait = self.rebootWait {
                        self.scheduleRebootRefresh(wait)
                    }
                }
            }
            .store(in: &bag)

        ble.$dangerBlockedCount
            .assign(to: &$dangerBlocked)
    }

    // MARK: 读状态

    private var readRequestID: UUID?
    private var readTransportGeneration: UUID?
    private var connectionID = UUID()
    private var switchSettings: XTSwitch.Settings?

    private func resetSwitchState() {
        connectionID = UUID()
        readRequestID = nil
        isReading = false
        writeRequestID = nil
        pendingSwitch = nil
        allOffBusy = false
        finishingRequestID = nil
        isFinishingFlash = false
        clearSwitchSnapshot()
    }

    private func clearSwitchSnapshot() {
        r79Unlocked = false
        isR3b = false
        isVr4 = false
        status = nil
        confirmedV3FirmwareVersion = nil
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
            && readTransportGeneration == transport.connectionGeneration && !Task.isCancelled
    }

    /// 只查询盒子的实际状态；连接、刷新与写入后回读均不发送设置探针。
    @discardableResult
    func readState() async -> Bool {
        await refreshState(switchSession: nil)
    }

    /// Only the switch operation that owns this connection may run its pre/post-save read.
    private func refreshState(switchSession: UUID?) async -> Bool {
        if let switchSession {
            guard switchSession == connectionID else { return false }
        } else {
            guard !swBusy, pendingSwitch == nil, !allOffBusy else { return false }
        }
        let wait = rebootWait
        let session = connectionID
        let generation = ble?.connectionGeneration
        let complete = await queryState(finishing: nil)
        if complete, let wait, waitIsCurrent(wait), session == connectionID,
           generation == ble?.connectionGeneration, status != nil {
            confirmRebootRefresh(wait)
        }
        return complete
    }

    private func queryState(finishing owner: UUID?) async -> Bool {
        guard let ble, ble.state == .ready, !isReading, flashRequestID == nil,
              !isFinishingFlash || (owner != nil && finishingRequestID == owner),
              otaState != .enteringOTA, otaState != .flashing,
              otaState != .verifying else { return false }
        let generation = ble.connectionGeneration
        let id = UUID()
        readRequestID = id
        readTransportGeneration = generation
        isReading = true
        status = nil
        r79Unlocked = false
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
            if !text.isEmpty {
                if let confirmed = confirmedV3FirmwareVersion, confirmed != text {
                    confirmedV3FirmwareVersion = nil
                    ble.log("设备版本已变化，专属固件确认已清除")
                }
                ble.updateFirmwareVersion(text)
            }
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
        case "GOG_GATE":  return XTO.flagHWY      // 0x10 高速自动暂停；沿用内部标识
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
        guard let mask = flagMask(key),
              var target = switchTarget(flags, mask: mask, on: desiredOn != isInverted(key)) else { return nil }
        if key == "GOG", desiredOn { target |= XTO.flagHWY }
        return target
    }

    private static func hasAPConflict(_ flags: UInt8) -> Bool {
        let pair = XTO.flag293 | XTO.flagUSRegions
        return flags & pair == pair
    }

    /// AP / EAP 后开启的生效；已有冲突须由用户选定其中一项，不替无关操作作选择。
    static func switchTarget(_ flags: UInt8, mask: UInt8, on: Bool) -> UInt8? {
        guard mask != 0 else { return nil }
        if on, hasAPConflict(mask) { return nil }
        var target = flags
        if on {
            target |= mask
            if mask & XTO.flag293 != 0 { target &= ~XTO.flagUSRegions }
            if mask & XTO.flagUSRegions != 0 { target &= ~XTO.flag293 }
        } else {
            target &= ~mask
        }
        return hasAPConflict(target) ? nil : target
    }

    /// 全部关闭精确保留 0x08 / 0x10；EAP、召唤及其它位全部清除。
    static func allOffTarget(_ flags: UInt8) -> UInt8 {
        flags & (XTO.flag3FDB38 | XTO.flagHWY)
    }

    private func reportAPConflict() {
        ble?.log("AP 自动变道与 EAP 互斥：请先选择保留其中一项，再调整其它开关")
    }

    // MARK: 逐项识别（界面与用户操作入口共用）

    /// 完整 XT40 状态同步后开放四个基础位；EAP/召唤共用用户确认的专属固件入口。
    /// 镜像站用待刷文件 ID 包含 _eap 筛选，但普通/EAP/泊车版会共用设备版本串，
    /// 且 0x20 同时用于 EAP 与泊车。待刷文件、版本名或位值均不自动确认 V3 功能。
    var recognizedSwitchMask: UInt8 {
        guard ble?.state == .ready, status != nil, channel == .v5 || channel == .covert else { return 0 }
        let basic = XTO.flag293 | XTO.flag3FD | XTO.flagDND | XTO.flagHWY
        let v3 = XTO.flagUSRegions | XTO.flagR79
        return v3FirmwareConfirmed ? basic | v3 : basic
    }

    /// 只声明当前已安装支持 EAP/召唤的专属固件；不发设置、授权或刷写指令。
    @discardableResult
    func confirmCurrentV3Firmware() -> Bool {
        guard canEditRecognizedSwitches, let ble else { return false }
        confirmedV3FirmwareVersion = ble.firmwareVersion
        ble.log("专属固件类型由用户确认（仅本次连接）；EAP 与召唤值仍以盒子回读为准")
        return true
    }

    @discardableResult
    func clearCurrentV3FirmwareConfirmation() -> Bool {
        guard canEditRecognizedSwitches else { return false }
        confirmedV3FirmwareVersion = nil
        ble?.log("已清除本次连接的专属固件确认")
        return true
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
            && pendingSwitch == nil && !allOffBusy && !isFinishingFlash && flashRequestID == nil
            && otaState != .enteringOTA && otaState != .flashing
            && otaState != .verifying && otaState != .rebooting
    }

    /// 用户写入串行执行；成功与否只看随后的设备回读，不把本地意图当作设备状态。
    @discardableResult
    private func applySwitches(_ target: UInt8) async -> Bool {
        guard let ble, ble.state == .ready, status != nil, !swBusy else { return false }
        guard !Self.hasAPConflict(target) else {
            reportAPConflict()
            return false
        }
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
            guard await refreshState(switchSession: session) else {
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
        guard await refreshState(switchSession: session), session == connectionID else { return }
        guard recognizedSwitchValue(id) != nil else { return }
        guard let target = Self.switchTarget(flags, id, on: desiredOn) else {
            reportAPConflict()
            return
        }
        await applySwitches(target)
    }

    func allOff() async {
        guard canEditRecognizedSwitches else { return }
        let session = connectionID
        allOffBusy = true
        defer {
            if session == connectionID { allOffBusy = false }
        }
        guard await refreshState(switchSession: session), session == connectionID else { return }
        if await applySwitches(Self.allOffTarget(flags)) {
            ble?.log("全部关闭完成（仅保留绿灯续行和高速自动暂停状态）")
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
        guard await refreshState(switchSession: session), session == connectionID,
              bit & ~recognizedSwitchMask == 0 else { return }
        guard let target = Self.switchTarget(flags, mask: bit, on: on) else {
            reportAPConflict()
            return
        }
        await applySwitches(target)
    }

    // MARK: OTA

    private func setOtaState(_ s: XTO.OtaState, _ msg: String) {
        if s == .enteringOTA { confirmedV3FirmwareVersion = nil }
        otaState = s
        if !msg.isEmpty { otaMessage = msg }
        if s == .idle { otaProgress = 0 }
    }

    private func cancelRebootWait() {
        rebootWait = nil
        rebootWaitTransportGeneration = nil
        rebootRefreshTask?.cancel()
        rebootRefreshTask = nil
        rebootWatchdog?.cancel()
        rebootWatchdog = nil
    }

    private func interruptFlash(_ message: String) {
        guard flashRequestID != nil else { return }
        flashRequestID = nil
        flashUserDisconnectGeneration = nil
        expectedRebootGeneration = nil
        lastPacketConfirmed = false
        otaFailed = true
        setOtaState(.idle, message)
        ble?.log("❌ 更新失败：\(message)")
    }

    private func flashIsCurrent(_ id: UUID, session: UUID, generation: UUID,
                                userGeneration: UUID, on transport: XTBoxBLE) -> Bool {
        flashRequestID == id && connectionID == session && ble === transport
            && transport.connectionGeneration == generation
            && transport.userDisconnectGeneration == userGeneration
            && transport.state == .ready && !Task.isCancelled
    }

    /// Release OTA ownership before the one optional pure read; its independent token
    /// keeps new flash/switch/ordinary reads interlocked until cleanup actually exits.
    private func finishFlashFailure(_ message: String, id: UUID, on transport: XTBoxBLE,
                                    logMessage: String? = nil) async {
        guard flashRequestID == id, ble === transport else { return }
        flashRequestID = nil
        flashUserDisconnectGeneration = nil
        expectedRebootGeneration = nil
        lastPacketConfirmed = false
        resetSwitchState()
        finishingRequestID = id
        isFinishingFlash = true
        otaFailed = true
        setOtaState(.idle, message)
        transport.log(logMessage ?? "❌ 更新失败：\(message)")
        let session = connectionID
        let generation = transport.connectionGeneration
        defer {
            if finishingRequestID == id {
                finishingRequestID = nil
                isFinishingFlash = false
            }
        }
        guard transport.state == .ready, !Task.isCancelled else { return }
        let complete = await queryState(finishing: id)
        guard finishingRequestID == id, connectionID == session, ble === transport,
              transport.connectionGeneration == generation, transport.state == .ready else { return }
        if !complete {
            clearSwitchSnapshot()
            readStage = "状态未知：自动读取未完成，请重新连接或刷新"
        }
        // otaMessage / otaFailed deliberately retain the actual flash failure.
    }

    private func waitIsCurrent(_ wait: RebootWait) -> Bool {
        rebootWait?.id == wait.id && ble === wait.transport
            && rebootWaitTransportGeneration == wait.transport.connectionGeneration
            && wait.userDisconnectGeneration == wait.transport.userDisconnectGeneration
            && (wait.transport.state != .ready || wait.transport.connectedDeviceID == wait.deviceID)
            && !Task.isCancelled
    }

    private func refreshAfterFlash(_ wait: RebootWait) async {
        let transport = wait.transport
        guard waitIsCurrent(wait), transport.state == .ready,
              transport.connectedDeviceID == wait.deviceID,
              flashRequestID == nil, !isFinishingFlash, !isReading,
              !swBusy, pendingSwitch == nil, !allOffBusy else { return }
        let session = connectionID
        let generation = transport.connectionGeneration
        let id = wait.id
        finishingRequestID = id
        isFinishingFlash = true
        defer {
            if finishingRequestID == id {
                finishingRequestID = nil
                isFinishingFlash = false
            }
        }
        let complete = await queryState(finishing: id)
        guard waitIsCurrent(wait), finishingRequestID == id,
              connectionID == session, transport.connectionGeneration == generation,
              transport.state == .ready else { return }
        if complete, status != nil {
            confirmRebootRefresh(wait)
        } else {
            clearSwitchSnapshot()
            readStage = "状态未知：自动读取未完成，请重新连接或刷新"
            setOtaState(.idle, "固件更新完成，状态未同步，请重新连接或刷新")
        }
    }

    private func confirmRebootRefresh(_ wait: RebootWait) {
        guard waitIsCurrent(wait), wait.transport.state == .ready,
              wait.transport.connectedDeviceID == wait.deviceID, status != nil else { return }
        cancelRebootWait()
        setOtaState(.idle, "小特盒子已重新连接，状态已刷新")
        wait.transport.log("小特盒子已重新连接，状态已刷新")
    }

    private func finishFlashSuccess(id: UUID, deviceID: UUID?, userGeneration: UUID,
                                    on transport: XTBoxBLE) {
        guard flashRequestID == id, ble === transport,
              transport.userDisconnectGeneration == userGeneration else { return }
        flashRequestID = nil
        flashUserDisconnectGeneration = nil
        expectedRebootGeneration = nil
        lastPacketConfirmed = false
        resetSwitchState()
        otaFailed = false
        setOtaState(.idle, "固件更新完成，盒子将自动重启")
        transport.log("✅ 固件更新完成，盒子将自动重启")
        let wait = RebootWait(id: id, transport: transport, deviceID: deviceID,
                              userDisconnectGeneration: userGeneration)
        rebootWait = wait
        rebootWaitTransportGeneration = transport.connectionGeneration
        scheduleRebootRefresh(wait)
        rebootWatchdog = Task { [weak self] in
            guard let self else { return }
            do { try await self.flashSleep(180_000_000_000) } catch { return }
            guard self.waitIsCurrent(wait) else { return }
            self.cancelRebootWait()
            // Invalidate only this wait's held read, never unrelated switch work.
            if self.finishingRequestID == wait.id { self.resetSwitchState() }
            self.otaFailed = true
            self.setOtaState(.idle, "重连超时，请重新连接")
            transport.log("⚠️ 重连超时，请重新连接；本次刷写已结束，本地占用已释放。")
        }
    }

    private func scheduleRebootRefresh(_ wait: RebootWait) {
        rebootRefreshTask?.cancel()
        let session = connectionID
        let transport = wait.transport
        let generation = transport.connectionGeneration
        rebootRefreshTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.flashSleep(3_500_000_000) } catch { return }
            guard self.waitIsCurrent(wait), self.connectionID == session,
                  transport.connectionGeneration == generation else { return }
            if transport.state == .ready {
                await self.refreshAfterFlash(wait)
            } else {
                transport.wantReconnectAfterOTA()
            }
        }
    }

    func flash() async {
        // Engine entry points enforce serialization even if callers bypass the UI.
        guard flashRequestID == nil, !isFinishingFlash, !isReading, !swBusy,
              pendingSwitch == nil, !allOffBusy,
              otaState != .enteringOTA, otaState != .flashing, otaState != .verifying,
              let ble, let fw = selectedFirmware else { return }
        cancelRebootWait()
        func preflightFailure(_ message: String, logMessage: String? = nil) {
            otaFailed = true
            setOtaState(.idle, message)
            ble.log(logMessage ?? message)
        }
        guard ble.state == .ready else {
            preflightFailure("未连接盒子：先连上盒子再刷写。", logMessage: "未连接盒子，刷写按钮已锁定。")
            return
        }
        guard fw.size > 0 else {
            preflightFailure("所选固件是空文件（0 字节），换一个再刷。", logMessage: "所选文件是空的（0 字节）")
            return
        }
        guard fw.size <= XTO.maxFirmwareBytes else {
            preflightFailure(String(format: "固件过大（%.2f MB），协议上限 16 MB，已中止", Double(fw.size) / 1_048_576.0))
            return
        }
        guard fw.md5t != "—" else {
            preflightFailure("这个固件头里没有 md5t，bootloader 会拒收第二段，已中止。")
            return
        }
        if let meta = XTFirmwareCatalog.all.first(where: { $0.id == fw.id }), meta.crcHex != fw.crcHex {
            preflightFailure("固件 CRC32 与清单不符，已中止")
            ble.log("固件 CRC32 与清单不符，已中止（清单 \(meta.crcHex) / 实测 \(fw.crcHex)）")
            return
        }

        resetSwitchState()
        let id = UUID()
        let session = connectionID
        let generation = ble.connectionGeneration
        let userGeneration = ble.userDisconnectGeneration
        let deviceID = ble.connectedDeviceID
        flashRequestID = id
        flashUserDisconnectGeneration = userGeneration
        expectedRebootGeneration = nil
        lastPacketConfirmed = false
        otaFailed = false
        defer {
            // Cancellation or an unhandled stale path must release only its own task.
            if flashRequestID == id {
                interruptFlash(Task.isCancelled ? "固件更新已取消，请重新连接或刷新" : "连接已变化，固件更新任务已结束，请重新连接后重试")
                resetSwitchState()
            }
        }
        func current() -> Bool {
            flashIsCurrent(id, session: session, generation: generation,
                           userGeneration: userGeneration, on: ble)
        }
        func pause(_ nanoseconds: UInt64) async -> Bool {
            do { try await flashSleep(nanoseconds) } catch { return false }
            return current()
        }
        ble.log("用户发起固件更新")
        let info = XTCrc32.info(fw.data)
        let type: [UInt8] = [0]
        let retries = min(20, max(1, flashRetries))
        let gapMs = min(500, max(0, flashGapMs))
        otaProgress = 0
        setOtaState(.enteringOTA, "进入升级模式…")
        // ① 信息帧就是升级入口，首字节 0x01 才表示已进入升级模式。
        var entered = false
        for attempt in 1...retries {
            guard current() else { return }
            if attempt > 1 {
                otaMessage = "进入升级模式未被确认，正在重试（第 \(attempt)/\(retries) 次）…"
            }
            do {
                let payload = try await ble.request(frame: XTOTA.infoFrame(type: type, info: info),
                                                     expect: [(0x72, 0x04), (0x72, 0x01)], timeoutMs: 3000)
                guard current() else { return }
                if payload.count >= 1, payload[0] == 0x01 { entered = true; break }
                let status = payload.first ?? 0xFF
                ble.log(String(format: "进入升级模式未确认（第 %d 次）：status=0x%02X", attempt, status))
            } catch {
                guard current() else { return }
                if attempt < retries {
                    ble.log("进入升级模式第 \(attempt) 次失败：\(error.localizedDescription)")
                }
            }
            if attempt < retries, !(await pause(120_000_000)) { return }
        }
        guard entered else {
            await finishFlashFailure("固件更新失败：盒子未进入升级模式", id: id, on: ble,
                                     logMessage: "❌ 更新失败：连续 \(retries) 次没等到升级模式确认")
            return
        }
        ble.log("bootloader 已确认")
        // ② 序号从 1 开始，每包确认后再推进，保留原有帧与重试规则。
        setOtaState(.flashing, "正在写入固件…")
        let pk = info.packetLength
        let total = info.totalNumber
        var lastPacketStatus: UInt8?
        var loggedProgressStep = 0
        for seq in 1...total {
            guard current() else { return }
            let start = (seq - 1) * pk
            let chunk = Array(fw.data[start..<min(start + pk, fw.data.count)])
            var ok = false
            for attempt in 1...retries {
                guard current() else { return }
                if !XTFrame.otaFrameAllowed(cmd: 0x72, state: otaState) { break }
                do {
                    let payload = try await ble.request(frame: XTOTA.dataFrame(type: type, seq: seq, chunk: chunk),
                                                         expect: [(0x72, 0x04)], timeoutMs: 4000)
                    guard current() else { return }
                    let status = payload.first ?? 0x00
                    if status != 0x02, status != 0x03 {
                        lastPacketStatus = payload.first
                        lastPacketConfirmed = seq == total && payload.first == 0x00
                        ok = true
                        break
                    }
                    ble.log(String(format: "包 #%d 被拒（第 %d 次）：status=0x%02X", seq, attempt, status))
                } catch {
                    guard current() else { return }
                    if attempt > 1 {
                        ble.log("包 #\(seq) 第 \(attempt) 次重试：\(error.localizedDescription)")
                    }
                }
                if attempt < retries, !(await pause(120_000_000)) { return }
            }
            guard ok else {
                await finishFlashFailure("包 #\(seq) 连续 \(retries) 次失败，已中止", id: id, on: ble,
                                         logMessage: "❌ 更新失败：包 #\(seq) 连续 \(retries) 次失败")
                return
            }
            if gapMs > 0, seq < total, !(await pause(UInt64(gapMs) * 1_000_000)) { return }
            guard current() else { return }
            otaProgress = Double(seq) / Double(total)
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
        // ③ 0/1 成功，2 失败，3 超时；仅末包明确 ACK=0 允许原重启兜底。
        setOtaState(.verifying, "等待盒子校验…")
        do {
            let tail = try await ble.request(frame: XTOTA.resultFrame(),
                                             expect: [(0x72, 0x04)], timeoutMs: 12000)
            guard current() else { return }
            let status = tail.first ?? 0x01
            if status == 0x02 || status == 0x03 {
                let label = XTOTA.resultMeaning(status)
                await finishFlashFailure("\(label)：盒子报告 status=\(String(format: "%02X", status))", id: id, on: ble,
                                         logMessage: "❌ 更新失败：盒子回报 \(label)")
                return
            }
        } catch {
            let rebootError: Bool
            if let bleError = error as? XTBLEError {
                switch bleError {
                case .timeout, .disconnected, .notReady: rebootError = true
                default: rebootError = false
                }
            } else { rebootError = false }
            // The only transport transition accepted here is this task's observed
            // final-ACK reboot disconnect, never a scan/new device/manual disconnect.
            let sameRebootDisconnect = flashRequestID == id && self.ble === ble
                && expectedRebootGeneration == ble.connectionGeneration && ble.state == .idle
                && userGeneration == ble.userDisconnectGeneration && !Task.isCancelled
            guard current() || sameRebootDisconnect else { return }
            guard lastPacketStatus == 0x00, rebootError else {
                await finishFlashFailure("固件校验未确认：\(error.localizedDescription)", id: id, on: ble)
                return
            }
            ble.log("末包已明确确认，校验连接结束，按盒子正在重启处理：\(error.localizedDescription)")
        }
        finishFlashSuccess(id: id, deviceID: deviceID, userGeneration: userGeneration, on: ble)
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
