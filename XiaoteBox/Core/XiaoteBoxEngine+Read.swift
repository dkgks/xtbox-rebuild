//
//  XiaoteBoxEngine+Read.swift
//  Xiaote Box 2.0
//
//  业务层：读状态与回读核对（状态机）
//  拆分自 XiaoteBoxEngine.swift，方法本体逐字未改；仅跨文件可见性 private → internal。
//

import Foundation

extension XiaoteBoxEngine {

    // MARK: 读状态

    func resetSwitchState() {
        connectionID = UUID()
        readRequestID = nil
        isReading = false
        writeRequestID = nil
        pendingSwitch = nil
        allOffBusy = false
        finishingRequestID = nil
        isFinishingFlash = false
        switchFeedback = [:]
        stateFeedback = .idle
        bulkSwitchFeedback = .idle
        dialFirmwareVersion = ""
        dialFirmwareMessage = ""
        dialReadID = nil
        isReadingDialVersion = false
        clearSwitchSnapshot()
    }

    func clearSwitchSnapshot() {
        r79Unlocked = false
        isR3b = false
        isVr4 = false
        status = nil
        flags = 0
        intentFlags = 0
        extFlags = 0
        intentExtFlags = 0
        support = .unknown
        channel = .none
        switchSettings = nil
        // 手动选择的高级功能方案跨重连保留；自动模式在状态清空后回到未识别。
        recomputeSwitchProfile()
        readStage = "等待连接后读取开关状态"
        ble?.covertConfirmed = false
    }

    private func readIsCurrent(_ id: UUID, on transport: XiaoteBoxBLE) -> Bool {
        readRequestID == id && ble === transport && transport.state == .ready
            && readTransportGeneration == transport.connectionGeneration && !Task.isCancelled
    }

    /// 跨文件共用的连接时效性判断：会话、传输对象、连接代次与就绪状态都必须仍匹配。
    func isCurrentConnection(session: UUID, generation: UUID, on transport: XiaoteBoxBLE) -> Bool {
        connectionID == session && ble === transport && transport.connectionGeneration == generation
            && transport.state == .ready && !Task.isCancelled
    }

    /// 只查询盒子的实际状态；连接、刷新与写入后回读均不发送设置探针。
    @discardableResult
    func readState() async -> Bool {
        let session = connectionID
        guard let transport = ble else {
            stateFeedback = .failure("未连接盒子，无法读取状态")
            return false
        }
        let generation = transport.connectionGeneration
        guard transport.state == .ready else {
            stateFeedback = .failure("盒子尚未连接，无法读取状态")
            return false
        }
        stateFeedback = .working("正在读取盒子状态…")
        let complete = await refreshState(switchSession: nil)
        guard isCurrentConnection(session: session, generation: generation, on: transport) else {
            return complete
        }
        if complete {
            stateFeedback = .success("盒子状态已刷新")
        } else {
            let detail = readStage == "读取完成" ? "读取未完成，请重试" : readStage
            stateFeedback = .failure(detail)
        }
        return complete
    }

    /// Only the switch operation that owns this connection may run its pre/post-save read.
    func refreshState(switchSession: UUID?) async -> Bool {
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

    func queryState(finishing owner: UUID?, versionRetries: Int = 1) async -> Bool {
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
        recomputeSwitchProfile()
        r79Unlocked = false
        extFlags = 0
        intentExtFlags = 0
        switchSettings = nil
        defer {
            if readRequestID == id {
                isReading = false
                readRequestID = nil
            }
        }

        readStage = "正在校验固件版本"
        let versionAttempts = max(1, versionRetries)
        var versionText: String?
        for attempt in 1...versionAttempts {
            guard readIsCurrent(id, on: ble) else { return false }
            do {
                let payload = try await ble.request(frame: XTOTA.versionFrame(type: [0]),
                                                    expect: [(0x72, 0x01), (0x72, 0x00)],
                                                    timeoutMs: 1500)
                guard readIsCurrent(id, on: ble) else { return false }
                let text = String(bytes: payload.filter { (0x20...0x7E).contains($0) }, encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty {
                    versionText = text
                    break
                }
            } catch {
                guard readIsCurrent(id, on: ble) else { return false }
                if versionAttempts > 1 {
                    if attempt < versionAttempts {
                        ble.log("固件版本查询第 \(attempt) 次失败：\(error.localizedDescription)")
                    } else {
                        ble.log("固件版本查询失败：\(error.localizedDescription)")
                    }
                }
            }
            if attempt < versionAttempts {
                do { try await flashSleep(400_000_000) } catch { return false }
                guard readIsCurrent(id, on: ble) else { return false }
            }
        }
        if let versionText {
            guard readIsCurrent(id, on: ble) else { return false }
            ble.updateFirmwareVersion(versionText)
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
        recomputeSwitchProfile()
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

    private func readSwitchPages(channel ch: Channel, id: UUID, on ble: XiaoteBoxBLE) async -> Bool {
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
        recomputeSwitchProfile()
        extFlags = switchProfile == .localClone && Self.localCloneSupportsExt(st)
            ? st.localCloneExtFlags : 0
        intentExtFlags = extFlags
    }
}
