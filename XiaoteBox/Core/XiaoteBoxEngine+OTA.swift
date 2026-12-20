//
//  XiaoteBoxEngine+OTA.swift
//  Xiaote Box 2.0
//
//  业务层：刷写流程（OTA 状态机、重启等待与刷写后回读）
//  拆分自 XiaoteBoxEngine.swift，方法本体逐字未改；仅跨文件可见性 private → internal。
//

import Foundation

extension XiaoteBoxEngine {

    // MARK: OTA

    private func setOtaState(_ s: XTO.OtaState, _ msg: String) {
        if s == .enteringOTA { confirmedV3FirmwareVersion = nil }
        otaState = s
        if !msg.isEmpty { otaMessage = msg }
        if s == .idle { otaProgress = 0 }
    }

    func cancelRebootWait() {
        rebootWait = nil
        rebootWaitTransportGeneration = nil
        rebootRefreshTask?.cancel()
        rebootRefreshTask = nil
        rebootWatchdog?.cancel()
        rebootWatchdog = nil
    }

    func interruptFlash(_ message: String) {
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
                                userGeneration: UUID, on transport: XiaoteBoxBLE) -> Bool {
        flashRequestID == id && connectionID == session && ble === transport
            && transport.connectionGeneration == generation
            && transport.userDisconnectGeneration == userGeneration
            && transport.state == .ready && !Task.isCancelled
    }

    /// Release OTA ownership before the one optional pure read; its independent token
    /// keeps new flash/switch/ordinary reads interlocked until cleanup actually exits.
    private func finishFlashFailure(_ message: String, id: UUID, on transport: XiaoteBoxBLE,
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

    func waitIsCurrent(_ wait: RebootWait) -> Bool {
        rebootWait?.id == wait.id && ble === wait.transport
            && rebootWaitTransportGeneration == wait.transport.connectionGeneration
            && wait.userDisconnectGeneration == wait.transport.userDisconnectGeneration
            && (wait.transport.state != .ready || wait.transport.connectedDeviceID == wait.deviceID)
            && !Task.isCancelled
    }

    func refreshAfterFlash(_ wait: RebootWait) async {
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
        let complete = await queryState(finishing: id, versionRetries: 3)
        guard waitIsCurrent(wait), finishingRequestID == id,
              connectionID == session, transport.connectionGeneration == generation,
              transport.state == .ready else { return }
        if complete, status != nil {
            logPostFlashVersion(wait)
            confirmRebootRefresh(wait)
        } else {
            clearSwitchSnapshot()
            readStage = "状态未知：自动读取未完成，请重新连接或刷新"
            setOtaState(.recovering, "固件更新完成，状态未同步；请确认盒子正常后重新读取")
            transport.log("⚠️ 固件更新完成，但状态未同步，等待确认后重新读取")
        }
    }

    private func logPostFlashVersion(_ wait: RebootWait) {
        let reported = wait.transport.firmwareVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = wait.expectedVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reported.isEmpty {
            wait.transport.log("⚠️ 刷写后未能读取盒子版本；状态已刷新")
            return
        }
        if expected.isEmpty || expected == "—" {
            wait.transport.log("刷写后盒子版本：\(reported)")
        } else if reported == expected {
            wait.transport.log("刷写后版本确认：\(reported)（与所选固件一致）")
        } else {
            wait.transport.log("⚠️ 刷写后版本为 \(reported)，与所选固件头 \(expected) 不一致（仅提示，不判失败）")
        }
    }

    /// 仅在刷后状态未同步或重连超时后进入 recovering，允许用户确认盒子正常后重新读取。
    @discardableResult
    func recoverAfterOTA() async -> Bool {
        guard otaState == .recovering, !isFinishingFlash, !isReading, !swBusy,
              pendingSwitch == nil, !allOffBusy, let ble else { return false }
        guard ble.state == .ready else {
            otaMessage = "盒子尚未连接，请重新连接后再确认状态"
            return false
        }
        let session = connectionID
        let generation = ble.connectionGeneration
        let complete = await queryState(finishing: nil, versionRetries: 3)
        guard ble === self.ble, session == connectionID,
              generation == ble.connectionGeneration, ble.state == .ready,
              !Task.isCancelled else { return false }
        if complete, status != nil {
            cancelRebootWait()
            otaFailed = false
            setOtaState(.idle, "盒子状态已重新确认")
            ble.log("✅ 刷写后状态已重新确认")
            return true
        }
        otaFailed = true
        setOtaState(.recovering, "状态仍未同步，请检查盒子后重新连接")
        ble.log("⚠️ 重新确认状态失败，请检查盒子后重新连接")
        return false
    }

    func confirmRebootRefresh(_ wait: RebootWait) {
        guard waitIsCurrent(wait), wait.transport.state == .ready,
              wait.transport.connectedDeviceID == wait.deviceID, status != nil else { return }
        cancelRebootWait()
        setOtaState(.idle, "小特盒子已重新连接，状态已刷新")
        wait.transport.log("小特盒子已重新连接，状态已刷新")
    }

    private func finishFlashSuccess(id: UUID, deviceID: UUID?, userGeneration: UUID,
                                    on transport: XiaoteBoxBLE) {
        guard flashRequestID == id, ble === transport,
              transport.userDisconnectGeneration == userGeneration else { return }
        flashRequestID = nil
        flashUserDisconnectGeneration = nil
        expectedRebootGeneration = nil
        lastPacketConfirmed = false
        let expectedVersion = selectedFirmware?.version
        resetSwitchState()
        otaFailed = false
        setOtaState(.idle, "固件更新完成，盒子将自动重启")
        transport.log("✅ 固件更新完成，盒子将自动重启")
        let wait = RebootWait(id: id, transport: transport, deviceID: deviceID,
                              userDisconnectGeneration: userGeneration,
                              expectedVersion: expectedVersion)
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
            self.setOtaState(.recovering, "重连超时，请重新连接")
            transport.log("⚠️ 重连超时，请重新连接；本次刷写已结束，本地占用已释放。")
        }
    }

