// Compiles the production Core, Catalog and Engine with a deterministic BLE peer.
// Run from GitHub Actions; this is not part of the iOS application target.
import Foundation
import Combine

enum XTConnState: Equatable { case idle, ready }
enum XTBLEError: LocalizedError {
    case notReady, timeout, disconnected, unexpected(String)
    var errorDescription: String? {
        switch self {
        case .notReady: return "not ready"
        case .timeout: return "timeout"
        case .disconnected: return "disconnected"
        case let .unexpected(text): return text
        }
    }
}

@MainActor
final class XTBoxBLE: ObservableObject {
    @Published var state: XTConnState = .idle
    @Published var dangerBlockedCount = 0
    var firmwareVersion = ""
    var covertConfirmed = false
    var deviceFlags: UInt8 = 0x77
    var diagPatched = true
    var rsv: UInt8 = 0
    var pageCount = 4
    var bigEndian = false
    var covertAvailable = true
    var standardAvailable = true
    var failReads = false
    var failSettings = false
    var failWrites = false
    var ignoreWrites = false
    var loseWriteAck = false
    var corruptPage: Int?
    var holdNextPageOne = false
    var heldReply: (CheckedContinuation<[UInt8], Never>, [UInt8])?
    var failOTAInfo = false
    var infoStatus: UInt8 = 0x01
    var packetStatus: UInt8? = 0x00
    var resultStatus: UInt8 = 0x00
    var failOTAResult = false
    var resultError: XTBLEError?
    var failOTAPacket: Int?
    var otaPackets: [Int] = []
    var holdNextOTAInfo = false
    var heldOTAInfo: CheckedContinuation<Void, Never>?
    var otaEntryRequests = 0
    var holdNextSave = false
    var heldSaveReply: (CheckedContinuation<[UInt8], Never>, [UInt8])?
    var requests: [[UInt8]] = []
    var writes: [UInt8] = []
    var logs: [String] = []
    let apTime: UInt8 = 5
    let apNumber: UInt8 = 9
    let driversSeat: UInt8 = 2

    func log(_ text: String) { logs.append(text) }
    func updateFirmwareVersion(_ text: String) { firmwareVersion = text }
    func wantReconnectAfterOTA() {}

    private func page(_ index: Int) -> [UInt8] {
        var image = [UInt8](repeating: 0, count: max(4, pageCount) * 12)
        image.replaceSubrange(0..<4, with: bigEndian ? [0x58,0x54,0x34,0x30] : [0x30,0x34,0x54,0x58])
        image[4] = deviceFlags
        image[5] = diagPatched ? 0x08 : 0
        image[6] = 0x02
        var payload: [UInt8] = [0x58,0x54,UInt8(index),UInt8(pageCount),0x03,rsv]
        payload += image[(index * 12)..<((index + 1) * 12)]
        if corruptPage == index { payload[2] = UInt8((index + 1) % pageCount) }
        return payload
    }

    func request(frame: [UInt8], expect: [(UInt8, UInt8)], timeoutMs: Int = 3000) async throws -> [UInt8] {
        guard state == .ready else { throw XTBLEError.notReady }
        guard let info = XTFrame.inspect(frame), frame.last == info.checksum else {
            throw XTBLEError.unexpected("bad TX frame")
        }
        requests.append(frame)
        let payload = info.gateBytes
        if info.cmd == 0x82, info.sub == 0x00 {
            throw XTBLEError.unexpected("A read must never send a setting probe")
        }
        if info.cmd == 0x72, info.sub == 0x00 {
            // Only the version query may use 0x72/0x00. A real box answers the OTA
            // entrance attempt with the version reply (0x72/0x01), so the engine must
            // never wait for a 0x72/0x00 OTA acknowledgement.
            guard expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x01 }) else {
                throw XTBLEError.unexpected("OTA entrance must not wait for a version frame")
            }
            return [0x01] + Array("MCU_V0.1.R4_test".utf8)
        }
        if info.cmd == 0x72, info.sub == 0x02 {
            guard expect.count == 2,
                  expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x04 }),
                  expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x01 }) else {
                throw XTBLEError.unexpected("wrong OTA info reply key")
            }
            otaEntryRequests += 1
            if holdNextOTAInfo {
                holdNextOTAInfo = false
                await withCheckedContinuation { heldOTAInfo = $0 }
            }
            if failOTAInfo { throw XTBLEError.timeout }
            return [infoStatus]
        }
        if info.cmd == 0x72, info.sub == 0x03 {
            guard payload.count >= 5, expect.count == 1,
                  expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x04 }) else {
                throw XTBLEError.unexpected("invalid OTA data packet")
            }
            let sequence = Int(payload[3]) << 8 | Int(payload[4])
            guard sequence >= 1 else { throw XTBLEError.unexpected("OTA packets are numbered from 1") }
            otaPackets.append(sequence)
            if sequence == failOTAPacket { throw XTBLEError.timeout }
            return packetStatus.map { [$0] } ?? []
        }
        if info.cmd == 0x72, info.sub == 0x04 {
            guard expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x04 }) else {
                throw XTBLEError.unexpected("wrong OTA result reply key")
            }
            if let resultError { throw resultError }
            if failOTAResult { throw XTBLEError.timeout }
            return [resultStatus]
        }
        if info.cmd == 0x90, info.sub == 0x01 {
            if failSettings { throw XTBLEError.timeout }
            return [0,0,0xFF,0xFF,apTime,apNumber,0xA0,driversSeat << 6]
        }
        let covertQuery = info.cmd == 0x90 && info.sub == 0 && payload.count == 6 && payload[5] & 0x30 == 0x30
        let standardQuery = info.cmd == 0x82 && info.sub == 2
        if covertQuery || standardQuery {
            if failReads || (covertQuery && !covertAvailable) || (standardQuery && !standardAvailable) {
                throw XTBLEError.timeout
            }
            guard expect.contains(where: { $0.0 == 0x90 && $0.1 == 0 }) else {
                throw XTBLEError.unexpected("standard and covert pages may both reply as 144/0")
            }
            if covertQuery, !failSettings {
                guard payload[2] == apTime, payload[3] == apNumber, (payload[5] >> 6) == driversSeat else {
                    throw XTBLEError.unexpected("query did not preserve settings")
                }
            }
            let index = covertQuery ? Int(payload[5] & 0x03) : Int(payload[0])
            let reply = page(index)
            if holdNextPageOne && index == 1 {
                holdNextPageOne = false
                return await withCheckedContinuation { heldReply = ($0, reply) }
            }
            return reply
        }
        let covertSave = info.cmd == 0x90 && info.sub == 0 && payload.count == 6 && payload[5] & 0x30 == 0x20
        let standardSave = info.cmd == 0x82 && info.sub == 1
        if covertSave || standardSave {
            if failWrites { throw XTBLEError.unexpected("simulated write failure") }
            if covertSave {
                guard payload[2] == apTime, payload[3] == apNumber, (payload[5] >> 6) == driversSeat else {
                    throw XTBLEError.unexpected("save did not preserve settings")
                }
            }
            let flags: UInt8 = covertSave ? ((payload[4] & 0x0F) << 4) | (payload[5] & 0x0F) : payload[0]
            writes.append(flags)
            if !ignoreWrites { deviceFlags = flags }
            if loseWriteAck { throw XTBLEError.timeout }
            let reply: [UInt8] = [0x00, flags]
            if holdNextSave {
                holdNextSave = false
                return await withCheckedContinuation { heldSaveReply = ($0, reply) }
            }
            return reply
        }
        throw XTBLEError.unexpected("unexpected request")
    }
}

