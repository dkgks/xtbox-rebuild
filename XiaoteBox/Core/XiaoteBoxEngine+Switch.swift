//
//  XiaoteBoxEngine+Switch.swift
//  Xiaote Box 2.0
//
//  业务层：协议 FLAG 位映射（协议编解码）、逐项识别、写开关串行化与写入后回读
//  拆分自 XiaoteBoxEngine.swift，方法本体逐字未改；仅跨文件可见性 private → internal。
//

import Foundation

extension XiaoteBoxEngine {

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

    // MARK: 开关位映射（协议 FLAG 表）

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

    /// Pure bit operations remain independent of device recognition; AP/EAP enables also clear their opposite bit.
    static func switchTarget(_ flags: UInt8, _ key: String, on desiredOn: Bool) -> UInt8? {
        guard let mask = flagMask(key) else { return nil }
        return switchTarget(flags, mask: mask, on: desiredOn != isInverted(key))
    }

    private static func hasAPConflict(_ flags: UInt8) -> Bool {
        let pair = XTO.flag293 | XTO.flagUSRegions
        return flags & pair == pair
    }

    /// Mutual exclusion is enforced by closing the opposite bit when either side is enabled.
    private static func automaticallyClosedAPOrEAP(from oldFlags: UInt8, to target: UInt8) -> String? {
        let ap = XTO.flag293
        let eap = XTO.flagUSRegions
        if oldFlags & eap != 0, target & eap == 0, target & ap != 0 {
            return "EAP 界面层级注入"
        }
        if oldFlags & ap != 0, target & ap == 0, target & eap != 0 {
            return "AP 自动变道"
        }
        return nil
    }

    /// Setting AP or EAP ON closes the other feature; bulk masks that request both remain invalid.
    static func switchTarget(_ flags: UInt8, mask: UInt8, on: Bool) -> UInt8? {
        guard mask != 0 else { return nil }
        var target = on ? flags | mask : flags & ~mask
        let ap = XTO.flag293
        let eap = XTO.flagUSRegions
        if on {
            let opensAP = mask & ap != 0
            let opensEAP = mask & eap != 0
            guard !(opensAP && opensEAP) else { return nil }
            if opensAP { target &= ~eap }
            if opensEAP { target &= ~ap }
        }
        return hasAPConflict(target) ? nil : target
    }

    /// 全部关闭精确保留 0x08 / 0x10；EAP、召唤及其它位全部清除。
    static func allOffTarget(_ flags: UInt8) -> UInt8 {
        flags & (XTO.flag3FDB38 | XTO.flagHWY)
    }

    private func reportAPConflict() {
        ble?.log("AP 自动变道与 EAP 互斥：本次请求无效（不可同时开启两项；现有冲突时先关闭一项）")
    }

    // MARK: 逐项识别（界面与用户操作入口共用）