    func scheduleRebootRefresh(_ wait: RebootWait) {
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
              otaState != .recovering,
              let ble, let fw = selectedFirmware else { return }
        cancelRebootWait()
        // 观察值按「这次刷写」清零，避免上一轮的结果帧读数被当成本轮的。
        otaResultCRC = nil
        otaResultPayloadLength = 0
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
                    if XTOTA.packetAccepted(status) {
                        lastPacketStatus = payload.first
                        lastPacketConfirmed = seq == total && payload.first == 0x00
                        ok = true
                        break
                    }
                    // 未定义状态不再被当成「收下了」。0x02/0x03 沿用原有重试措辞，
                    // 其余值单独报出来，便于真机排查应答错位。
                    if status == 0x02 || status == 0x03 {
                        ble.log(String(format: "包 #%d 被拒（第 %d 次）：status=0x%02X", seq, attempt, status))
                    } else {
                        ble.log(String(format: "包 #%d 应答未定义（第 %d 次）：status=0x%02X，按失败重试",
                                       seq, attempt, status))
                    }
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
            observeResultCRC(tail, on: ble)
            if !XTOTA.resultSucceeded(status) {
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

    /// 观察期：把结果帧里那 4 字节 CRC 解析出来记一笔，**不参与成功判定**。
    ///
    /// `XTOTA.crcFromResult` 早就定义了但从没被调用过。协议文档没说这 4 字节一定存在，
    /// 也没有真机结果帧样本；在这种情况下把它当成功条件，会把「盒子报了成功但没带 CRC」
    /// 误判成失败 —— 刷写是破坏性操作，宁可先只记录。等日志里攒出真机样本（诊断页
    /// 「上次结果帧 CRC」非「未回报」）再决定要不要纳入校验。
    private func observeResultCRC(_ payload: [UInt8], on transport: XiaoteBoxBLE) {
        otaResultPayloadLength = payload.count
        guard let crc = XTOTA.crcFromResult(payload) else {
            otaResultCRC = nil
            transport.log("结果帧 payload 只有 \(payload.count) 字节，未附带 CRC 字段；继续按 status 判定")
            return
        }
        otaResultCRC = crc
        transport.log(String(format: "结果帧附带 CRC 字段：0x%08X（仅记录，不作为成功条件）", crc))
    }
}