@main
@MainActor
struct SwitchSyncRegression {
    static var assertions = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        assertions += 1
        if !condition() { throw XTBLEError.unexpected(message) }
    }
    static func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        throw XTBLEError.unexpected("async state did not settle")
    }
    static func connected(_ configure: (XTBoxBLE) -> Void = { _ in }) async throws -> (XTBoxBLE, XTBoxEngine) {
        let ble = XTBoxBLE()
        configure(ble)
        let engine = XTBoxEngine(ble: ble)
        ble.state = .ready
        try await settle { engine.status != nil && !engine.isReading }
        return (ble, engine)
    }
    static var recoveryAssertions = 0
    static var recoveryCases: [String] = []

    static func recoveryCheck(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        recoveryAssertions += 1
        if !condition() { throw XTBLEError.unexpected("write-channel recovery: " + message) }
    }

    static func minimumFirmware() -> XTBoxEngine.Firmware {
        // Smallest complete header (0x26A bytes), legal length/vector fields and
        // MD5[8:24] after zeroing 0x25A..<0x26A, matching the production format.
        var bytes = [UInt8](repeating: 0, count: 0x26A)
        bytes.replaceSubrange(0..<8, with: [0x00,0x10,0x00,0x20,0x01,0x02,0x00,0x08])
        bytes[0x258] = UInt8(bytes.count & 0xFF)
        bytes[0x259] = UInt8(bytes.count >> 8)
        bytes.replaceSubrange(0x25A..<0x26A, with: Array("B0C2A8B1F45687FF".utf8))
        return XTBoxEngine.Firmware(id: "recovery_fixture", label: "Recovery fixture",
                                    note: "", group: "Tests", url: nil, data: bytes)
    }

    static func recovering(_ partialProgress: Bool = false) async throws -> (XTBoxBLE, XTBoxEngine) {
        let (ble, engine) = try await connected()
        engine.selectedFirmware = minimumFirmware()
        engine.flashRetries = 1
        ble.failOTAInfo = !partialProgress
        ble.failOTAPacket = partialProgress ? 2 : nil
        await engine.flash()
        try recoveryCheck(engine.otaState == .recovering, "real flash failure did not enter recovering")
        try recoveryCheck(ble.otaEntryRequests == 1, "fixture did not execute the real OTA info handshake")
        if partialProgress {
            try recoveryCheck(engine.otaProgress > 0, "partial OTA fixture never advanced progress")
        }
        return (ble, engine)
    }

    static func resumePage(_ ble: XTBoxBLE) throws {
        guard let (continuation, payload) = ble.heldReply else {
            throw XTBLEError.unexpected("expected a suspended state-page response")
        }
        ble.heldReply = nil
        continuation.resume(returning: payload)
    }

    static func unlockSuccessCount(_ ble: XTBoxBLE) -> Int {
        ble.logs.filter { $0.contains("🔓 已解除写通道锁定") }.count
    }

    static func pureRecoveryQueries(_ ble: XTBoxBLE, since start: Int, entrances: Int) throws {
        try recoveryCheck(ble.otaEntryRequests == entrances, "recovery started a firmware transfer")
        try recoveryCheck(ble.writes.isEmpty, "recovery sent a switch setting")
        for frame in ble.requests.dropFirst(start) {
            guard let parsed = XTFrame.inspect(frame) else {
                throw XTBLEError.unexpected("recovery emitted an invalid frame")
            }
            let payload = parsed.gateBytes
            let version = parsed.cmd == 0x72 && parsed.sub == 0x00
            let settings = parsed.cmd == 0x90 && parsed.sub == 0x01
            let standard = parsed.cmd == 0x82 && parsed.sub == 0x02
            let covert = parsed.cmd == 0x90 && parsed.sub == 0x00
                && payload.count == 6 && payload[5] & 0x30 == 0x30
            try recoveryCheck(version || settings || standard || covert,
                              "recovery sent a setting, authorization or other non-query frame")
        }
    }

    static func writeChannelRecovery() async throws {
        // Idle and missing-transport calls must not produce a false unlock result.
        do {
            let (ble, engine) = try await connected()
            let before = ble.requests.count
            let confirmed = engine.r79Unlocked
            try recoveryCheck(!engine.canRecoverWriteChannel, "idle exposes recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && engine.otaState == .idle, "idle recovery reported success")
            try recoveryCheck(ble.requests.count == before && unlockSuccessCount(ble) == 0,
                              "idle recovery touched transport or logged success")
            try recoveryCheck(engine.r79Unlocked == confirmed, "idle recovery manufactured confirmation")
            recoveryCases.append("idle")
        }
        do {
            let engine = XTBoxEngine()
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && !engine.canRecoverWriteChannel, "no-BLE idle recovery succeeded")
            try recoveryCheck(!engine.r79Unlocked && engine.status == nil, "no-BLE recovery invented state")
            recoveryCases.append("no_ble")
        }
        do {
            let (ble, engine) = try await recovering()
            ble.state = .idle
            let before = ble.requests.count
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && !engine.canRecoverWriteChannel, "offline recovery succeeded")
            try recoveryCheck(engine.otaState == .recovering && engine.status == nil,
                              "offline recovery cleared the error or preserved a confirmed snapshot")
            try recoveryCheck(ble.requests.count == before && unlockSuccessCount(ble) == 0,
                              "offline recovery sent requests or logged success")
            engine.ble = nil
            let detached = await engine.unlockWriteChannel()
            try recoveryCheck(!detached && !engine.isRecoveringWriteChannel,
                              "detached transport recovery reported success or stayed busy")
            recoveryCases.append("offline_and_detached")
        }

        // Enter all busy paths through production operations, never private setters.
        do {
            let (ble, engine) = try await recovering()
            ble.holdNextPageOne = true
            let read = Task { await engine.readState() }
            try await settle { ble.heldReply != nil }
            let before = ble.requests.count
            try recoveryCheck(engine.isReading && !engine.canRecoverWriteChannel, "read did not interlock recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && ble.requests.count == before, "read-busy recovery started extra work")
            try resumePage(ble)
            let readResult = await read.value
            try recoveryCheck(readResult && engine.otaState == .recovering, "ordinary read incorrectly completed recovery")
            try recoveryCheck(unlockSuccessCount(ble) == 0, "read-busy path logged unlock success")
            recoveryCases.append("read_busy")
        }
        do {
            let (ble, engine) = try await recovering()
            let populated = await engine.readState()
            try recoveryCheck(populated, "switch-busy fixture has no confirmed device state")
            ble.holdNextSave = true
            let write = Task { await engine.toggle("AP_293") }
            try await settle { ble.heldSaveReply != nil }
            let before = ble.requests.count
            try recoveryCheck(engine.pendingSwitch != nil && !engine.canRecoverWriteChannel,
                              "switch write did not interlock recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && ble.requests.count == before, "switch-busy recovery started extra work")
            guard let (continuation, payload) = ble.heldSaveReply else {
                throw XTBLEError.unexpected("expected a suspended switch-save response")
            }
            ble.heldSaveReply = nil
            continuation.resume(returning: payload)
            await write.value
            try recoveryCheck(engine.otaState == .recovering && unlockSuccessCount(ble) == 0,
                              "switch-busy path cleared recovery or logged success")
            recoveryCases.append("switch_busy")
        }
        do {
            let (ble, engine) = try await recovering()
            let populated = await engine.readState()
            try recoveryCheck(populated, "allOff fixture has no confirmed device state")
            ble.holdNextPageOne = true
            let allOff = Task { await engine.allOff() }
            try await settle { ble.heldReply != nil }
            let before = ble.requests.count
            try recoveryCheck(engine.allOffBusy && !engine.canRecoverWriteChannel,
                              "allOff did not interlock recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && ble.requests.count == before, "allOff-busy recovery started extra work")
            try resumePage(ble)
            await allOff.value
            try recoveryCheck(engine.otaState == .recovering && unlockSuccessCount(ble) == 0,
                              "allOff-busy path cleared recovery or logged success")
            recoveryCases.append("all_off_busy")
        }
        do {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            engine.flashRetries = 1
            ble.failOTAInfo = true
            ble.holdNextOTAInfo = true
            let flash = Task { await engine.flash() }
            try await settle { ble.heldOTAInfo != nil }
            let before = ble.requests.count
            try recoveryCheck(engine.otaState == .enteringOTA && !engine.canRecoverWriteChannel,
                              "active OTA exposed recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && ble.requests.count == before && engine.otaState == .enteringOTA,
                              "active OTA recovery changed state or sent requests")
            guard let continuation = ble.heldOTAInfo else {
                throw XTBLEError.unexpected("expected a suspended OTA info handshake")
            }
            ble.heldOTAInfo = nil
            continuation.resume()
            await flash.value
            try recoveryCheck(engine.otaState == .recovering && unlockSuccessCount(ble) == 0,
                              "OTA fixture did not fail through the production path")
            recoveryCases.append("active_ota")
        }

        for patched in [false, true] {
            let (ble, engine) = try await recovering()
            let expected: UInt8 = patched ? 0x4A : 0x21
            ble.deviceFlags = expected
            ble.diagPatched = patched
            let before = ble.requests.count
            let entrances = ble.otaEntryRequests
            try recoveryCheck(engine.canRecoverWriteChannel, "ready recovering state did not expose recovery")
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(result && engine.otaState == .idle && !engine.isRecoveringWriteChannel,
                              "complete real read did not finish recovery")
            try recoveryCheck(engine.status?.flags == expected && engine.flags == expected
                              && engine.intentFlags == expected, "recovery reused stale switch flags")
            try recoveryCheck(engine.status?.diagPatched == patched && engine.r79Unlocked == patched,
                              "recovery diagnostic confirmation differs from the device")
            try recoveryCheck(engine.otaProgress == 0 && !engine.canRecoverWriteChannel,
                              "successful recovery left progress or remained recoverable")
            try recoveryCheck(unlockSuccessCount(ble) == 1, "successful recovery did not log exactly once")
            try pureRecoveryQueries(ble, since: before, entrances: entrances)
            recoveryCases.append(patched ? "success_diag_true" : "success_diag_false")
        }
        do {
            let (ble, engine) = try await recovering()
            ble.failReads = true
            let before = ble.requests.count
            let entrances = ble.otaEntryRequests
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && engine.otaState == .recovering && !engine.isRecoveringWriteChannel,
                              "failed recovery became idle or stayed permanently busy")
            try recoveryCheck(engine.status == nil && !engine.r79Unlocked,
                              "failed recovery retained stale device confirmation")
            try recoveryCheck(engine.otaMessage.contains("重新连接") || engine.otaMessage.contains("重连"),
                              "failed recovery did not explain reconnection")
            try recoveryCheck(unlockSuccessCount(ble) == 0 && engine.canRecoverWriteChannel,
                              "failed recovery logged success or prevented retry")
            ble.failReads = false
            ble.deviceFlags = 0x62
            ble.diagPatched = false
            let retried = await engine.unlockWriteChannel()
            try recoveryCheck(retried && engine.otaState == .idle && engine.status?.flags == 0x62,
                              "recovery retry did not read the current device state")
            try recoveryCheck(!engine.r79Unlocked && unlockSuccessCount(ble) == 1,
                              "recovery retry invented a diagnostic patch or duplicated success")
            try pureRecoveryQueries(ble, since: before, entrances: entrances)
            recoveryCases.append("read_failure_and_retry")
        }
        do {
            let (ble, engine) = try await recovering()
            ble.corruptPage = 1
            let before = ble.requests.count
            let result = await engine.unlockWriteChannel()
            try recoveryCheck(!result && engine.otaState == .recovering && engine.status == nil,
                              "malformed state pages falsely completed recovery")
            try recoveryCheck(!engine.r79Unlocked && !engine.isRecoveringWriteChannel
                              && unlockSuccessCount(ble) == 0, "malformed pages preserved confirmation or success")
            try pureRecoveryQueries(ble, since: before, entrances: 1)
            recoveryCases.append("malformed_pages")
        }

        // A real partially completed OTA proves progress and old confirmations are
        // cleared before the asynchronous recovery read completes.
        do {
            let (ble, engine) = try await recovering(true)
            ble.deviceFlags = 0x25
            ble.diagPatched = false
            ble.holdNextPageOne = true
            let before = ble.requests.count
            let task = Task { await engine.unlockWriteChannel() }
            try await settle { ble.heldReply != nil }
            try recoveryCheck(engine.isRecoveringWriteChannel && engine.isReading
                              && engine.otaState == .recovering && !engine.canRecoverWriteChannel,
                              "in-flight recovery became idle or exposed another recovery")
            try recoveryCheck(engine.status == nil && !engine.r79Unlocked && engine.otaProgress == 0,
                              "in-flight recovery retained stale confirmation or progress")
            try recoveryCheck(!engine.otaMessage.isEmpty && unlockSuccessCount(ble) == 0,
                              "in-flight recovery has no progress message or logged success early")
            let heldRequestCount = ble.requests.count
            let repeated = await engine.unlockWriteChannel()
            await engine.toggle("AP_293")
            await engine.allOff()
            await engine.setR79Flag(0x40, on: true)
            await engine.flash()
            try recoveryCheck(!repeated && ble.requests.count == heldRequestCount
                              && ble.otaEntryRequests == 1 && ble.writes.isEmpty,
                              "in-flight recovery allowed duplicate recovery, switch or firmware writes")
            try resumePage(ble)
            let result = await task.value
            try recoveryCheck(result && engine.otaState == .idle && engine.status?.flags == 0x25,
                              "held recovery failed to apply the complete current snapshot")
            try recoveryCheck(!engine.r79Unlocked && unlockSuccessCount(ble) == 1,
                              "held recovery invented diagnostic authorization or success")
            try pureRecoveryQueries(ble, since: before, entrances: 1)
            recoveryCases.append("inflight_interlocks_and_progress")
        }

        // Keep an old connection's suspended response alive while a new recovery
        // is running. Neither its read continuation nor its recovery defer may
        // mutate the new operation's status, busy flag or success log.
        do {
            let (ble, engine) = try await recovering()
            ble.holdNextPageOne = true
            let before = ble.requests.count
            let oldRecovery = Task { await engine.unlockWriteChannel() }
            try await settle { ble.heldReply != nil }
            guard let (oldContinuation, oldPayload) = ble.heldReply else {
                throw XTBLEError.unexpected("expected an old-session recovery response")
            }
            ble.heldReply = nil
            ble.state = .idle
            try recoveryCheck(engine.status == nil && !engine.r79Unlocked,
                              "disconnect kept old recovery state confirmed")
            ble.deviceFlags = 0x52
            ble.diagPatched = false
            ble.state = .ready
            try await settle { engine.status?.flags == 0x52 && !engine.isReading }
            try recoveryCheck(engine.otaState == .recovering && engine.canRecoverWriteChannel,
                              "new connection inherited a stale recovery lock or false completion")
            ble.holdNextPageOne = true
            let newRecovery = Task { await engine.unlockWriteChannel() }
            try await settle { ble.heldReply != nil }
            oldContinuation.resume(returning: oldPayload)
            let staleResult = await oldRecovery.value
            try recoveryCheck(!staleResult && engine.isRecoveringWriteChannel
                              && engine.isReading && engine.otaState == .recovering,
                              "old recovery completed or released the new recovery's lock")
            try recoveryCheck(engine.status == nil && !engine.r79Unlocked && unlockSuccessCount(ble) == 0,
                              "old recovery reply confirmed stale state or logged success")
            try resumePage(ble)
            let currentResult = await newRecovery.value
            try recoveryCheck(currentResult && engine.otaState == .idle && !engine.isRecoveringWriteChannel,
                              "new recovery was disrupted by the old continuation")
            try recoveryCheck(engine.status?.flags == 0x52 && engine.flags == 0x52
                              && !engine.r79Unlocked && unlockSuccessCount(ble) == 1,
                              "new recovery did not exclusively confirm the new device state")
            try pureRecoveryQueries(ble, since: before, entrances: 1)
            recoveryCases.append("stale_connection_and_new_recovery")
        }

        // OTA response keys are independently pinned to the original IPA and mirror:
        // info TX72/02 -> RX72/04 or72/01; data TX72/03 -> RX72/04.
        let otaCaseStart = recoveryCases.count
        try recoveryCheck(XTO.maxFirmwareBytes == 0xFFFF00, "16-bit packet-count limit differs")
        do {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            engine.flashRetries = 3
            ble.infoStatus = 0x00
            let start = ble.requests.count
            await engine.flash()
            try recoveryCheck(engine.otaState == .recovering, "rejected entrance did not fail")
            try recoveryCheck(ble.otaEntryRequests == 3, "entrance rejection did not retry every attempt")
            try recoveryCheck(ble.otaPackets.isEmpty, "rejected entrance still streamed packets")
            try recoveryCheck(engine.otaMessage.contains("未进入升级模式"), "rejected entrance has no reason")
            try recoveryCheck(ble.requests.dropFirst(start).allSatisfy { $0[2] != 0x72 || $0[3] == 0x02 },
                              "rejected entrance sent a non-info OTA frame")
            recoveryCases.append("entry_status_rejected")
        }
        do {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            ble.resultStatus = 0x02
            await engine.flash()
            try recoveryCheck(ble.otaPackets == [1, 2, 3], "packets must be numbered 1...totalNumber")
            try recoveryCheck(engine.otaState == .recovering, "reported upgrade failure was accepted")
            try recoveryCheck(!ble.logs.contains { $0.contains("✅ 固件更新完成") }, "failure logged success")
            try recoveryCheck(ble.logs.contains { $0.contains("❌ 更新失败") }, "failure was not logged")
            recoveryCases.append("result_status_failure")
        }
        do {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            ble.failOTAResult = true
            await engine.flash()
            try recoveryCheck(engine.otaState == .rebooting, "missing result after last packet is not a reboot")
            try recoveryCheck(engine.otaProgress == 1, "complete transfer did not report full progress")
            try recoveryCheck(ble.logs.contains { $0.contains("✅ 固件更新完成") }, "reboot path logged no success")
            try recoveryCheck(!engine.canRecoverWriteChannel, "reboot exposed write-channel recovery")
            recoveryCases.append("result_timeout_reboot")
        }
        do {
            let (ble, engine) = try await connected()
            let bytes = minimumFirmware().data
            engine.selectedFirmware = minimumFirmware()
            let start = ble.requests.count
            await engine.flash()
            try recoveryCheck(ble.otaPackets == [1, 2, 3], "happy path packet order differs")
            var lengths: [Int] = []
            var seqs: [Int] = []
            for frame in ble.requests where frame[2] == 0x72 && frame[3] == 0x03 {
                guard let inspected = XTFrame.inspect(frame) else {
                    throw XTBLEError.unexpected("packet frame failed to parse")
                }
                let payload = inspected.gateBytes
                lengths.append(Int(payload[1]) << 8 | Int(payload[2]))
                seqs.append(Int(payload[3]) << 8 | Int(payload[4]))
            }
            try recoveryCheck(seqs == [1, 2, 3], "data frame sequence header differs from the fixture")
            try recoveryCheck(lengths == [256, 256, bytes.count - 512], "data frame chunk lengths differ")
            try recoveryCheck(engine.otaState == .rebooting && engine.otaProgress == 1, "happy path did not finish")
            try recoveryCheck(ble.requests.dropFirst(start).first { $0[2] == 0x72 }?[3] == 0x02,
                              "first OTA frame must be the info frame, not a version probe")
            recoveryCases.append("happy_path_packet_walk")
        }
        for status: UInt8 in [0x02, 0x03] {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            engine.flashRetries = 2
            ble.packetStatus = status
            await engine.flash()
            try recoveryCheck(engine.otaState == .recovering && engine.otaProgress == 0,
                              "rejected data packet advanced or completed")
            try recoveryCheck(ble.otaPackets == [1, 1], "rejected data packet did not retry the same sequence")
            try recoveryCheck(!ble.requests.contains { $0[2] == 0x72 && $0[3] == 0x04 },
                              "rejected data packet still requested final verification")
            recoveryCases.append("packet_rejected_\(status)")
        }
        let resultScenarios: [(String, UInt8?, XTBLEError, Bool)] = [
            ("timeout_nonzero_ack", 0x01, .timeout, false),
            ("timeout_empty_ack", nil, .timeout, false),
            ("unexpected_result_error", 0x00, .unexpected("malformed result"), false),
            ("disconnect_after_ack", 0x00, .disconnected, true),
            ("not_ready_after_ack", 0x00, .notReady, true)
        ]
        for (name, status, error, reboot) in resultScenarios {
            let (ble, engine) = try await connected()
            engine.selectedFirmware = minimumFirmware()
            ble.packetStatus = status
            ble.resultError = error
            await engine.flash()
            try recoveryCheck(ble.otaPackets == [1, 2, 3], "result fixture never reached the final packet")
            try recoveryCheck(engine.otaState == (reboot ? .rebooting : .recovering),
                              "result error fallback accepted an unconfirmed transfer or rejected a confirmed reboot")
            try recoveryCheck(ble.logs.contains { $0.contains("✅ 固件更新完成") } == reboot,
                              "result fallback success log differs from confirmed outcome")
            recoveryCases.append(name)
        }
        let otaCases = Array(recoveryCases.dropFirst(otaCaseStart))
        print("OTA_REGRESSION_OK cases=\(otaCases.count) scenarios=\(otaCases.joined(separator: ","))")
        print("WRITE_CHANNEL_RECOVERY_REGRESSION_OK cases=\(recoveryCases.count) assertions=\(recoveryAssertions) scenarios=\(recoveryCases.joined(separator: ","))")
    }

    static func main() async throws {
        let keys = ["AP_293","TLSSC_3FD","DND","GOG","GOG_GATE","EAP","SUMMON"]
        let masks: [UInt8] = [1,2,4,8,16,32,64]
        // All byte values: positive/negative flags, independent from selected firmware.
        for raw in 0...255 {
            let flags = UInt8(raw)
            for (index, key) in keys.enumerated() {
                let expected = key == "GOG" ? flags & masks[index] == 0 : flags & masks[index] != 0
                try check(XTBoxEngine.isSwitchOn(flags,key) == expected,"Engine bit table mismatch")
                try check(XTSwitch.flagOn(flags,key) == expected,"Core bit table mismatch")
                for desiredOn in [false, true] {
                    let setBit = desiredOn != (key == "GOG")
                    var target = setBit ? flags | masks[index] : flags & ~masks[index]
                    if key == "GOG", desiredOn { target |= 0x10 }
                    try check(XTBoxEngine.switchTarget(flags,key,on:desiredOn) == target,
                              "pure toggle target changed inverse, prerequisite, or unrelated bits")
                }
            }
        }
        // The original failure: arbitrary persisted flags must survive initial pure reads.
        var snapshots = 0
        for flags: UInt8 in [0x00,0x08,0x10,0x18,0x37,0x77,0x7F,0xD5] {
            for rsv: UInt8 in [0,1,3] {
                for big in [false,true] {
                    for covert in [false,true] {
                        for count in [4,5,8] {
                            let (ble, engine) = try await connected {
                                $0.deviceFlags=flags; $0.rsv=rsv; $0.bigEndian=big
                                $0.covertAvailable=covert; $0.pageCount=count
                            }
                            try check(engine.flags == flags && engine.status?.flags == flags,"initial read lost persisted flags")
                            try check(ble.deviceFlags == flags && ble.writes.isEmpty,"initial read changed device state")
                            try check(!ble.requests.contains { $0[2] == 0x82 && $0[3] == 0 },"setting probe sent")
                            try check(engine.channel == (covert ? .covert : .v5),"query fallback selected wrong channel")
                            try check(engine.recognizedSwitchMask == 0x17,"capability policy changed with auth bits, byte order, or channel")
                            for (index, key) in keys.enumerated() {
                                let expected: Bool? = masks[index] & 0x17 == 0 ? nil
                                    : XTBoxEngine.isSwitchOn(flags,key)
                                try check(engine.recognizedSwitchValue(key) == expected,
                                          "unrecognized switch appeared on/off or recognized OFF became unknown")
                            }
                            snapshots += 1
                        }
                    }
                }
            }
        }
        let settings = XTSwitch.Settings([0,0,0,0,5,9,0,0x80])
        try check(settings?.apTime == 5 && settings?.apNumber == 9 && settings?.driversSeat == 2,"settings offsets")
        try check(XTSwitch.Settings([0,0]) == nil,"short settings accepted")
        // Partial/mixed pages must never become a confirmed switch snapshot.
        let sample: [UInt8] = [0x58,0x54,0,4,3,0,0x30,0x34,0x54,0x58,0x77,0,0,0,0,0,0,0]
        guard case let .success(first) = XTSwitch.decodePage(sample) else { fatalError("sample page rejected") }
        try check(XTSwitch.image(from:[first]) == nil,"partial image accepted")
        let mismatch = XTSwitch.Page(ver:3,page:1,pages:5,data:[UInt8](repeating:0,count:12))
        try check(XTSwitch.image(from:[first,mismatch],requiredPageCount:1) == nil,"mixed page totals accepted")
        let conflict = XTSwitch.Page(ver:3,page:0,pages:4,data:[UInt8](repeating:1,count:12))
        try check(XTSwitch.image(from:[first,conflict],requiredPageCount:1) == nil,"conflicting duplicate accepted")
        for rsv: UInt8 in [0,1,3] {
            var payload=sample; payload[5]=rsv
            let rx=XTFrame.build(0x90,0,payload)
            let demux=XTRxDemux()
            let frames=demux.feed(Array(rx.prefix(9))) + demux.feed(Array(rx.dropFirst(9)))
            try check(frames == [rx],"valid split 144/0 RX was lost")
            guard let decoded=XTFrame.inspect(frames[0]), case .success = XTSwitch.decodePage(decoded.gateBytes) else {
                throw XTBLEError.unexpected("valid 144/0 page failed decode")
            }
        }
        // Raw inverse-bit mapping stays covered above; unknown features must not initiate device work.
        for initial: UInt8 in [0x00,0x08,0x10,0x18,0x77,0x7F,0xFF] {
            let (ble, engine)=try await connected { $0.deviceFlags=initial }
            let before = ble.requests.count
            for key in ["GOG","EAP","SUMMON","UNKNOWN"] {
                try check(engine.recognizedSwitchValue(key) == nil,"unknown feature appeared confirmed")
                await engine.toggle(key)
            }
            for bit: UInt8 in [0,0x08,0x20,0x40,0x21,0x7F,0x80] {
                await engine.setR79Flag(bit,on:true)
                await engine.setR79Flag(bit,on:false)
            }
            try check(ble.requests.count == before && ble.writes.isEmpty,"unknown or mixed-bit operation reached transport")
            try check(ble.deviceFlags == initial && engine.flags == initial && engine.intentFlags == initial,
                      "unknown feature changed preserved device flags")
        }
        let (selectionPeer, selectionEngine)=try await connected { $0.deviceFlags=0x77 }
        let selectionRequests = selectionPeer.requests.count
        for firmwareID in ["stock_pending_file","r3_eap","r4_summon","gog_patch"] {
            selectionEngine.selectedFirmware = XTBoxEngine.Firmware(id:firmwareID,label:"待刷文件",note:"",group:"测试",url:nil,data:[])
            try check(selectionEngine.recognizedSwitchMask == 0x17,"selected firmware invented device capabilities")
            for key in ["GOG","EAP","SUMMON"] {
                try check(selectionEngine.recognizedSwitchValue(key) == nil,"pending file unlocked unknown feature")
                await selectionEngine.toggle(key)
            }
        }
        try check(selectionPeer.requests.count == selectionRequests && selectionPeer.writes.isEmpty
                  && selectionEngine.flags == 0x77,"firmware selection probed or changed unknown features")
        // All recognized controls remain writable; confirmed OFF is a valid value, not an unknown state.
        for key in ["AP_293","TLSSC_3FD","DND","GOG_GATE"] {
            let (ble, engine)=try await connected { $0.deviceFlags=0 }
            guard let mask = XTBoxEngine.flagMask(key) else { fatalError("missing known feature mask") }
            try check(engine.recognizedSwitchValue(key) == false && engine.canEditRecognizedSwitches,
                      "confirmed OFF disabled a recognized control")
            await engine.toggle(key)
            try check(ble.writes == [mask] && engine.recognizedSwitchValue(key) == true,"recognized control failed to open")
            await engine.toggle(key)
            try check(ble.writes == [mask,0] && engine.recognizedSwitchValue(key) == false,"recognized control failed to close")
        }
        let (directPeer, directEngine)=try await connected { $0.deviceFlags=0xF0 }
        await directEngine.setR79Flag(0x03,on:true)
        await directEngine.setR79Flag(0x03,on:false)
        try check(directPeer.writes == [0xF3,0xF0] && directEngine.flags == 0xF0,
                  "recognized direct-bit write lost unknown or reserved bits")
        // Preserve changes made externally since the displayed snapshot; do not flip a fresh bit blindly.
        let (peer, app)=try await connected { $0.deviceFlags=0x28 }
        peer.deviceFlags=0x6A
        await app.toggle("AP_293")
        try check(peer.writes == [0x6B] && app.flags == 0x6B,"write lost externally changed unrelated bits")
        peer.deviceFlags=0x6A
        await app.toggle("AP_293") // display was ON; fresh device already OFF: keep it OFF.
        try check(peer.writes.last == 0x6A,"write inverted the user's intended target after refresh")
        let (ignored, ignoredEngine)=try await connected { $0.deviceFlags=8; $0.ignoreWrites=true }
        await ignoredEngine.toggle("AP_293")
        try check(ignoredEngine.flags == 8 && ignoredEngine.intentFlags == 8,"write intent leaked into actual state")
        try check(ignored.logs.contains { $0.contains("≠") },"mismatched readback not reported")
        let (failed, failedEngine)=try await connected { $0.deviceFlags=8; $0.failWrites=true }
        await failedEngine.toggle("AP_293")
        try check(failedEngine.flags == 8 && failedEngine.intentFlags == 8 && failed.writes.isEmpty,"failed write changed UI state")
        let (noAck, noAckEngine)=try await connected { $0.deviceFlags=8; $0.loseWriteAck=true }
        await noAckEngine.toggle("AP_293")
        try check(noAck.writes == [9] && noAckEngine.flags == 9,"missing ACK skipped actual readback or resent save")
        try check(noAck.logs.contains { $0.contains("回读一致") },"successful no-ACK readback not confirmed")
        let (missing, missingEngine)=try await connected { $0.failSettings=true }
        let missingRequests = missing.requests.count
        try check(!missingEngine.canEditRecognizedSwitches,"missing covert settings left editing enabled")
        await missingEngine.toggle("AP_293")
        await missingEngine.allOff()
        await missingEngine.setR79Flag(0x01,on:true)
        try check(missing.writes.isEmpty && missing.requests.count == missingRequests,"covert write guessed unknown settings or initiated work")
        let (readingPeer, readingEngine)=try await connected()
        readingPeer.holdNextPageOne = true
        let reading = Task { await readingEngine.readState() }
        try await settle { readingPeer.heldReply != nil }
        try check(readingEngine.recognizedSwitchMask == 0 && !readingEngine.canEditRecognizedSwitches,
                  "refresh retained confirmed controls")
        for key in keys { try check(readingEngine.recognizedSwitchValue(key) == nil,"refresh showed a stale on/off value") }
        let readingRequests = readingPeer.requests.count
        await readingEngine.toggle("AP_293")
        await readingEngine.allOff()
        await readingEngine.setR79Flag(0x01,on:true)
        try check(readingPeer.requests.count == readingRequests && readingPeer.writes.isEmpty,"refresh allowed overlapping switch work")
        try resumePage(readingPeer)
        let readingResult = await reading.value
        try check(readingResult && readingEngine.recognizedSwitchMask == 0x17,"successful refresh did not restore recognized controls")
        let (refreshPeer, refreshEngine)=try await connected { $0.deviceFlags=0x77 }
        refreshPeer.failReads=true
        let failedRead = await refreshEngine.readState()
        try check(!failedRead,"failed query reported success")
        try check(refreshEngine.status == nil && refreshEngine.recognizedSwitchMask == 0
                  && !refreshEngine.canEditRecognizedSwitches,"failed query left state confirmed")
        await refreshEngine.toggle("AP_293")
        await refreshEngine.allOff()
        try check(refreshPeer.writes.isEmpty,"unknown state allowed a write")
        refreshPeer.failReads=false
        refreshPeer.corruptPage=1
        let malformedRead = await refreshEngine.readState()
        try check(!malformedRead && refreshEngine.status == nil,"wrong page index became a confirmed snapshot")
        refreshPeer.corruptPage=nil
        refreshPeer.deviceFlags=8
        refreshPeer.state = .idle
        try check(refreshEngine.status == nil && refreshEngine.recognizedSwitchMask == 0
                  && keys.allSatisfy { refreshEngine.recognizedSwitchValue($0) == nil },"disconnect left old state confirmed")
        refreshPeer.state = .ready
        try await settle { refreshEngine.status?.flags == 8 && !refreshEngine.isReading }
        try check(refreshEngine.flags == 8,"reconnect reused previous client's state")
        for initial: UInt8 in [0x00,0x08,0x77,0x7F,0xFF] {
            let (offPeer, offEngine)=try await connected { $0.deviceFlags=initial }
            await offEngine.allOff()
            let expected = initial & ~UInt8(0x07)
            try check(offPeer.writes == [expected] && offPeer.deviceFlags == expected
                      && offEngine.flags == expected,"allOff changed unknown, mode, or reserved bits")
            try check((offPeer.deviceFlags & 0xF8) == (initial & 0xF8),"allOff lost a preserved bit")
        }
        // An old connection's suspended response must not overwrite a new snapshot.
        let delayed=XTBoxBLE(); delayed.holdNextPageOne=true
        let delayedEngine=XTBoxEngine(ble:delayed)
        delayed.state = .ready
        try await settle { delayed.heldReply != nil }
        delayed.state = .idle
        delayed.deviceFlags=8
        delayed.state = .ready
        try await settle { delayedEngine.status?.flags == 8 && !delayedEngine.isReading }
        if let (continuation,payload)=delayed.heldReply {
            delayed.heldReply=nil
            continuation.resume(returning:payload)
        }
        for _ in 0..<20 { await Task.yield() }
        try check(delayedEngine.status?.flags == 8 && delayedEngine.flags == 8,"late old-session reply overwrote new state")
        print("SWITCH_SYNC_REGRESSION_OK snapshots=\(snapshots) assertions=\(assertions) bit_patterns=256")
        try await writeChannelRecovery()
    }
}