    /// 完整 XT40 状态同步后开放五个基础位；EAP/召唤共用用户确认的专属固件入口。
    /// 按待刷文件 ID 是否含 _eap 筛选并不可靠：普通/EAP/泊车版会共用设备版本串，
    /// 且 0x20 同时用于 EAP 与泊车。待刷文件、版本名或位值均不自动确认 V3 功能。
    var recognizedSwitchMask: UInt8 {
        guard ble?.state == .ready, status != nil, channel == .v5 || channel == .covert else { return 0 }
        let basic = XTO.flag293 | XTO.flag3FD | XTO.flagDND | XTO.flag3FDB38 | XTO.flagHWY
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

    var swBusy: Bool { writeRequestID != nil }

    private var canStartSwitchWrite: Bool {
        ble?.state == .ready && status != nil && !isReading && !swBusy
            && pendingSwitch == nil && !allOffBusy && !isFinishingFlash && flashRequestID == nil
            && otaState != .enteringOTA && otaState != .flashing
            && otaState != .verifying && otaState != .rebooting
    }

    /// 用户写入串行执行；成功与否只看随后的设备回读，不把本地意图当作设备状态。
    @discardableResult
    private func applySwitches(_ target: UInt8) async -> SwitchApplyResult {
        guard let ble, ble.state == .ready, status != nil, !swBusy else {
            return .failure("状态未同步或已有开关操作进行中")
        }
        guard !Self.hasAPConflict(target) else {
            reportAPConflict()
            return .failure("AP 与 EAP 不能同时开启；请一次仅开启一项")
        }
        let previousFlags = flags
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
            guard session == connectionID, writeRequestID == id, ble.state == .ready else { return .stale }
            guard await refreshState(switchSession: session) else {
                if session == connectionID {
                    readStage = "写入已发送，但回读未完成；请刷新确认实际状态"
                    ble.log(readStage)
                    return .failure(readStage)
                }
                return .stale
            }
            guard session == connectionID, writeRequestID == id else { return .stale }
            if flags == target {
                let closureNote = Self.automaticallyClosedAPOrEAP(from: previousFlags, to: target)
                    .map { "已自动关闭 \($0)；" } ?? ""
                let message = "\(closureNote)" + String(format: "回读一致，开关状态已确认（flags=0x%02X）", flags)
                ble.log(message)
                return .success(message)
            }
            let message = String(format: "回读不一致：设备为 0x%02X，期望 0x%02X", flags, target)
            ble.log(message)
            return .failure(message)
        } catch {
            guard session == connectionID else { return .stale }
            intentFlags = flags
            readStage = "写开关失败：\(error.localizedDescription)"
            ble.log(readStage)
            return .failure(readStage)
        }
    }

    private func setFeedback(_ feedback: OperationFeedback, for key: String, session: UUID) {
        guard session == connectionID, !Task.isCancelled else { return }
        switchFeedback[key] = feedback
    }

    private func setBulkFeedback(_ feedback: OperationFeedback, session: UUID) {
        guard session == connectionID, !Task.isCancelled else { return }
        bulkSwitchFeedback = feedback
    }

    func toggle(_ id: String) async {
        let session = connectionID
        guard canEditRecognizedSwitches, recognizedSwitchValue(id) != nil else {
            if Self.flagMask(id) != nil {
                setFeedback(.failure("状态未同步，暂时无法操作"), for: id, session: session)
            }
            return
        }
        setFeedback(.working("正在读取并写入开关…"), for: id, session: session)
        let desiredOn = !Self.isSwitchOn(flags, id)
        pendingSwitch = id
        defer {
            if session == connectionID { pendingSwitch = nil }
        }
        // 写入前再查询一次，基于盒子最新 flags 保留其它网站设置的无关位。
        guard await refreshState(switchSession: session), session == connectionID else {
            setFeedback(.failure("读取状态失败，未写入开关"), for: id, session: session)
            return
        }
        guard recognizedSwitchValue(id) != nil else {
            setFeedback(.failure("该开关状态未知，未写入"), for: id, session: session)
            return
        }
        guard let target = Self.switchTarget(flags, id, on: desiredOn) else {
            reportAPConflict()
            setFeedback(.failure("AP 与 EAP 不能同时开启；请一次仅开启一项"), for: id, session: session)
            return
        }
        switch await applySwitches(target) {
        case let .success(message): setFeedback(.success(message), for: id, session: session)
        case let .failure(message): setFeedback(.failure(message), for: id, session: session)
        case .stale: break
        }
    }

    func allOff() async {
        let session = connectionID
        guard canEditRecognizedSwitches else {
            setBulkFeedback(.failure("状态未同步，暂时无法执行批量关闭"), session: session)
            return
        }
        allOffBusy = true
        setBulkFeedback(.working("正在读取并关闭其它功能…"), session: session)
        defer {
            if session == connectionID { allOffBusy = false }
        }
        guard await refreshState(switchSession: session), session == connectionID else {
            setBulkFeedback(.failure("读取状态失败，未执行批量关闭"), session: session)
            return
        }
        switch await applySwitches(Self.allOffTarget(flags)) {
        case let .success(message):
            ble?.log("全部关闭完成（仅保留绿灯续行和高速自动暂停状态）")
            setBulkFeedback(.success(message), session: session)
        case let .failure(message): setBulkFeedback(.failure(message), session: session)
        case .stale: break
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
}
