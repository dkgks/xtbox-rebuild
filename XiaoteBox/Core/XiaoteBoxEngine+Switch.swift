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

    private func sendFlags(_ f: UInt8, extFlags: UInt8? = nil) async throws {
        guard let ble else { throw XTBLEError.notReady }
        let frame: [UInt8]
        if channel == .v5 {
            frame = XTSwitch.buildSet(flags: [f], extFlags: extFlags)
        } else {
            guard channel == .covert, let settings = switchSettings else {
                throw XTBLEError.unexpected("未读到盒子基础设置，请刷新后重试；本次未写入开关")
            }
            frame = XTSwitch.buildCovertSave(apTime: [settings.apTime], apNumber: [settings.apNumber],
                                             driversSeat: [settings.driversSeat], flags: [f],
                                             extFlags: extFlags)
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
        allOffTarget(flags, profile: .standard)
    }

    static func allOffTarget(_ flags: UInt8, profile: SwitchProfile) -> UInt8 {
        switch profile {
        case .standard:
            return flags & (XTO.flag3FDB38 | XTO.flagHWY)
        case .localClone:
            // 本地克隆保留绿灯续行 0x08、高速自动暂停 0x10 与转向灯拨杆类型 0x80，并清空扩展字节。
            return flags & 0x98
        case .unknown:
            // 未识别固件类型：只关闭已识别的基础位 0x01/0x02/0x04，保留 0x08/0x10 与未知高级位 0x20/0x40/0x80。
            return flags & 0xF8
        }
    }

    // MARK: 本地克隆（高级）开关映射

    static func localCloneFlagMask(_ key: String) -> UInt8? {
        switch key {
        case "AP_293": return 0x01
        case "TLSSC_3FD": return 0x02
        case "DND": return 0x04
        case "GOG": return 0x08
        case "GOG_GATE": return 0x10
        case "TLSSC_331": return 0x20
        case "TLSSC_331_NR": return 0x40
        case "AB_STALKLESS": return 0x80
        default: return nil
        }
    }

    /// 扩展字节（flags2）的两个已知位。
    static func localCloneExtMask(_ key: String) -> UInt8? {
        switch key {
        case "AUTO_BLINKER": return 0x01
        case "SUMMON_R79": return 0x02
        default: return nil
        }
    }

    /// 本地克隆高级能力：reserved 位报告 `(reserved & 0xA0) == 0x80` 时开放红绿灯防封相关开关。
    static func localCloneSupports331(_ st: XTSwitch.Status) -> Bool {
        st.reserved & 0xA0 == 0x80
    }

    /// 保守的固件类型自动识别：只有标准固件能力位是正向证据。
    /// V3 固件实际报告 reserved=0x00，与旧固件/未知固件无法区分，返回 nil 交给用户手动选择。
    static func detectFirmwareProfile(_ st: XTSwitch.Status) -> SwitchProfile? {
        localCloneSupports331(st) ? .localClone : nil
    }

    /// 基础五项位（两套固件共用）。
    static let basicSwitchMask: UInt8 = 0x1F

    static func isBasicSwitch(_ key: String) -> Bool {
        guard let mask = flagMask(key) else { return false }
        return mask & basicSwitchMask == mask
    }

    /// 未识别固件类型时只改基础项自身位，不碰 0x20/0x40/0x80 等未知高级位。
    static func basicSwitchTarget(_ flags: UInt8, _ key: String, on desiredOn: Bool) -> UInt8? {
        guard let mask = flagMask(key), mask & basicSwitchMask == mask else { return nil }
        let bitOn = desiredOn != isInverted(key)
        return bitOn ? flags | mask : flags & ~mask
    }

    /// 根据当前连接状态与手动选择推导生效的高级功能方案。
    func recomputeSwitchProfile() {
        if let manual = manualSwitchProfile {
            switchProfile = manual
            return
        }
        guard ble?.state == .ready, let st = status,
              channel == .v5 || channel == .covert,
              let detected = Self.detectFirmwareProfile(st) else {
            switchProfile = .unknown
            return
        }
        switchProfile = detected
    }

    /// 本地克隆高级扩展能力：reserved 位报告 `(reserved & 0xA8) == 0x88` 时开放自动打灯/召唤距离/拨杆类型。
    static func localCloneSupportsExt(_ st: XTSwitch.Status) -> Bool {
        st.reserved & 0xA8 == 0x88
    }

    static func localCloneRecognizedFlagMask(_ st: XTSwitch.Status) -> UInt8 {
        var mask: UInt8 = 0x1F
        if localCloneSupports331(st) { mask |= 0x60 }
        if localCloneSupportsExt(st) { mask |= 0x80 }
        return mask
    }

    static func localCloneRequirement(_ key: String) -> String? {
        key == "TLSSC_331_NR" ? "TLSSC_331" : nil
    }

    static func localCloneRequirementTitle(_ key: String) -> String {
        switch key {
        case "TLSSC_331": return "红绿灯防封恢复"
        default: return "主功能开关"
        }
    }

    static func localCloneConfirmation(_ key: String) -> String? {
        switch key {
        case "TLSSC_331":
            return "开启红绿灯防封恢复后，在车辆网关接受配置时可能触发车机黑屏重启。\n请务必确认当前车辆处于【P 档静止】且在封闭场地！\n\n确认开启吗？"
        case "AUTO_BLINKER":
            return "开启自动打灯确认变道后，请全程手扶方向盘并随时准备触碰拨杆取消或接管。\n限封闭场地使用，确认开启吗？"
        case "SUMMON_R79":
            return "开启不限距离召唤后，仍需车辆本身具备召唤功能并全程保持目视监督。\n限封闭场地使用，确认开启吗？"
        default:
            return nil
        }
    }

    static func localCloneIsOn(flags: UInt8, extFlags: UInt8, key: String) -> Bool {
        if let extMask = localCloneExtMask(key) {
            return extFlags & extMask != 0
        }
        guard let mask = localCloneFlagMask(key) else { return false }
        if key == "GOG" { return flags & mask == 0 }
        return flags & mask != 0
    }

    /// 本地克隆的纯目标计算：独立设置对应位，关闭红绿灯防封恢复时连带清除依赖的上电免重启补发。
    static func localCloneTarget(flags: UInt8, extFlags: UInt8, key: String,
                                 on desiredOn: Bool) -> (flags: UInt8, extFlags: UInt8)? {
        if let extMask = localCloneExtMask(key) {
            var ext = extFlags & ~extMask
            if desiredOn { ext |= extMask }
            return (flags, ext)
        }
        guard let mask = localCloneFlagMask(key) else { return nil }
        if desiredOn, let parent = localCloneRequirement(key),
           let parentMask = localCloneFlagMask(parent), flags & parentMask == 0 {
            return nil
        }
        var targetFlags = flags & ~mask
        if key == "GOG" {
            if !desiredOn { targetFlags |= mask }
        } else if desiredOn {
            targetFlags |= mask
        }
        if !desiredOn, key == "TLSSC_331", let childMask = localCloneFlagMask("TLSSC_331_NR") {
            targetFlags &= ~childMask
        }
        return (targetFlags, extFlags)
    }

    private func reportAPConflict() {
        ble?.log("AP 自动变道与 EAP 互斥：本次请求无效（不可同时开启两项；现有冲突时先关闭一项）")
    }

    // MARK: 逐项识别（界面与用户操作入口共用）

    /// 完整 XT40 状态同步后：基础五项始终开放；高级位按生效方案开放。
    /// 未识别方案只开放基础五项；V3 方案开放 EAP/召唤；标准方案按 reserved 能力位开放。
    var recognizedSwitchMask: UInt8 {
        guard ble?.state == .ready, status != nil, channel == .v5 || channel == .covert else { return 0 }
        switch switchProfile {
        case .standard:
            let v3 = XTO.flagUSRegions | XTO.flagR79
            return Self.basicSwitchMask | v3
        case .localClone:
            guard let st = status else { return 0 }
            return Self.localCloneRecognizedFlagMask(st)
        case .unknown:
            return Self.basicSwitchMask
        }
    }

    /// nil 沿用未连接时的未知占位；false 是已识别且确认为关闭，两者不能混用。
    func recognizedSwitchValue(_ key: String) -> Bool? {
        switch switchProfile {
        case .standard:
            guard let mask = Self.flagMask(key), recognizedSwitchMask & mask == mask else { return nil }
            return Self.isSwitchOn(flags, key)
        case .localClone:
            guard localCloneCapability(key) == .supported else { return nil }
            return Self.localCloneIsOn(flags: flags, extFlags: extFlags, key: key)
        case .unknown:
            guard Self.isBasicSwitch(key), let mask = Self.flagMask(key),
                  recognizedSwitchMask & mask == mask else { return nil }
            return Self.isSwitchOn(flags, key)
        }
    }

    /// 本地克隆高级开关依赖状态 reserved 能力位；未读取为 unknown，已读取但未声明为 unsupported。
    func localCloneCapability(_ key: String) -> SwitchCapability {
        guard switchProfile == .localClone else { return .unknown }
        guard ble?.state == .ready, let st = status, channel == .v5 || channel == .covert else {
            return .unknown
        }
        if Self.localCloneExtMask(key) != nil {
            return Self.localCloneSupportsExt(st) ? .supported : .unsupported
        }
        guard let mask = Self.localCloneFlagMask(key) else { return .unknown }
        if mask & 0x1F != 0 { return .supported }
        return Self.localCloneRecognizedFlagMask(st) & mask == mask ? .supported : .unsupported
    }

    var canChangeSwitchProfile: Bool {
        !isReading && writeRequestID == nil && pendingSwitch == nil && !allOffBusy
            && flashRequestID == nil && !isFinishingFlash
            && otaState != .enteringOTA && otaState != .flashing
            && otaState != .verifying && otaState != .rebooting
    }

    /// 手动选择高级功能方案（仅影响高级区，基础五项通用）；清掉反馈与瞬态状态。
    @discardableResult
    func setSwitchProfile(_ profile: SwitchProfile) -> Bool {
        guard profile != .unknown else { return useAutoSwitchProfile() }
        guard canChangeSwitchProfile else { return false }
        let changed = manualSwitchProfile != profile || switchProfile != profile
        manualSwitchProfile = profile
        recomputeSwitchProfile()
        if changed {
            switchFeedback = [:]
            bulkSwitchFeedback = .idle
            if let st = status {
                extFlags = switchProfile == .localClone && Self.localCloneSupportsExt(st)
                    ? st.localCloneExtFlags : 0
            } else {
                extFlags = 0
            }
            intentExtFlags = extFlags
            ble?.log("高级功能方案手动选择为：\(profile.title)")
        }
        return true
    }

    /// 恢复自动识别；reserved 无法识别时回到只显示基础五项。
    @discardableResult
    func useAutoSwitchProfile() -> Bool {
        guard canChangeSwitchProfile else { return false }
        let changed = manualSwitchProfile != nil
        manualSwitchProfile = nil
        recomputeSwitchProfile()
        if changed {
            switchFeedback = [:]
            bulkSwitchFeedback = .idle
            if let st = status {
                extFlags = switchProfile == .localClone && Self.localCloneSupportsExt(st)
                    ? st.localCloneExtFlags : 0
            } else {
                extFlags = 0
            }
            intentExtFlags = extFlags
            ble?.log("高级功能方案恢复自动识别：\(switchProfile.title)")
        }
        return true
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
            && otaState != .verifying && otaState != .rebooting && otaState != .recovering
    }

    /// 用户写入串行执行；成功与否只看随后的设备回读，不把本地意图当作设备状态。
    @discardableResult
    private func applySwitches(_ target: UInt8, targetExtFlags: UInt8? = nil) async -> SwitchApplyResult {
        guard let ble, ble.state == .ready, status != nil, !swBusy else {
            return .failure("状态未同步或已有开关操作进行中")
        }
        if switchProfile == .standard {
            guard !Self.hasAPConflict(target) else {
                reportAPConflict()
                return .failure("AP 与 EAP 不能同时开启；请一次仅开启一项")
            }
        }
        let previousFlags = flags
        let id = UUID()
        let session = connectionID
        writeRequestID = id
        intentFlags = target
        intentExtFlags = targetExtFlags ?? extFlags
        defer {
            if writeRequestID == id {
                writeRequestID = nil
                intentFlags = flags
                intentExtFlags = extFlags
            }
        }
        do {
            try await sendFlags(target, extFlags: targetExtFlags)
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
            let extMatched = targetExtFlags.map { extFlags == $0 } ?? true
            if flags == target && extMatched {
                let closureNote = switchProfile == .standard
                    ? Self.automaticallyClosedAPOrEAP(from: previousFlags, to: target)
                        .map { "已自动关闭 \($0)；" } ?? ""
                    : ""
                let message: String
                if let targetExtFlags {
                    message = closureNote + String(format: "回读一致，开关状态已确认（flags=0x%02X，ext=0x%02X）",
                                                   flags, targetExtFlags)
                } else {
                    message = closureNote + String(format: "回读一致，开关状态已确认（flags=0x%02X）", flags)
                }
                ble.log(message)
                return .success(message)
            }
            let message: String
            if let targetExtFlags {
                message = String(format: "回读不一致：设备为 flags=0x%02X ext=0x%02X，期望 flags=0x%02X ext=0x%02X",
                                 flags, extFlags, target, targetExtFlags)
            } else {
                message = String(format: "回读不一致：设备为 0x%02X，期望 0x%02X", flags, target)
            }
            ble.log(message)
            return .failure(message)
        } catch {
            guard session == connectionID else { return .stale }
            intentFlags = flags
            intentExtFlags = extFlags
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

    func toggle(_ id: String, confirmed: Bool = false) async {
        let session = connectionID
        guard canEditRecognizedSwitches, recognizedSwitchValue(id) != nil else {
            if Self.flagMask(id) != nil || Self.localCloneFlagMask(id) != nil
                || Self.localCloneExtMask(id) != nil {
                setFeedback(.failure("状态未同步，暂时无法操作"), for: id, session: session)
            }
            return
        }
        let desiredOn: Bool
        if switchProfile == .localClone {
            guard let current = recognizedSwitchValue(id) else { return }
            desiredOn = !current
            if desiredOn, Self.localCloneConfirmation(id) != nil, !confirmed {
                setFeedback(.failure("开启前需确认风险提示，未写入开关"), for: id, session: session)
                return
            }
        } else {
            desiredOn = !Self.isSwitchOn(flags, id)
        }
        setFeedback(.working("正在读取并写入开关…"), for: id, session: session)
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
        if switchProfile == .localClone {
            if desiredOn, let parent = Self.localCloneRequirement(id),
               recognizedSwitchValue(parent) != true {
                let title = Self.localCloneRequirementTitle(parent)
                setFeedback(.failure("请先开启上方的「\(title)」"), for: id, session: session)
                return
            }
            guard let target = Self.localCloneTarget(flags: flags, extFlags: extFlags,
                                                     key: id, on: desiredOn) else {
                setFeedback(.failure("该开关当前不可写入"), for: id, session: session)
                return
            }
            let supportsExt = status.map { Self.localCloneSupportsExt($0) } ?? false
            let targetExt: UInt8? = supportsExt ? target.extFlags : nil
            switch await applySwitches(target.flags, targetExtFlags: targetExt) {
            case let .success(message): setFeedback(.success(message), for: id, session: session)
            case let .failure(message): setFeedback(.failure(message), for: id, session: session)
            case .stale: break
            }
            return
        }
        if switchProfile == .unknown {
            guard let target = Self.basicSwitchTarget(flags, id, on: desiredOn) else {
                setFeedback(.failure("当前固件类型未识别，仅基础五项可写入"), for: id, session: session)
                return
            }
            switch await applySwitches(target) {
            case let .success(message): setFeedback(.success(message), for: id, session: session)
            case let .failure(message): setFeedback(.failure(message), for: id, session: session)
            case .stale: break
            }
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
        let target = Self.allOffTarget(flags, profile: switchProfile)
        let supportsExt = switchProfile == .localClone
            && (status.map { Self.localCloneSupportsExt($0) } ?? false)
        let targetExt: UInt8? = supportsExt ? 0 : nil
        switch await applySwitches(target, targetExtFlags: targetExt) {
        case let .success(message):
            switch switchProfile {
            case .localClone:
                ble?.log("全部关闭完成（仅保留绿灯续行、高速自动暂停与转向灯拨杆类型）")
            case .standard:
                ble?.log("全部关闭完成（仅保留绿灯续行和高速自动暂停状态）")
            case .unknown:
                ble?.log("全部关闭完成（仅关闭已识别的基础开关，未识别的高级位保持原状态）")
            }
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
