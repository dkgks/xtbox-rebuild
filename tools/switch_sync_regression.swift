// Compiles the production Core, Catalog and Engine with a deterministic BLE peer.
// Run from GitHub Actions; this is not part of the iOS application target.
import Foundation
import Combine

enum XTConnState: Equatable { case idle, ready, scanning, connecting, discovering }

/// Only the regression owns this clock. No wall-clock 3.5s/180s sleeps are used.
@MainActor
final class FlashTestClock {
    struct Waiter {
        let delay: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }
    var waiters: [Waiter] = []
    var holdRetries = false
    func sleep(_ delay: UInt64) async throws {
        try Task.checkCancellation()
        if delay < 3_500_000_000, !holdRetries {
            await Task.yield()
        } else {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append(Waiter(delay: delay, continuation: continuation))
            }
        }
        try Task.checkCancellation()
    }
    func count(_ delay: UInt64) -> Int { waiters.filter { $0.delay == delay }.count }
    func advance(_ delay: UInt64) {
        let ready = waiters.filter { $0.delay == delay }
        waiters.removeAll { $0.delay == delay }
        for waiter in ready { waiter.continuation.resume() }
    }
    func finish() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.continuation.resume(throwing: CancellationError()) }
    }
}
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
final class XiaoteBoxBLE: ObservableObject {
    @Published var state: XTConnState = .idle {
        willSet { if newValue != state { connectionGeneration = UUID() } }
    }
    private(set) var connectionGeneration = UUID()
    private(set) var userDisconnectGeneration = UUID()
    var deviceIdentity = UUID()
    var connectedDeviceID: UUID? { state == .ready ? deviceIdentity : nil }
    let flashClock = FlashTestClock()
    var reconnectAttempts = 0
    var userDisconnected = false
    @Published var dangerBlockedCount = 0
    @Published var checksumMismatchCount = 0
    /// 与真实 XiaoteBoxBLE 同名：引擎会订阅它转发「写缓冲区未排空」次数。
    /// 真实成员是 private(set)，这里用普通 var 以便用例直接赋值触发。
    @Published var withoutResponseBackpressureCount = 0
    var firmwareVersion = ""
    var reportedVersion = "MCU_V0.1.R4_test"
    var failVersion = false
    var versionFailuresRemaining = 0
    var covertConfirmed = false
    var deviceFlags: UInt8 = 0x77
    var deviceExt: UInt8 = 0
    var reserved: UInt8 = 0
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
    var holdNextOTAPacket: Int?
    var heldOTAPacket: CheckedContinuation<Void, Never>?
    var holdNextOTAResult = false
    var heldOTAResult: CheckedContinuation<Void, Never>?
    var disconnectOnResult = false
    var holdNextSave = false
    var heldSaveReply: (CheckedContinuation<[UInt8], Never>, [UInt8])?
    var requests: [[UInt8]] = []
    var writes: [UInt8] = []
    var extWrites: [UInt8] = []
    var logs: [String] = []
    let apTime: UInt8 = 5
    let apNumber: UInt8 = 9
    let driversSeat: UInt8 = 2

    func log(_ text: String) { logs.append(text) }
    func updateFirmwareVersion(_ text: String) { firmwareVersion = text }
    func wantReconnectAfterOTA() {
        guard !userDisconnected, state == .idle else { return }
        reconnectAttempts += 1
    }
    func disconnect() {
        userDisconnected = true
        userDisconnectGeneration = UUID()
        state = .idle
    }
    func invalidateTransport() { connectionGeneration = UUID() }

    private func page(_ index: Int) -> [UInt8] {
        var image = [UInt8](repeating: 0, count: max(4, pageCount) * 12)
        image.replaceSubrange(0..<4, with: bigEndian ? [0x58,0x54,0x34,0x30] : [0x30,0x34,0x54,0x58])
        image[4] = deviceFlags
        image[5] = diagPatched ? 0x08 : 0
        image[6] = 0x02
        image[7] = reserved
        var payload: [UInt8] = [0x58,0x54,UInt8(index),UInt8(pageCount),0x03,rsv]
        payload += image[(index * 12)..<((index + 1) * 12)]
        if corruptPage == index { payload[2] = UInt8((index + 1) % pageCount) }
        return payload
    }

    func request(frame: [UInt8], expect: [(UInt8, UInt8)], timeoutMs: Int = 3000) async throws -> [UInt8] {
        guard state == .ready else { throw XTBLEError.notReady }
        guard let info = XTFrame.inspect(frame), frame.last == info.computedChecksum else {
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
            if failVersion { throw XTBLEError.timeout }
            if versionFailuresRemaining > 0 {
                versionFailuresRemaining -= 1
                throw XTBLEError.timeout
            }
            return [0x01] + Array(reportedVersion.utf8)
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
            if holdNextOTAPacket == sequence {
                holdNextOTAPacket = nil
                await withCheckedContinuation { heldOTAPacket = $0 }
            }
            if sequence == failOTAPacket { throw XTBLEError.timeout }
            return packetStatus.map { [$0] } ?? []
        }
        if info.cmd == 0x72, info.sub == 0x04 {
            guard expect.contains(where: { $0.0 == 0x72 && $0.1 == 0x04 }) else {
                throw XTBLEError.unexpected("wrong OTA result reply key")
            }
            if holdNextOTAResult {
                holdNextOTAResult = false
                await withCheckedContinuation { heldOTAResult = $0 }
            }
            if disconnectOnResult {
                state = .idle
                throw XTBLEError.disconnected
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
            let extValue: UInt8?
            if covertSave {
                extValue = (payload[1] & 0xF0) == 0xB0 ? payload[1] & 0x0F : nil
            } else {
                extValue = payload.count >= 2 ? payload[1] & 0x0F : nil
            }
            writes.append(flags)
            if let extValue {
                extWrites.append(extValue)
                if !ignoreWrites {
                    deviceExt = extValue
                    reserved = (reserved & ~0x14)
                        | (extValue & 0x01 != 0 ? 0x10 : 0)
                        | (extValue & 0x02 != 0 ? 0x04 : 0)
                }
            }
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
    static func settle(_ condition: () -> Bool, file: String = #fileID, line: UInt = #line) async throws {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        throw XTBLEError.unexpected("async state did not settle at \(file):\(line)")
    }
    static func connected(_ configure: (XiaoteBoxBLE) -> Void = { _ in }) async throws -> (XiaoteBoxBLE, XiaoteBoxEngine) {
        let ble = XiaoteBoxBLE()
        configure(ble)
        let engine = XiaoteBoxEngine(ble: ble)
        _ = engine.setSwitchProfile(.standard)
        engine.flashSleep = { try await ble.flashClock.sleep($0) }
        ble.state = .ready
        try await settle { engine.status != nil && !engine.isReading }
        return (ble, engine)
    }
    static var cleanupAssertions = 0
    static var cleanupCases: [String] = []

    static func cleanupCheck(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        cleanupAssertions += 1
        if !condition() { throw XTBLEError.unexpected("automatic flash cleanup: " + message) }
    }

    static func minimumFirmware() -> XiaoteBoxEngine.Firmware {
        // Same complete header/vector/length/md5t fixture as the previous OTA regression.
        var bytes = [UInt8](repeating: 0, count: 0x26A)
        bytes.replaceSubrange(0..<8, with: [0x00,0x10,0x00,0x20,0x01,0x02,0x00,0x08])
        bytes[0x258] = UInt8(bytes.count & 0xFF)
        bytes[0x259] = UInt8(bytes.count >> 8)
        bytes.replaceSubrange(0x25A..<0x26A, with: Array("B0C2A8B1F45687FF".utf8))
        return XiaoteBoxEngine.Firmware(id: "automatic_cleanup_fixture", label: "Automatic cleanup fixture",
                                    note: "", group: "Tests", url: nil, data: bytes)
    }

    static func flashPeer(_ configure: (XiaoteBoxBLE) -> Void = { _ in }) async throws -> (XiaoteBoxBLE, XiaoteBoxEngine) {
        let (ble, engine) = try await connected(configure)
        engine.selectedFirmware = minimumFirmware()
        engine.flashRetries = 1
        return (ble, engine)
    }

    static func resumePage(_ ble: XiaoteBoxBLE) throws {
        guard let (continuation, payload) = ble.heldReply else {
            throw XTBLEError.unexpected("expected a suspended state-page response")
        }
        ble.heldReply = nil
        continuation.resume(returning: payload)
    }

    static func resumeInfo(_ ble: XiaoteBoxBLE) throws {
        guard let continuation = ble.heldOTAInfo else {
            throw XTBLEError.unexpected("expected a suspended OTA info response")
        }
        ble.heldOTAInfo = nil
        continuation.resume()
    }

    static func refreshedCount(_ ble: XiaoteBoxBLE) -> Int {
        ble.logs.filter { $0 == "小特盒子已重新连接，状态已刷新" }.count
    }

    static func pureCleanupQueries(_ ble: XiaoteBoxBLE, since start: Int, entrances: Int) throws {
        try cleanupCheck(ble.otaEntryRequests == entrances, "cleanup started another firmware transfer")
        try cleanupCheck(ble.writes.isEmpty, "cleanup sent a switch setting")
        for frame in ble.requests.dropFirst(start) {
            guard let parsed = XTFrame.inspect(frame) else {
                throw XTBLEError.unexpected("cleanup emitted an invalid frame")
            }
            let payload = parsed.gateBytes
            let version = parsed.cmd == 0x72 && parsed.sub == 0x00
            let settings = parsed.cmd == 0x90 && parsed.sub == 0x01
            let standard = parsed.cmd == 0x82 && parsed.sub == 0x02
            let covert = parsed.cmd == 0x90 && parsed.sub == 0x00
                && payload.count == 6 && payload[5] & 0x30 == 0x30
            try cleanupCheck(version || settings || standard || covert,
                             "cleanup sent a setting, authorization or other non-query frame")
        }
    }

    static func failureReleased(_ engine: XiaoteBoxEngine) throws {
        try cleanupCheck(engine.otaState == .idle && engine.otaProgress == 0,
                         "failed task retained OTA state or progress")
        try cleanupCheck(engine.otaFailed && !engine.isFinishingFlash && !engine.isReading,
                         "failure reason color was lost or cleanup remained busy")
        try cleanupCheck(!engine.otaMessage.isEmpty, "failed task discarded its failure reason")
    }

    static func drain() async { for _ in 0..<30 { await Task.yield() } }
    static func finishTimers(_ ble: XiaoteBoxBLE, _ engine: XiaoteBoxEngine) async {
        engine.ble = nil
        ble.flashClock.finish()
        await drain()
    }
    static func timersStarted(_ ble: XiaoteBoxBLE) async throws {
        try await settle { ble.flashClock.count(3_500_000_000) > 0 && ble.flashClock.count(180_000_000_000) > 0 }
    }

    static func automaticFlashCleanup() async throws {
        // Every case enters production operations; no private state setters are used.
        do {
            let engine = XiaoteBoxEngine()
            engine.selectedFirmware = minimumFirmware()
            await engine.flash()
            try cleanupCheck(engine.otaState == .idle && !engine.isFinishingFlash && engine.status == nil,
                             "missing transport invented a task or snapshot")
            cleanupCases.append("no_ble")
        }
        for invalid in ["offline", "empty", "short_header", "oversize", "catalog_crc"] {
            let (ble, engine) = try await flashPeer()
            if invalid == "offline" { ble.state = .idle }
            var data = minimumFirmware().data
            var id = "invalid_fixture"
            if invalid == "empty" { data = [] }
            if invalid == "short_header" { data = [1,2,3] }
            if invalid == "oversize" { data = [UInt8](repeating: 0, count: XTO.maxFirmwareBytes + 1) }
            if invalid == "catalog_crc" { id = XTFirmwareCatalog.all[0].id }
            engine.selectedFirmware = XiaoteBoxEngine.Firmware(id: id, label: invalid, note: "", group: "Tests", url: nil, data: data)
            let before = ble.requests.count
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.requests.count == before && ble.otaEntryRequests == 0 && ble.otaPackets.isEmpty,
                             "preflight started an update or unnecessary query")
            cleanupCases.append("preflight_" + invalid)
        }
        for partial in [false, true] {
            for patched in [false, true] {
                let (ble, engine) = try await flashPeer {
                    $0.failOTAInfo = !partial; $0.failOTAPacket = partial ? 2 : nil
                }
                ble.deviceFlags = patched ? 0x4A : 0x21
                ble.diagPatched = patched
                let start = ble.requests.count
                await engine.flash()
                try failureReleased(engine)
                try cleanupCheck(ble.otaEntryRequests == 1 && ble.otaPackets == (partial ? [1,2] : []),
                                 "failure sent unexpected OTA work")
                try cleanupCheck(engine.flags == ble.deviceFlags && engine.intentFlags == ble.deviceFlags
                                 && engine.status?.flags == ble.deviceFlags && engine.r79Unlocked == patched,
                                 "automatic cleanup reused stale flags/diagnostic confirmation")
                let tail = (ble.requests.lastIndex { $0[2] == 0x72 && $0[3] != 0x00 } ?? (start - 1)) + 1
                try pureCleanupQueries(ble, since: tail, entrances: 1)
                let reason = engine.otaMessage
                let refreshed = await engine.readState()
                try cleanupCheck(refreshed && engine.otaMessage == reason && engine.otaFailed,
                                 "ordinary refresh erased the flash failure")
                cleanupCases.append("\(partial ? "middle_packet" : "entry")_diag_\(patched)")
            }
        }
        for malformed in [false, true] {
            let (ble, engine) = try await flashPeer { $0.failOTAInfo = true }
            if malformed { ble.corruptPage = 1 } else { ble.failReads = true }
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(engine.status == nil && !engine.r79Unlocked && engine.recognizedSwitchMask == 0
                             && engine.support == .unknown && engine.flags == 0 && engine.intentFlags == 0,
                             "failed/malformed cleanup left stale confirmed state")
            let reason = engine.otaMessage
            ble.corruptPage = nil; ble.failReads = false
            let refreshed = await engine.readState()
            try cleanupCheck(refreshed && engine.canEditRecognizedSwitches && engine.otaMessage == reason,
                             "failed cleanup prevented a later pure refresh or lost reason")
            ble.failOTAInfo = false
            ble.resultStatus = 0x02
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaEntryRequests == 2 && ble.otaPackets == [1,2,3],
                             "released failed cleanup prevented an explicit reflash")
            cleanupCases.append(malformed ? "malformed_pages_and_retry" : "read_failure_and_retry")
        }
        do {
            let (ble, engine) = try await flashPeer { $0.failOTAPacket = 2 }
            ble.holdNextPageOne = true
            let flash = Task { await engine.flash() }
            try await settle { ble.heldReply != nil }
            try cleanupCheck(engine.otaState == .idle && engine.otaProgress == 0 && engine.otaFailed
                             && engine.isFinishingFlash && engine.isReading && engine.status == nil
                             && !engine.r79Unlocked && !engine.canEditRecognizedSwitches,
                             "cleanup did not release OTA before clearing stale state and acquiring query lock")
            let before = ble.requests.count
            let reason = engine.otaMessage
            await engine.flash(); await engine.toggle("AP_293"); await engine.allOff()
            await engine.setR79Flag(0x01, on: true)
            let duplicateRead = await engine.readState()
            try cleanupCheck(!duplicateRead && ble.requests.count == before && ble.otaEntryRequests == 1
                             && ble.writes.isEmpty, "cleanup allowed duplicate flash/read/switch work")
            try resumePage(ble)
            await flash.value
            try failureReleased(engine)
            try cleanupCheck(engine.otaMessage == reason && engine.status != nil,
                             "complete cleanup query replaced the failure reason")
            cleanupCases.append("inflight_cleanup_interlocks_progress")
        }
        for busy in ["read", "save", "alloff", "flash"] {
            let (ble, engine) = try await flashPeer { $0.deviceFlags = 0 }
            let operation: Task<Void, Never>
            if busy == "read" || busy == "alloff" {
                ble.holdNextPageOne = true
                operation = Task {
                    if busy == "read" { _ = await engine.readState() } else { await engine.allOff() }
                }
                try await settle { ble.heldReply != nil }
            } else if busy == "save" {
                ble.holdNextSave = true
                operation = Task { await engine.toggle("AP_293") }
                try await settle { ble.heldSaveReply != nil }
            } else {
                ble.holdNextOTAInfo = true; ble.failOTAInfo = true
                operation = Task { await engine.flash() }
                try await settle { ble.heldOTAInfo != nil }
            }
            let before = ble.requests.count
            await engine.flash()
            if busy == "save" || busy == "alloff" {
                let blockedRead = await engine.readState()
                try cleanupCheck(!blockedRead, "ordinary public read interleaved with a switch save operation")
            }
            if busy == "flash" {
                let blockedRead = await engine.readState()
                await engine.toggle("AP_293"); await engine.allOff(); await engine.setR79Flag(1, on: true)
                try cleanupCheck(!blockedRead, "active flash allowed a read")
            }
            try cleanupCheck(ble.requests.count == before, "busy engine allowed concurrent firmware or setting work")
            if busy == "read" || busy == "alloff" { try resumePage(ble) }
            else if busy == "save", let (continuation, payload) = ble.heldSaveReply {
                ble.heldSaveReply = nil; continuation.resume(returning: payload)
            } else { try resumeInfo(ble) }
            await operation.value
            try cleanupCheck(!engine.isFinishingFlash && !engine.isReading, "busy operation never released")
            cleanupCases.append("entry_interlock_" + busy)
        }
        do {
            let (ble, engine) = try await flashPeer { $0.failOTAInfo = true }
            ble.holdNextPageOne = true
            let old = Task { await engine.flash() }
            try await settle { ble.heldReply != nil }
            guard let (oldContinuation, oldPayload) = ble.heldReply else { fatalError("held page missing") }
            ble.heldReply = nil
            ble.state = .idle; ble.deviceFlags = 0x52; ble.diagPatched = false; ble.state = .ready
            try await settle { engine.status?.flags == 0x52 && !engine.isReading }
            ble.holdNextPageOne = true
            let fresh = Task { await engine.flash() }
            try await settle { ble.heldReply != nil }
            let reason = engine.otaMessage
            oldContinuation.resume(returning: oldPayload)
            await old.value
            try cleanupCheck(engine.isFinishingFlash && engine.isReading && engine.status == nil
                             && !engine.r79Unlocked && engine.otaMessage == reason,
                             "late old cleanup overwrote or released the new task")
            try resumePage(ble); await fresh.value
            try failureReleased(engine)
            try cleanupCheck(engine.status?.flags == 0x52 && !engine.r79Unlocked,
                             "new cleanup was disrupted by the old connection")
            cleanupCases.append("old_read_late_new_cleanup")
        }
        for phase in ["info", "packet", "result"] {
            let (ble, engine) = try await flashPeer()
            if phase == "info" { ble.holdNextOTAInfo = true }
            if phase == "packet" { ble.holdNextOTAPacket = 2 }
            if phase == "result" { ble.holdNextOTAResult = true; ble.resultError = .timeout }
            let task = Task { await engine.flash() }
            try await settle { ble.heldOTAInfo != nil || ble.heldOTAPacket != nil || ble.heldOTAResult != nil }
            ble.state = .idle; ble.deviceFlags = 0x12; ble.diagPatched = false
            ble.deviceIdentity = UUID(); ble.state = .ready
            try await settle { engine.status?.flags == 0x12 && !engine.isReading }
            let reason = engine.otaMessage
            let before = ble.requests.count
            if phase == "info" { try resumeInfo(ble) }
            if let continuation = ble.heldOTAPacket { ble.heldOTAPacket = nil; continuation.resume() }
            if let continuation = ble.heldOTAResult { ble.heldOTAResult = nil; continuation.resume() }
            await task.value
            try cleanupCheck(engine.otaState == .idle && !engine.isFinishingFlash && engine.otaFailed
                             && engine.status?.flags == 0x12 && engine.otaMessage == reason,
                             "late OTA continuation mutated a new connection")
            try cleanupCheck(ble.requests.count == before && !ble.logs.contains { $0.contains("✅ 固件更新完成") },
                             "late OTA sent more frames or reported success on another device")
            cleanupCases.append("late_" + phase + "_different_device")
        }
        do {
            let (oldBLE, engine) = try await flashPeer { $0.holdNextOTAInfo = true }
            let task = Task { await engine.flash() }
            try await settle { oldBLE.heldOTAInfo != nil }
            let freshBLE = XiaoteBoxBLE(); freshBLE.deviceFlags = 0x48; freshBLE.diagPatched = false
            engine.ble = freshBLE
            engine.flashSleep = { try await freshBLE.flashClock.sleep($0) }
            freshBLE.state = .ready
            try await settle { engine.status?.flags == 0x48 && !engine.isReading }
            let before = freshBLE.requests.count
            try resumeInfo(oldBLE); await task.value
            try cleanupCheck(engine.status?.flags == 0x48 && freshBLE.requests.count == before
                             && oldBLE.otaPackets.isEmpty, "old transport request affected a replacement BLE")
            cleanupCases.append("transport_replacement_late_info")
        }
        for phase in ["retry", "gap"] {
            let (ble, engine) = try await flashPeer()
            ble.flashClock.holdRetries = true
            if phase == "retry" { ble.failOTAInfo = true; engine.flashRetries = 3 }
            else { engine.flashGapMs = 100 }
            let task = Task { await engine.flash() }
            let delay: UInt64 = phase == "retry" ? 120_000_000 : 100_000_000
            try await settle { ble.flashClock.count(delay) == 1 }
            let before = ble.requests.count
            task.cancel(); ble.flashClock.advance(delay); await task.value
            try failureReleased(engine)
            try cleanupCheck(ble.requests.count == before && ble.otaEntryRequests == 1,
                             "cancelled sleep continued an old retry or packet loop")
            cleanupCases.append("cancel_" + phase + "_sleep")
        }

        // Original OTA ACK keys, packet bytes/order and fallback matrix remain pinned.
        let otaCaseStart = cleanupCases.count
        try cleanupCheck(XTO.maxFirmwareBytes == 0xFFFF00, "16-bit packet-count limit differs")
        do {
            let (ble, engine) = try await flashPeer { $0.infoStatus = 0 }
            engine.flashRetries = 3
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaEntryRequests == 3 && ble.otaPackets.isEmpty
                             && engine.otaMessage.contains("未进入升级模式"), "entrance rejection retry behavior differs")
            try cleanupCheck(ble.requests.filter { $0[2] == 0x72 && $0[3] != 0 }.allSatisfy { $0[3] == 2 },
                             "rejected entry sent non-info OTA frames")
            cleanupCases.append("entry_status_rejected")
        }
        for status: UInt8 in [0x02, 0x03] {
            let (ble, engine) = try await flashPeer { $0.resultStatus = status }
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaPackets == [1,2,3] && engine.otaMessage.contains(String(format: "%02X", status)),
                             "reported result failure lost packet order or reason")
            try cleanupCheck(!ble.logs.contains { $0.contains("✅ 固件更新完成") }, "result failure logged success")
            cleanupCases.append("result_status_\(status)")
        }
        do {
            let (ble, engine) = try await flashPeer { $0.failOTAResult = true }
            await engine.flash()
            try cleanupCheck(engine.otaState == .idle && engine.otaProgress == 0 && !engine.otaFailed,
                             "confirmed final ACK timeout retained busy or failed")
            try await timersStarted(ble)
            await finishTimers(ble, engine)
            cleanupCases.append("result_timeout_reboot")
        }
        do {
            let (ble, engine) = try await flashPeer()
            let bytes = minimumFirmware().data
            let start = ble.requests.count
            await engine.flash()
            var lengths: [Int] = []; var seqs: [Int] = []; var chunks: [[UInt8]] = []
            for frame in ble.requests where frame[2] == 0x72 && frame[3] == 0x03 {
                guard let parsed = XTFrame.inspect(frame) else { fatalError("invalid data frame") }
                let payload = parsed.gateBytes
                lengths.append(Int(payload[1]) << 8 | Int(payload[2]))
                seqs.append(Int(payload[3]) << 8 | Int(payload[4]))
                chunks.append(Array(payload.dropFirst(5)))
            }
            try cleanupCheck(seqs == [1,2,3] && ble.otaPackets == seqs
                             && lengths == [256,256,bytes.count - 512] && chunks.flatMap { $0 } == bytes,
                             "data frame order/length/endian/payload differs from fixture")
            try cleanupCheck(ble.requests.dropFirst(start).first { $0[2] == 0x72 }?[3] == 2,
                             "first OTA frame is not info")
            try cleanupCheck(engine.otaState == .idle && engine.otaProgress == 0 && !engine.otaFailed
                             && !engine.isFinishingFlash && engine.otaMessage.contains("自动重启"),
                             "successful transfer did not immediately release busy")
            try await timersStarted(ble)
            let before = ble.requests.count
            ble.deviceFlags = 0x25; ble.diagPatched = false
            ble.flashClock.advance(3_500_000_000)
            try await settle { refreshedCount(ble) == 1 && !engine.isFinishingFlash }
            try cleanupCheck(engine.status?.flags == 0x25 && !engine.r79Unlocked && !engine.otaFailed,
                             "3.5s refresh did not use complete device state")
            try pureCleanupQueries(ble, since: before, entrances: 1)
            let reason = engine.otaMessage
            ble.flashClock.advance(180_000_000_000); await drain()
            try cleanupCheck(engine.otaMessage == reason && refreshedCount(ble) == 1,
                             "cancelled watchdog overwrote refreshed success")
            await finishTimers(ble, engine)
            cleanupCases.append("happy_path_packet_walk_and_delayed_refresh")
        }
        for status: UInt8 in [0x02, 0x03] {
            let (ble, engine) = try await flashPeer { $0.packetStatus = status }
            engine.flashRetries = 2
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaPackets == [1,1]
                             && !ble.requests.contains { $0[2] == 0x72 && $0[3] == 4 },
                             "rejected data packet advanced or skipped retry")
            cleanupCases.append("packet_rejected_\(status)")
        }
        // 未定义应答不得被当成「这一包收下了」。刷写是破坏性操作，误报成功代价更高。
        for status: UInt8 in [0xFF, 0x04, 0x7F] {
            let (ble, engine) = try await flashPeer { $0.packetStatus = status }
            engine.flashRetries = 2
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaPackets == [1,1]
                             && !ble.requests.contains { $0[2] == 0x72 && $0[3] == 4 },
                             "undefined packet status advanced or skipped retry")
            try cleanupCheck(!ble.logs.contains { $0.contains("✅ 固件更新完成") },
                             "undefined packet status logged success")
            try cleanupCheck(ble.logs.contains { $0.contains("应答未定义") },
                             "undefined packet status was not reported as undefined")
            cleanupCases.append(String(format: "packet_undefined_%02X", status))
        }
        // 结果帧回未定义状态：同样必须走失败路径，不能凭末包 ACK=0 兜底成功。
        for status: UInt8 in [0xFF, 0x04] {
            let (ble, engine) = try await flashPeer { $0.resultStatus = status }
            await engine.flash()
            try failureReleased(engine)
            try cleanupCheck(ble.otaPackets == [1,2,3]
                             && !ble.logs.contains { $0.contains("✅ 固件更新完成") },
                             "undefined result status was accepted as success")
            cleanupCases.append(String(format: "result_undefined_%02X", status))
        }
        // 白名单里的接受码必须仍然通过：0x01 就是现有 resultScenarios 依赖的「非零但接受」。
        do {
            let (ble, engine) = try await flashPeer { $0.packetStatus = 0x01 }
            await engine.flash()
            try cleanupCheck(ble.otaPackets == [1,2,3]
                             && ble.logs.contains { $0.contains("✅ 固件更新完成") },
                             "accepted status 0x01 was wrongly rejected")
            try await timersStarted(ble)
            await finishTimers(ble, engine)
            cleanupCases.append("packet_accepted_01")
        }
        let resultScenarios: [(String, UInt8?, XTBLEError, Bool)] = [
            ("timeout_nonzero_ack", 0x01, .timeout, false),
            ("timeout_empty_ack", nil, .timeout, false),
            ("unexpected_result_error", 0x00, .unexpected("malformed result"), false),
            ("disconnect_after_ack", 0x00, .disconnected, true),
            ("not_ready_after_ack", 0x00, .notReady, true)
        ]
        for (name, status, error, reboot) in resultScenarios {
            let (ble, engine) = try await flashPeer { $0.packetStatus = status; $0.resultError = error }
            await engine.flash()
            try cleanupCheck(ble.otaPackets == [1,2,3] && engine.otaState == .idle
                             && engine.otaProgress == 0 && engine.otaFailed == !reboot,
                             "result fallback accepted unconfirmed transfer or rejected confirmed reboot")
            try cleanupCheck(ble.logs.contains { $0.contains("✅ 固件更新完成") } == reboot,
                             "fallback success log differs from confirmed outcome")
            if reboot { try await timersStarted(ble); await finishTimers(ble, engine) }
            else { try failureReleased(engine) }
            cleanupCases.append(name)
        }
        do {
            let (ble, engine) = try await flashPeer { $0.disconnectOnResult = true }
            await engine.flash()
            try cleanupCheck(engine.otaState == .idle && !engine.otaFailed && engine.status == nil,
                             "observed bootloader disconnect after ACK=0 was not released as reboot")
            try await timersStarted(ble)
            ble.flashClock.advance(3_500_000_000)
            try await settle { ble.reconnectAttempts == 1 }
            try cleanupCheck(ble.otaPackets == [1,2,3] && ble.writes.isEmpty,
                             "offline success continued OTA/settings instead of reconnect")
            ble.disconnectOnResult = false; ble.state = .ready
            try await settle { refreshedCount(ble) == 1 && !engine.isFinishingFlash }
            await finishTimers(ble, engine)
            cleanupCases.append("real_disconnect_after_ack_offline_reconnect")
        }
        do {
            let (ble, engine) = try await flashPeer { $0.reportedVersion = "MCU_V1.1.49_TEST" }
            engine.selectedFirmware = XiaoteBoxEngine.Firmware(
                id: "version_fixture", label: "version fixture", note: "", group: "Tests",
                url: nil, data: {
                    var bytes = minimumFirmware().data
                    bytes.replaceSubrange(0x100..<0x110, with: Array("MCU_V1.1.49_TEST".utf8))
                    return bytes
                }()
            )
            await engine.flash(); try await timersStarted(ble)
            ble.versionFailuresRemaining = 1
            ble.flashClock.advance(3_500_000_000)
            try await settle { refreshedCount(ble) == 1 && !engine.isFinishingFlash }
            try cleanupCheck(engine.status != nil && engine.otaState == .idle && !engine.otaFailed
                             && ble.logs.contains { $0.contains("刷写后版本确认：MCU_V1.1.49_TEST（与所选固件一致）") },
                             "post-flash version retry or matching log failed")
            await finishTimers(ble, engine)
            cleanupCases.append("post_flash_version_retry_match")
        }
        do {
            let (ble, engine) = try await flashPeer { $0.reportedVersion = "MCU_V9.9.9_TEST" }
            engine.selectedFirmware = XiaoteBoxEngine.Firmware(
                id: "version_mismatch_fixture", label: "version mismatch", note: "", group: "Tests",
                url: nil, data: {
                    var bytes = minimumFirmware().data
                    bytes.replaceSubrange(0x100..<0x110, with: Array("MCU_V1.1.49_TEST".utf8))
                    return bytes
                }()
            )
            await engine.flash(); try await timersStarted(ble)
            ble.flashClock.advance(3_500_000_000)
            try await settle { refreshedCount(ble) == 1 && !engine.isFinishingFlash }
            try cleanupCheck(engine.status != nil && engine.otaState == .idle && !engine.otaFailed
                             && ble.logs.contains { $0.contains("与所选固件头 MCU_V1.1.49_TEST 不一致") },
                             "post-flash version mismatch did not log a non-fatal warning")
            await finishTimers(ble, engine)
            cleanupCases.append("post_flash_version_mismatch_warning")
        }
        do {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            ble.failReads = true
            ble.flashClock.advance(3_500_000_000)
            try await settle { engine.otaState == .recovering && !engine.isFinishingFlash }
            let before = ble.requests.count
            await engine.flash()
            await engine.toggle("AP_293")
            try cleanupCheck(ble.requests.count == before && ble.writes.isEmpty
                             && !engine.canEditRecognizedSwitches,
                             "recovering state did not block flash or switch writes")
            ble.failReads = false
            let recovered = await engine.recoverAfterOTA()
            try cleanupCheck(recovered && engine.otaState == .idle && engine.status != nil
                             && !engine.otaFailed && engine.canEditRecognizedSwitches,
                             "manual post-flash state confirmation did not recover")
            await finishTimers(ble, engine)
            cleanupCases.append("recovering_manual_confirmation")
        }
        let otaCases = Array(cleanupCases.dropFirst(otaCaseStart))
        print("OTA_REGRESSION_OK cases=\(otaCases.count) scenarios=\(otaCases.joined(separator: ","))")

        for malformed in [false, true] {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            if malformed { ble.corruptPage = 1 } else { ble.failReads = true }
            ble.state = .idle; ble.state = .ready
            try await settle { !engine.isReading && engine.otaMessage.contains("状态未同步") }
            try cleanupCheck(engine.status == nil && engine.support == .unknown && !engine.r79Unlocked
                             && refreshedCount(ble) == 0 && engine.otaState == .recovering
                             && !engine.isFinishingFlash,
                             "ready auto-read failure falsely reported refreshed success or kept stale state")
            ble.flashClock.advance(180_000_000_000)
            try await settle { engine.otaFailed && engine.otaMessage == "重连超时，请重新连接" }
            try cleanupCheck(!engine.isFinishingFlash && !engine.isReading && engine.otaProgress == 0,
                             "reconnect timeout retained local busy")
            await finishTimers(ble, engine)
            cleanupCases.append(malformed ? "ready_malformed_read_watchdog" : "ready_failed_read_watchdog")
        }
        do {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            ble.holdNextPageOne = true
            ble.flashClock.advance(3_500_000_000)
            try await settle { ble.heldReply != nil && engine.isFinishingFlash }
            ble.flashClock.advance(180_000_000_000)
            try await settle { engine.otaMessage == "重连超时，请重新连接" }
            try cleanupCheck(!engine.isFinishingFlash && !engine.isReading && engine.status == nil,
                             "watchdog did not invalidate a suspended automatic query")
            try resumePage(ble); await drain()
            try cleanupCheck(engine.status == nil && refreshedCount(ble) == 0 && engine.otaFailed,
                             "late watchdog-era query overwrote timeout")
            await finishTimers(ble, engine)
            cleanupCases.append("watchdog_held_read_late")
        }
        for change in ["manual_disconnect", "different_device", "transport_generation", "transport_replacement", "new_flash"] {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            let oldRequests = ble.requests.count
            var newer: Task<Void, Never>?
            if change == "manual_disconnect" { ble.disconnect() }
            if change == "different_device" {
                ble.state = .idle; ble.deviceIdentity = UUID(); ble.deviceFlags = 0x12; ble.state = .ready
                try await settle { engine.status?.flags == 0x12 && !engine.isReading }
            }
            if change == "transport_generation" { ble.invalidateTransport() }
            if change == "transport_replacement" { engine.ble = nil }
            if change == "new_flash" {
                ble.holdNextOTAInfo = true; ble.failOTAInfo = true
                newer = Task { await engine.flash() }
                try await settle { ble.heldOTAInfo != nil }
            }
            let before = ble.requests.count
            let reason = engine.otaMessage
            ble.flashClock.advance(3_500_000_000); ble.flashClock.advance(180_000_000_000)
            await drain()
            try cleanupCheck(ble.requests.count == before && ble.reconnectAttempts == 0
                             && engine.otaMessage == reason && refreshedCount(ble) == 0,
                             "old delay/watchdog acted after user/new-device/new-task/transport change")
            if change == "different_device" { try cleanupCheck(engine.status?.flags == 0x12, "different device snapshot lost") }
            if change == "new_flash" {
                try cleanupCheck(engine.otaState == .enteringOTA && ble.otaEntryRequests == 2,
                                 "old watchdog released or overwrote the new flash")
                try resumeInfo(ble)
                if let newer { await newer.value }
                try failureReleased(engine)
            }
            try cleanupCheck(ble.requests.count >= oldRequests, "request log unexpectedly reset")
            await finishTimers(ble, engine)
            cleanupCases.append("timer_invalidated_" + change)
        }
        do {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            ble.holdNextPageOne = true
            ble.flashClock.advance(3_500_000_000)
            try await settle { ble.heldReply != nil }
            guard let (continuation, payload) = ble.heldReply else { fatalError("held page missing") }
            ble.heldReply = nil
            ble.state = .idle; ble.deviceFlags = 0x48; ble.diagPatched = false; ble.state = .ready
            try await settle { engine.status?.flags == 0x48 && refreshedCount(ble) == 1 && !engine.isFinishingFlash }
            continuation.resume(returning: payload); await drain()
            try cleanupCheck(engine.status?.flags == 0x48 && !engine.r79Unlocked && refreshedCount(ble) == 1,
                             "late success refresh confirmed the old snapshot or duplicated success")
            await finishTimers(ble, engine)
            cleanupCases.append("success_old_read_late_new_ready")
        }
        for readPath in ["retry_after_failed_auto_read", "ordinary_read_overlaps_delay"] {
            let (ble, engine) = try await flashPeer()
            await engine.flash(); try await timersStarted(ble)
            if readPath == "retry_after_failed_auto_read" {
                ble.failReads = true
                ble.flashClock.advance(3_500_000_000)
                try await settle { engine.otaMessage.contains("状态未同步") && !engine.isFinishingFlash }
                ble.failReads = false
            }
            ble.deviceFlags = 0x42; ble.diagPatched = false; ble.holdNextPageOne = true
            let reading = Task { await engine.readState() }
            try await settle { ble.heldReply != nil }
            if readPath == "ordinary_read_overlaps_delay" {
                ble.flashClock.advance(3_500_000_000); await drain()
            }
            try resumePage(ble)
            let complete = await reading.value
            try cleanupCheck(complete && engine.status?.flags == 0x42 && refreshedCount(ble) == 1,
                             "complete manual/overlapping read did not end reboot wait")
            let reason = engine.otaMessage
            ble.flashClock.advance(180_000_000_000); await drain()
            try cleanupCheck(engine.otaMessage == reason && !engine.otaFailed && !engine.isFinishingFlash,
                             "old watchdog overwrote a successful public refresh")
            await finishTimers(ble, engine)
            cleanupCases.append(readPath)
        }
        print("AUTO_FLASH_CLEANUP_REGRESSION_OK cases=\(cleanupCases.count) assertions=\(cleanupAssertions) scenarios=\(cleanupCases.joined(separator: ","))")
    }

    // Independent oracle: expand bytes into Boolean cells instead of reusing production masks/helpers.
    static func referenceRawTarget(_ flags: UInt8, mask: UInt8, on: Bool) -> UInt8? {
        guard mask != 0 else { return nil }
        let opensAP = mask & 0x01 != 0
        let opensEAP = mask & 0x20 != 0
        if on && opensAP && opensEAP { return nil }
        var cells = (0..<8).map { (Int(flags) / (1 << $0)) % 2 == 1 }
        let selected = (0..<8).map { (Int(mask) / (1 << $0)) % 2 == 1 }
        for index in 0..<8 where selected[index] { cells[index] = on }
        if on && opensAP { cells[5] = false }
        if on && opensEAP { cells[0] = false }
        if cells[0] && cells[5] { return nil }
        return UInt8(cells.enumerated().reduce(0) { $0 + ($1.element ? 1 << $1.offset : 0) })
    }

    static func referenceNamedTarget(_ flags: UInt8, _ key: String, on: Bool) -> UInt8? {
        let bits = ["AP_293": 0, "TLSSC_3FD": 1, "DND": 2, "GOG": 3,
                    "GOG_GATE": 4, "EAP": 5, "SUMMON": 6]
        guard let bit = bits[key] else { return nil }
        return referenceRawTarget(flags, mask: UInt8(1 << bit), on: key == "GOG" ? !on : on)
    }

    static var switchRulesAssertions = 0
    static func rulesCheck(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        switchRulesAssertions += 1
        if !condition() { throw XTBLEError.unexpected("switch rules: " + message) }
    }

    static func settingFrameCount(_ ble: XiaoteBoxBLE) -> Int {
        ble.requests.filter { frame in
            guard let info = XTFrame.inspect(frame) else { return false }
            return (info.cmd == 0x82 && info.sub == 0x01)
                || (info.cmd == 0x90 && info.sub == 0x00 && info.gateBytes.count == 6
                    && info.gateBytes[5] & 0x30 == 0x20)
        }.count
    }

    static func switchSuccessCount(_ ble: XiaoteBoxBLE) -> Int {
        ble.logs.filter { $0.contains("回读一致") || $0.contains("全部关闭完成") }.count
    }

    static var operationFeedbackAssertions = 0
    static func feedbackCheck(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        operationFeedbackAssertions += 1
        if !condition() { throw XTBLEError.unexpected("operation feedback: " + message) }
    }

    static func operationFeedbackRegression() async throws {
        var cases: [String] = []
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0x08 }
            await engine.toggle("AP_293")
            guard case let .success(message)? = engine.switchFeedback["AP_293"] else {
                throw XTBLEError.unexpected("operation feedback: successful toggle did not publish success")
            }
            try feedbackCheck(!message.isEmpty && !engine.switchFeedback["AP_293"]!.isFailure,
                              "successful toggle lost its verified message")
            await engine.allOff()
            guard case .success(_) = engine.bulkSwitchFeedback else {
                throw XTBLEError.unexpected("operation feedback: successful allOff did not publish success")
            }
            try feedbackCheck(ble.deviceFlags == 0x08 && engine.flags == 0x08,
                              "successful allOff changed the preserved mode bit")
            let refreshed = await engine.readState()
            try feedbackCheck(refreshed, "ordinary successful read returned false")
            guard case .success(_) = engine.stateFeedback else {
                throw XTBLEError.unexpected("operation feedback: successful read did not publish success")
            }
            cases.append("success_read_toggle_alloff")
        }
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0x08; $0.ignoreWrites = true }
            await engine.toggle("AP_293")
            guard case let .failure(message)? = engine.switchFeedback["AP_293"] else {
                throw XTBLEError.unexpected("operation feedback: mismatched readback did not publish failure")
            }
            try feedbackCheck(message.contains("回读"), "mismatched readback omitted its reason")
            try feedbackCheck(ble.deviceFlags == 0x08 && engine.flags == 0x08,
                              "mismatched readback leaked intended flags")
            cases.append("readback_mismatch")
        }
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0x08 }
            ble.failReads = true
            let read = await engine.readState()
            try feedbackCheck(!read, "failed read returned success")
            guard case .failure(_) = engine.stateFeedback else {
                throw XTBLEError.unexpected("operation feedback: failed read did not publish failure")
            }
            await engine.toggle("AP_293")
            guard case .failure? = engine.switchFeedback["AP_293"] else {
                throw XTBLEError.unexpected("operation feedback: toggle read failure did not publish failure")
            }
            await engine.allOff()
            guard case .failure(_) = engine.bulkSwitchFeedback else {
                throw XTBLEError.unexpected("operation feedback: allOff read failure did not publish failure")
            }
            try feedbackCheck(ble.writes.isEmpty && engine.status == nil,
                              "read failure permitted a setting or retained confirmed state")
            cases.append("read_failure")
        }
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0x08 }
            ble.holdNextPageOne = true
            let old = Task { await engine.toggle("AP_293") }
            try await settle { ble.heldReply != nil }
            guard let (continuation, payload) = ble.heldReply else {
                throw XTBLEError.unexpected("operation feedback: old task did not suspend")
            }
            ble.heldReply = nil
            ble.state = .idle
            ble.deviceFlags = 0x08
            ble.state = .ready
            try await settle { engine.status?.flags == 0x08 && !engine.isReading }
            let fresh = Task { await engine.toggle("AP_293") }
            await fresh.value
            guard case .success? = engine.switchFeedback["AP_293"] else {
                throw XTBLEError.unexpected("operation feedback: new session did not publish success")
            }
            continuation.resume(returning: payload)
            await old.value
            try feedbackCheck(engine.flags == 0x09 && ble.deviceFlags == 0x09,
                              "late old task changed the new session snapshot")
            guard case .success? = engine.switchFeedback["AP_293"] else {
                throw XTBLEError.unexpected("operation feedback: stale task overwrote new-session success")
            }
            cases.append("stale_old_task_new_session")
        }
        print("OPERATION_FEEDBACK_REGRESSION_OK cases=\(cases.count) assertions=\(operationFeedbackAssertions) scenarios=\(cases.joined(separator: ","))")
    }

    static func switchRulesRegression() async throws {
        let keys = ["AP_293", "TLSSC_3FD", "DND", "GOG", "GOG_GATE", "EAP", "SUMMON"]
        var cases: [String] = []
        var pureTargets = 0
        for raw in 0...255 {
            let flags = UInt8(raw)
            for key in keys {
                for on in [false, true] {
                    let expected = referenceNamedTarget(flags, key, on: on)
                    let actual = XiaoteBoxEngine.switchTarget(flags, key, on: on)
                    try rulesCheck(actual == expected,
                                   "named oracle differs flags=\(raw) key=\(key) on=\(on)")
                    if let actual, let mask = XiaoteBoxEngine.flagMask(key) {
                        let pairedMask: UInt8 = on && key == "AP_293" ? 0x20 :
                            on && key == "EAP" ? 0x01 : 0
                        let preservedMask = ~(mask | pairedMask)
                        try rulesCheck(actual & preservedMask == flags & preservedMask,
                                       "named switch changed a bit outside its mutual-exclusion pair")
                        try rulesCheck(XiaoteBoxEngine.isSwitchOn(actual, key) == on,
                                       "named switch did not preserve requested logical state")
                    }
                    pureTargets += 1
                }
            }
            for mask in 0...255 {
                for on in [false, true] {
                    let expected = referenceRawTarget(flags, mask: UInt8(mask), on: on)
                    let actual = XiaoteBoxEngine.switchTarget(flags, mask: UInt8(mask), on: on)
                    try rulesCheck(actual == expected, "raw oracle differs flags=\(raw) mask=\(mask) on=\(on)")
                    if let actual {
                        let pairedMask: UInt8 = on && UInt8(mask) & 0x01 != 0 ? 0x20 :
                            on && UInt8(mask) & 0x20 != 0 ? 0x01 : 0
                        let preservedMask = ~(UInt8(mask) | pairedMask)
                        try rulesCheck(actual & preservedMask == flags & preservedMask,
                                       "raw mask changed a bit outside its mutual-exclusion pair")
                        try rulesCheck(actual & 0x21 != 0x21, "raw mask produced AP/EAP conflict")
                    }
                    pureTargets += 1
                }
            }
            // Modulo/division oracle preserves only original bit cells 3 and 4.
            let expectedOff = UInt8(((raw / 8) % 2) * 8 + ((raw / 16) % 2) * 16)
            try rulesCheck(XiaoteBoxEngine.allOffTarget(flags) == expectedOff, "allOff oracle differs flags=\(raw)")
            pureTargets += 1
            for on in [false, true] {
                try rulesCheck(XiaoteBoxEngine.switchTarget(flags, "UNKNOWN", on: on) == nil,
                               "unknown named target was accepted")
                pureTargets += 1
            }
        }
        cases.append("exhaustive_named_raw_alloff_256")

        for covert in [false, true] {
            let channel = covert ? "covert" : "v5"
            // Firmware declaration changes recognition, never the bulk-clear mask.
            for confirmed in [false, true] {
                for fresh: UInt8 in [0xFF, 0xF7, 0xEF, 0xE7] {
                    let (ble, engine) = try await connected {
                        $0.deviceFlags = 0; $0.covertAvailable = covert
                    }
                    try rulesCheck(engine.recognizedSwitchMask == 0x7F,
                                   "allOff fixture changed recognition policy")
                    try rulesCheck(engine.recognizedSwitchValue("GOG") == true,
                                   "GOG inverse-bit ON state was not recognized")
                    await engine.toggle("GOG")
                    try rulesCheck(ble.writes == [0x08] && !XiaoteBoxEngine.isSwitchOn(engine.flags, "GOG"),
                                   "GOG inverse-bit toggle did not change only bit 0x08")
                    await engine.toggle("GOG")
                    try rulesCheck(ble.writes == [0x08, 0x00] && XiaoteBoxEngine.isSwitchOn(engine.flags, "GOG"),
                                   "GOG inverse-bit reopen did not clear bit 0x08")
                    ble.deviceFlags = fresh
                    await engine.allOff()
                    let expected = fresh & 0x18
                    try rulesCheck(ble.writes == [0x08, 0x00, expected] && ble.deviceFlags == expected
                                   && engine.flags == expected && engine.intentFlags == expected,
                                   "allOff failed exact 0x18 keep mask after external change")
                    try rulesCheck(settingFrameCount(ble) == 3 && switchSuccessCount(ble) > 0,
                                   "allOff did not issue exactly one verified setting")
                    cases.append("\(channel)_alloff_\(confirmed ? "confirmed" : "base")_\(fresh)")
                }
            }

            // Enabling either side automatically closes the opposite side and verifies the readback.
            for direct in [false, true] {
                let (ble, engine) = try await connected {
                    $0.deviceFlags = 0xE8; $0.covertAvailable = covert
                }
                let steps: [(String, UInt8, Bool, UInt8)] = [
                    ("AP_293", 0x01, true, 0xC9), ("EAP", 0x20, true, 0xE8),
                    ("EAP", 0x20, false, 0xC8), ("AP_293", 0x01, true, 0xC9),
                    ("AP_293", 0x01, false, 0xC8), ("EAP", 0x20, true, 0xE8)
                ]
                var expectedWrites: [UInt8] = []
                for (key, mask, on, expected) in steps {
                    if direct { await engine.setR79Flag(mask, on: on) } else { await engine.toggle(key) }
                    expectedWrites.append(expected)
                    try rulesCheck(ble.writes == expectedWrites && engine.flags == expected
                                   && engine.intentFlags == expected && ble.deviceFlags == expected,
                                   "mutually exclusive toggle failed to close the opposite side")
                    try rulesCheck(engine.flags & 0xDE == 0xC8,
                                   "automatic opposite-close changed unrelated flags")
                    if !direct && expectedWrites.count == 1 && key == "AP_293" && on && expected == 0xC9 {
                        guard case let .success(message)? = engine.switchFeedback["AP_293"],
                              message.contains("已自动关闭 EAP 界面层级注入") else {
                            throw XTBLEError.unexpected("AP success feedback omitted automatic EAP close")
                        }
                    }
                    if !direct && expectedWrites.count == 2 && key == "EAP" && on && expected == 0xE8 {
                        guard case let .success(message)? = engine.switchFeedback["EAP"],
                              message.contains("已自动关闭 AP 自动变道") else {
                            throw XTBLEError.unexpected("EAP success feedback omitted automatic AP close")
                        }
                    }
                }
                cases.append("\(channel)_\(direct ? "raw" : "named")_auto_close_opposite")
            }

            for initial: UInt8 in [0x21, 0xA5, 0xFF] {
                let (ble, engine) = try await connected {
                    $0.deviceFlags = initial; $0.covertAvailable = covert
                }
                try rulesCheck(engine.flags == initial && engine.intentFlags == initial && ble.writes.isEmpty,
                               "initial conflict was silently normalized")
                let read = await engine.readState()
                try rulesCheck(read && engine.status?.flags == initial && engine.flags == initial
                               && settingFrameCount(ble) == 0, "read-only conflict sent a setting or normalized flags")
                let logStart = ble.logs.count
                await engine.toggle("TLSSC_3FD")
                await engine.toggle("SUMMON")
                await engine.setR79Flag(0x04, on: true)
                await engine.setR79Flag(0x04, on: false)
                await engine.setR79Flag(0x21, on: true)
                try rulesCheck(ble.writes.isEmpty && settingFrameCount(ble) == 0
                               && engine.flags == initial && engine.intentFlags == initial,
                               "unrelated or combined-0x21 operation wrote a conflict target")
                try rulesCheck(ble.logs.dropFirst(logStart).contains { $0.contains("互斥") || $0.contains("冲突") },
                               "conflict rejection did not explain the conflict")
                try rulesCheck(switchSuccessCount(ble) == 0, "rejected conflict reported success")
                await engine.toggle("AP_293")
                try rulesCheck(ble.writes == [initial & 0xFE] && engine.flags == initial & 0xFE,
                               "closing AP did not preserve EAP while resolving conflict")
                ble.deviceFlags = initial
                let reread = await engine.readState()
                try rulesCheck(reread && engine.flags == initial, "second conflict read was normalized")
                await engine.toggle("EAP")
                try rulesCheck(ble.writes.last == initial & 0xDF && engine.flags == initial & 0xDF,
                               "closing EAP did not preserve AP while resolving conflict")
                await engine.setR79Flag(0x21, on: false)
                try rulesCheck(ble.writes.last == initial & 0xDE && engine.flags == initial & 0xDE,
                               "combined AP/EAP close was rejected or lost unrelated bits")
                cases.append("\(channel)_read_conflict_\(initial)")
            }

            do {
                let (ble, engine) = try await connected { $0.deviceFlags = 0; $0.covertAvailable = covert }
                await engine.setR79Flag(0x21, on: true)
                try rulesCheck(ble.writes.isEmpty && settingFrameCount(ble) == 0 && engine.flags == 0,
                               "combined 0x21 direct API wrote from a valid initial state")
                cases.append("\(channel)_combined21_valid_state")
            }

            for direct in [false, true] {
                for mask: UInt8 in [0x01, 0x20] {
                    let (ble, engine) = try await connected { $0.deviceFlags = 0; $0.covertAvailable = covert }
                    // The displayed snapshot is clear; the device gains the opposite side and unrelated bits.
                    ble.deviceFlags = mask == 0x01 ? 0xFA : 0xDB
                    if direct { await engine.setR79Flag(mask, on: true) }
                    else { await engine.toggle(mask == 0x01 ? "AP_293" : "EAP") }
                    let freshFlags: UInt8 = mask == 0x01 ? 0xFA : 0xDB
                    let expected: UInt8 = mask == 0x01 ? 0xDB : 0xFA
                    try rulesCheck(ble.writes == [expected] && engine.flags == expected
                                   && engine.intentFlags == expected && ble.deviceFlags == expected,
                                   "fresh opposite-side state was not automatically cleared")
                    try rulesCheck(expected & 0xDE == freshFlags & 0xDE,
                                   "fresh automatic close changed unrelated bits")
                    try rulesCheck(ble.logs.contains { $0.contains("回读一致") },
                                   "fresh automatic close was not verified by readback")
                    cases.append("\(channel)_fresh_\(direct ? "raw" : "named")_\(mask)")
                }
            }

            for direct in [false, true] {
                let (ble, engine) = try await connected { $0.deviceFlags = 0; $0.covertAvailable = covert }
                ble.deviceFlags = 0xA5
                if direct { await engine.setR79Flag(0x02, on: true) }
                else { await engine.toggle("TLSSC_3FD") }
                try rulesCheck(ble.writes.isEmpty && settingFrameCount(ble) == 0
                               && engine.flags == 0xA5 && engine.intentFlags == 0xA5,
                               "external conflict appearing after the displayed snapshot allowed an unrelated setting")
                try rulesCheck(switchSuccessCount(ble) == 0
                               && ble.logs.contains { $0.contains("互斥") || $0.contains("冲突") },
                               "fresh conflict rejection reported success or omitted the conflict reason")
                cases.append("\(channel)_fresh_conflict_\(direct ? "raw" : "named")")
            }

            for operation in ["named", "raw", "allOff"] {
                for failure in ["write", "mismatch", "ack"] {
                    let (ble, engine) = try await connected {
                        $0.deviceFlags = 0xC8; $0.covertAvailable = covert
                        $0.failWrites = failure == "write"
                        $0.ignoreWrites = failure == "mismatch"
                        $0.loseWriteAck = failure == "ack"
                    }
                    if operation == "named" { await engine.toggle("AP_293") }
                    else if operation == "raw" { await engine.setR79Flag(0x01, on: true) }
                    else { await engine.allOff() }
                    let target: UInt8 = operation == "allOff" ? 0x08 : 0xC9
                    if failure == "ack" {
                        try rulesCheck(ble.writes == [target] && engine.flags == target && engine.intentFlags == target
                                       && settingFrameCount(ble) == 1 && switchSuccessCount(ble) > 0,
                                       "lost ACK skipped readback, duplicated a setting, or lost verified success")
                    } else {
                        try rulesCheck(engine.flags == 0xC8 && engine.intentFlags == 0xC8 && switchSuccessCount(ble) == 0,
                                       "failed or mismatched write reported success or leaked target state")
                        try rulesCheck(ble.writes == (failure == "write" ? [] : [target]),
                                       "write-failure fixture did not execute the intended save path")
                        try rulesCheck(ble.logs.contains { failure == "write" ? $0.contains("失败") : $0.contains("回读不一致") },
                                       "failed or mismatched write had no diagnostic")
                    }
                    cases.append("\(channel)_\(operation)_\(failure)")
                }
            }
        }
        print("SWITCH_RULES_REGRESSION_OK cases=\(cases.count) assertions=\(switchRulesAssertions) pure_targets=\(pureTargets) scenarios=\(cases.joined(separator: ","))")
    }

    static func v3FirmwareRecognition() async throws {
        let assertionStart = assertions
        var cases: [String] = []
        do {
            let engine = XiaoteBoxEngine()
            try check(engine.switchProfile == .unknown, "offline engine should not assume a firmware profile")
            try check(engine.manualSwitchProfile == nil, "offline engine started with a manual profile")
            try check(engine.recognizedSwitchMask == 0, "offline engine invented switch capabilities")
            cases.append("offline")
        }
        for covert in [false, true] {
            for initial: UInt8 in [0x00, 0x20, 0x40, 0x60, 0xD5, 0xFF] {
                let (ble, engine) = try await connected {
                    $0.deviceFlags = initial; $0.covertAvailable = covert
                    $0.reportedVersion = "MCU_V1.1.49_261105"
                }
                let before = ble.requests.count
                try check(engine.switchProfile == .standard, "V3 profile fixture is not standard")
                try check(engine.recognizedSwitchMask == 0x7F,
                          "V3 firmware profile did not recognize EAP and SUMMON after full state sync")
                try check(engine.recognizedSwitchValue("EAP") == (initial & 0x20 != 0),
                          "EAP value did not come from device readback")
                try check(engine.recognizedSwitchValue("SUMMON") == (initial & 0x40 != 0),
                          "SUMMON value did not come from device readback")
                try check(engine.recognizedSwitchValue("GOG") == XiaoteBoxEngine.isSwitchOn(engine.flags, "GOG"),
                          "V3 profile changed GOG inverse-bit state")
                try check(ble.requests.count == before && ble.writes.isEmpty && ble.deviceFlags == initial,
                          "V3 profile recognition initiated extra device work")
                engine.selectedFirmware = XiaoteBoxEngine.Firmware(id: "autopark_pending_file", label: "待刷文件",
                                                               note: "", group: "Tests", url: nil, data: [])
                try check(engine.recognizedSwitchMask == 0x7F,
                          "pending file selection changed installed device capabilities")
                var expected = initial
                var expectedWrites: [UInt8] = []
                for key in ["EAP", "EAP", "SUMMON", "SUMMON"] {
                    let desiredOn = key == "EAP" ? expected & 0x20 == 0 : expected & 0x40 == 0
                    let target = referenceNamedTarget(expected, key, on: desiredOn)
                    if let target {
                        expected = target
                        expectedWrites.append(target)
                    }
                    await engine.toggle(key)
                    try check(ble.writes == expectedWrites && engine.flags == expected,
                              "V3 toggle wrote a conflicting AP/EAP target or lost unrelated bits")
                    if target == nil {
                        try check(ble.logs.contains { $0.contains("AP 自动变道与 EAP 互斥") },
                                  "V3 AP/EAP conflict did not report feedback")
                    }
                }
                await engine.allOff()
                expected = initial & 0x18
                try check(ble.writes.last == expected && engine.flags == expected,
                          "allOff did not clear every bit except 0x08/0x10")
                try check((engine.flags & 0x18) == (initial & 0x18) && engine.flags & 0xE7 == 0,
                          "V3 allOff lost mode bits or retained EAP, SUMMON, AP, or reserved 0x80")
                cases.append("channel_\(covert ? "covert" : "v5")_flags_\(initial)")
            }
        }
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0 }
            ble.deviceFlags = 0xD5
            await engine.toggle("EAP")
            try check(ble.writes == [0xF4] && engine.flags == 0xF4
                      && ble.logs.contains { $0.contains("已自动关闭 AP 自动变道") },
                      "EAP did not automatically close the freshly-read AP bit")
            await engine.setR79Flag(0x20, on: false)
            try check(ble.writes.last == 0xD4 && engine.flags == 0xD4,
                      "direct EAP close changed AP or unrelated flags")
            ble.deviceFlags = 0xA5
            let beforeConflict = ble.writes.count
            await engine.toggle("SUMMON")
            try check(ble.writes.count == beforeConflict && engine.flags == 0xA5,
                      "SUMMON changed an existing fresh AP/EAP conflict")
            await engine.setR79Flag(0x40, on: true)
            try check(ble.writes.count == beforeConflict && engine.flags == 0xA5,
                      "direct SUMMON silently normalized an AP/EAP conflict")
            await engine.setR79Flag(0x01, on: false)
            try check(ble.writes.last == 0xA4, "closing AP did not resolve the existing conflict")
            await engine.setR79Flag(0x40, on: true)
            try check(ble.writes.last == 0xE4 && engine.flags == 0xE4, "direct SUMMON write failed")
            await engine.setR79Flag(0x60, on: false)
            try check(ble.writes.last == 0x84 && engine.flags == 0x84, "combined recognized V3 mask failed")
            let before = ble.requests.count
            await engine.setR79Flag(0x88, on: true)
            try check(ble.requests.count == before, "recognized GOG plus unknown 0x80 bit was accepted")
            cases.append("fresh_flags_and_direct_write")
        }
        do {
            let (ble, engine) = try await connected { $0.deviceFlags = 0 }
            ble.reportedVersion = "MCU_DIFFERENT_BUILD"
            await engine.toggle("EAP")
            try check(ble.writes == [0x20] && engine.flags == 0x20
                      && engine.recognizedSwitchValue("EAP") == true,
                      "version change removed V3 recognition")
            cases.append("version_change")
        }
        do {
            let (ble, engine) = try await connected()
            ble.failReads = true
            let failed = await engine.readState()
            try check(!failed && engine.status == nil && engine.recognizedSwitchMask == 0,
                      "failed state synchronization left V3 capabilities known")
            await engine.toggle("EAP")
            await engine.toggle("SUMMON")
            try check(ble.writes.isEmpty, "failed state synchronization allowed a write")
            ble.failReads = false
            ble.state = .idle
            try check(engine.recognizedSwitchMask == 0, "disconnect retained V3 capabilities")
            ble.state = .ready
            try await settle { engine.status != nil && !engine.isReading }
            try check(engine.recognizedSwitchValue("EAP") != nil && engine.recognizedSwitchValue("SUMMON") != nil
                      && engine.recognizedSwitchMask == 0x7F,
                      "reconnect did not restore V3 recognition")
            cases.append("read_failures_and_reconnect")
        }
        do {
            let (ble, engine) = try await connected()
            ble.holdNextPageOne = true
            let reading = Task { await engine.readState() }
            try await settle { ble.heldReply != nil }
            try check(engine.recognizedSwitchMask == 0 && !engine.canEditRecognizedSwitches,
                      "refresh retained V3 capabilities")
            try resumePage(ble)
            let result = await reading.value
            try check(result && engine.recognizedSwitchMask == 0x7F,
                      "same-version refresh did not restore V3 recognition")
            engine.selectedFirmware = minimumFirmware()
            engine.flashRetries = 1
            ble.failOTAInfo = true
            await engine.flash()
            try check(engine.otaState == .idle && engine.otaFailed,
                      "starting OTA failure was not released")
            cases.append("read_interlock_and_ota_reset")
        }
        do {
            let (ble, engine) = try await connected { $0.failSettings = true }
            try check(!engine.canEditRecognizedSwitches,
                      "missing covert settings left editing enabled")
            let before = ble.requests.count
            await engine.toggle("AP_293")
            await engine.allOff()
            try check(ble.requests.count == before && ble.writes.isEmpty,
                      "missing covert settings allowed a write")
            cases.append("missing_covert_settings")
        }
        print("V3_FIRMWARE_REGRESSION_OK cases=\(cases.count) assertions=\(assertions - assertionStart) scenarios=\(cases.joined(separator: ","))")
    }

    static func localCloneProfileRegression() async throws {
        var cases: [String] = []
        let startAssertions = assertions
        let caps: UInt8 = 0x88
        try check(XiaoteBoxEngine().switchProfile == .unknown,
                  "default switch profile should be unknown until firmware is read")
        try check(XiaoteBoxEngine.SwitchProfile.standard.title == "V3固件"
                  && XiaoteBoxEngine.SwitchProfile.localClone.title == "标准固件"
                  && XiaoteBoxEngine.SwitchProfile.unknown.title == "未识别",
                  "switch profile titles differ")
        cases.append("default_profile_and_titles")
        do {
            // 自动识别：标准固件 reserved 能力位 → 标准固件高级功能；基础五项始终识别。
            let ble = XiaoteBoxBLE()
            ble.deviceFlags = 0x7F
            ble.reserved = caps
            let engine = XiaoteBoxEngine(ble: ble)
            ble.state = .ready
            try await settle { engine.status != nil && !engine.isReading }
            try check(engine.manualSwitchProfile == nil && engine.switchProfile == .localClone,
                      "standard firmware capability bits did not auto-select localClone profile")
            try check(engine.recognizedSwitchMask == 0xFF,
                      "auto standard profile did not expose capability-gated advanced bits")
            try check(engine.recognizedSwitchValue("EAP") == nil
                      && engine.recognizedSwitchValue("TLSSC_331") == true,
                      "auto standard profile recognized wrong advanced bits")
            cases.append("auto_detect_standard")

            // reserved=0x00 保守回退：仅基础五项，不自动暴露 V3 高级功能；可手动选择高级方案。
            let unknownBle = XiaoteBoxBLE()
            unknownBle.deviceFlags = 0x7F
            unknownBle.reserved = 0x00
            let unknownEngine = XiaoteBoxEngine(ble: unknownBle)
            unknownBle.state = .ready
            try await settle { unknownEngine.status != nil && !unknownEngine.isReading }
            try check(unknownEngine.manualSwitchProfile == nil && unknownEngine.switchProfile == .unknown,
                      "reserved=0x00 should stay conservatively unknown")
            try check(unknownEngine.recognizedSwitchMask == 0x1F,
                      "unknown firmware should only recognize basic five switches")
            try check(unknownEngine.recognizedSwitchValue("AP_293") == true
                      && unknownEngine.recognizedSwitchValue("GOG") == false
                      && unknownEngine.recognizedSwitchValue("EAP") == nil
                      && unknownEngine.recognizedSwitchValue("TLSSC_331") == nil,
                      "unknown firmware recognition leaked advanced bits or lost basic bits")
            let beforeUnknown = unknownBle.requests.count
            await unknownEngine.toggle("EAP")
            await unknownEngine.toggle("TLSSC_331", confirmed: true)
            try check(unknownBle.requests.count == beforeUnknown && unknownBle.writes.isEmpty,
                      "unknown firmware allowed advanced switch writes")
            await unknownEngine.toggle("AP_293")
            try check(unknownBle.writes == [0x7E] && unknownEngine.flags == 0x7E,
                      "unknown firmware basic toggle touched unknown advanced bits")
            await unknownEngine.allOff()
            try check(unknownBle.writes.last == 0x78 && unknownEngine.flags == 0x78,
                      "unknown firmware allOff did not preserve unknown advanced bits")
            try check(unknownEngine.setSwitchProfile(.standard),
                      "manual V3 profile selection failed")
            try check(unknownEngine.switchProfile == .standard
                      && unknownEngine.manualSwitchProfile == .standard
                      && unknownEngine.recognizedSwitchMask == 0x7F,
                      "manual V3 profile did not expose EAP/SUMMON")
            try check(unknownEngine.useAutoSwitchProfile() && unknownEngine.switchProfile == .unknown
                      && unknownEngine.recognizedSwitchMask == 0x1F,
                      "restoring auto detection did not return to unknown basic-only mode")
            cases.append("auto_detect_conservative_unknown")
        }
        do {
            let parentOff = XiaoteBoxEngine.localCloneTarget(flags: 0x1F, extFlags: 0x01,
                                                              key: "TLSSC_331_NR", on: true)
            try check(parentOff == nil, "local clone child enabled without parent")
            let parentOn = XiaoteBoxEngine.localCloneTarget(flags: 0x3F, extFlags: 0x01,
                                                             key: "TLSSC_331_NR", on: true)
            try check(parentOn?.flags == 0x7F && parentOn?.extFlags == 0x01,
                      "local clone child enable did not preserve ext flags")
            let parentOffCascade = XiaoteBoxEngine.localCloneTarget(flags: 0x7F, extFlags: 0x01,
                                                                    key: "TLSSC_331", on: false)
            try check(parentOffCascade?.flags == 0x1F && parentOffCascade?.extFlags == 0x01,
                      "local clone parent disable did not clear dependent child")
            let gogOn = XiaoteBoxEngine.localCloneTarget(flags: 0x7F, extFlags: 0x00,
                                                         key: "GOG", on: true)
            try check(gogOn?.flags == 0x77 && gogOn?.extFlags == 0,
                      "local clone GOG inverse bit changed wrong way")
            let extOn = XiaoteBoxEngine.localCloneTarget(flags: 0x7F, extFlags: 0x00,
                                                         key: "SUMMON_R79", on: true)
            try check(extOn?.flags == 0x7F && extOn?.extFlags == 0x02,
                      "local clone ext target changed flags")
            cases.append("pure_targets")
        }
        do {
            let (ble, engine) = try await connected {
                $0.deviceFlags = 0x7F
                $0.reserved = caps
                $0.deviceExt = 0
            }
            try check(engine.switchProfile == .standard, "V3 switch profile fixture is not standard")
            try check(engine.recognizedSwitchMask == 0x7F, "V3 profile did not recognize EAP/SUMMON")
            try check(engine.recognizedSwitchValue("EAP") == true, "V3 EAP recognition changed")
            try check(engine.setSwitchProfile(.localClone), "profile switch rejected")
            try check(engine.switchProfile == .localClone, "profile switch did not apply")
            try check(engine.recognizedSwitchMask == 0xFF, "local clone capability mask wrong")
            try check(engine.recognizedSwitchValue("EAP") == nil, "local profile exposed standard EAP key")
            try check(engine.recognizedSwitchValue("TLSSC_331") == true
                      && engine.recognizedSwitchValue("TLSSC_331_NR") == true
                      && engine.recognizedSwitchValue("AB_STALKLESS") == false,
                      "local clone flag switches not decoded from flags")
            try check(engine.recognizedSwitchValue("AUTO_BLINKER") == false
                      && engine.recognizedSwitchValue("SUMMON_R79") == false,
                      "local clone ext state unexpectedly on")
            try check(engine.localCloneCapability("AUTO_BLINKER") == .supported
                      && engine.localCloneCapability("AB_STALKLESS") == .supported,
                      "local clone reported caps not recognized")
            try check(engine.setSwitchProfile(.standard), "switch back to standard failed")
            try check(engine.recognizedSwitchValue("EAP") == true && engine.recognizedSwitchMask == 0x7F,
                      "V3 profile lost EAP recognition after switching back")
            try check(ble.writes.isEmpty, "profile switch initiated a device write")
            cases.append("profile_switch_and_capability")
        }
        do {
            let (ble, engine) = try await connected {
                $0.deviceFlags = 0x00
                $0.reserved = caps
            }
            try check(engine.setSwitchProfile(.localClone), "profile switch failed")
            await engine.toggle("TLSSC_331")
            try check(ble.writes.isEmpty, "risk switch wrote without confirmation")
            guard case let .failure(message)? = engine.switchFeedback["TLSSC_331"] else {
                throw XTBLEError.unexpected("unconfirmed local risk switch did not publish failure")
            }
            try check(message.contains("确认"), "unconfirmed risk failure omitted its reason")
            await engine.toggle("TLSSC_331", confirmed: true)
            try check(ble.writes == [0x20] && engine.flags == 0x20,
                      "confirmed local parent switch did not write 0x20")
            await engine.toggle("TLSSC_331_NR")
            try check(ble.writes == [0x20, 0x60] && engine.flags == 0x60,
                      "local dependent switch did not write 0x60")
            await engine.toggle("TLSSC_331")
            try check(ble.writes.last == 0x00 && engine.flags == 0x00,
                      "disabling local parent kept dependent child")
            await engine.toggle("AUTO_BLINKER")
            try check(ble.writes.count == 3, "auto blinker wrote without confirmation")
            await engine.toggle("AUTO_BLINKER", confirmed: true)
            try check(engine.extFlags == 0x01 && ble.extWrites.last == 0x01
                      && ble.writes.last == 0x00,
                      "auto blinker did not write ext bit 0x01")
            await engine.toggle("AB_STALKLESS")
            try check(ble.writes.last == 0x80 && engine.flags == 0x80
                      && engine.extFlags == 0x01,
                      "stalkless slide did not write flags 0x80 while preserving ext")
            await engine.toggle("SUMMON_R79", confirmed: true)
            try check(engine.extFlags == 0x03 && ble.writes.last == 0x80,
                      "summon range did not write ext bit 0x02 while preserving flags")
            await engine.allOff()
            try check(ble.writes.last == 0x80 && engine.flags == 0x80
                      && engine.extFlags == 0 && ble.extWrites.last == 0x00,
                      "local allOff did not preserve 0x80 or clear ext")
            cases.append("local_toggle_and_alloff")
        }
        do {
            let (ble, engine) = try await connected {
                $0.deviceFlags = 0x7F
                $0.reserved = 0
            }
            try check(engine.setSwitchProfile(.localClone), "profile switch failed")
            try check(engine.recognizedSwitchMask == 0x1F, "unsupported caps changed base mask")
            try check(engine.localCloneCapability("TLSSC_331") == .unsupported
                      && engine.localCloneCapability("AUTO_BLINKER") == .unsupported,
                      "missing caps were not reported unsupported")
            try check(engine.recognizedSwitchValue("TLSSC_331") == nil
                      && engine.recognizedSwitchValue("AUTO_BLINKER") == nil,
                      "unsupported local switches appeared recognized")
            await engine.toggle("TLSSC_331", confirmed: true)
            try check(ble.writes.isEmpty, "unsupported advanced switch wrote")
            cases.append("capability_gate")
        }
        do {
            let (ble, engine) = try await connected {
                $0.deviceFlags = 0xFF
                $0.reserved = 0x9C
            }
            try check(engine.setSwitchProfile(.localClone), "profile switch failed")
            try check(engine.extFlags == 0x03, "local ext state not decoded")
            await engine.allOff()
            try check(ble.writes == [0x98] && engine.flags == 0x98
                      && ble.extWrites == [0] && engine.extFlags == 0,
                      "local allOff did not preserve exactly 0x98 and clear ext")
            cases.append("alloff_0x98")
        }
        print("LOCAL_CLONE_PROFILE_REGRESSION_OK cases=\(cases.count) assertions=\(assertions - startAssertions) scenarios=\(cases.joined(separator: ","))")
    }

    static func main() async throws {
        let keys = ["AP_293","TLSSC_3FD","DND","GOG","GOG_GATE","EAP","SUMMON"]
        let masks: [UInt8] = [1,2,4,8,16,32,64]
        // All byte values: positive/negative flags, independent from selected firmware.
        for raw in 0...255 {
            let flags = UInt8(raw)
            for (index, key) in keys.enumerated() {
                let expected = key == "GOG" ? flags & masks[index] == 0 : flags & masks[index] != 0
                try check(XiaoteBoxEngine.isSwitchOn(flags,key) == expected,"Engine bit table mismatch")
                try check(XTSwitch.flagOn(flags,key) == expected,"Core bit table mismatch")
                for desiredOn in [false, true] {
                    let target = referenceNamedTarget(flags, key, on: desiredOn)
                    try check(XiaoteBoxEngine.switchTarget(flags,key,on:desiredOn) == target,
                              "pure target mismatch flags=0x\(String(raw, radix: 16)) key=\(key) on=\(desiredOn) expected=\(String(describing: target)) actual=\(String(describing: XiaoteBoxEngine.switchTarget(flags,key,on:desiredOn)))")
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
                            try check(engine.recognizedSwitchMask == 0x7F,"capability policy changed with auth bits, byte order, or channel")
                            for (index, key) in keys.enumerated() {
                                let expected: Bool? = XiaoteBoxEngine.isSwitchOn(flags,key)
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
            try check(frames.map { $0.bytes } == [rx],"valid split 144/0 RX was lost")
            try check(frames.allSatisfy { $0.checksumMatches },"valid 144/0 RX checksum was reported wrong")
            guard let decoded=XTFrame.inspect(frames[0].bytes), case .success = XTSwitch.decodePage(decoded.gateBytes) else {
                throw XTBLEError.unexpected("valid 144/0 page failed decode")
            }
        }
        // 帧校验和：切分与判定必须分开，观察期不被切断，收紧后能被 identified。
        do {
            let good = XTFrame.build(0x90, 0x01, [0,0,0,0,5,9,0xA0,0x80])
            try check(XTFrame.checksumMatches(good), "builder frame failed checksum")
            try check(XTFrame.lengthIsExact(good), "builder frame reported inexact length")
            var bad = good
            bad[bad.count - 1] = good[good.count - 1] &+ 0x01
            try check(!XTFrame.checksumMatches(bad), "corrupted checksum accepted by predicate")
            let extra = good + [0x00]
            try check(!XTFrame.lengthIsExact(extra), "trailing byte accepted as exact length")
            // 观察期：必须照旧切出来并保留帧，只是标记不符。
            let demux = XTRxDemux()
            let observed = demux.feed(bad)
            try check(observed.map { $0.bytes } == [bad] && observed.first?.checksumMatches == false,
                      "observe mode dropped or misjudged a mismatched frame")
            // 硬失败：帧在 feed 阶段就能被识别为坏帧，调用方据此丢弃。
            try check(XTFrame.checksumEnforcement == .observe,
                      "checksum enforcement must stay observe until a real-device log proves clean")
        }

        // Raw inverse-bit mapping stays covered above; unknown features must not initiate device work.
        for initial: UInt8 in [0x00,0x08,0x10,0x18,0x77,0x7F,0xFF] {
            let (ble, engine)=try await connected { $0.deviceFlags=initial }
            try check(engine.setSwitchProfile(.localClone), "unknown-feature fixture profile switch failed")
            let before = ble.requests.count
            for key in ["EAP","SUMMON","UNKNOWN"] {
                try check(engine.recognizedSwitchValue(key) == nil,"unknown feature appeared confirmed")
                await engine.toggle(key)
            }
            for bit: UInt8 in [0,0x20,0x40,0x21,0x7F,0x80] {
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
            selectionEngine.selectedFirmware = XiaoteBoxEngine.Firmware(id:firmwareID,label:"待刷文件",note:"",group:"测试",url:nil,data:[])
            try check(selectionEngine.recognizedSwitchMask == 0x7F,"selected firmware changed V3 device capabilities")
            try check(selectionEngine.recognizedSwitchValue("EAP") == true
                      && selectionEngine.recognizedSwitchValue("SUMMON") == true,
                      "selected firmware changed EAP/SUMMON readback")
        }
        try check(selectionPeer.requests.count == selectionRequests && selectionPeer.writes.isEmpty
                  && selectionEngine.flags == 0x77,"firmware selection probed or changed device features")
        // All recognized controls remain writable; confirmed OFF is a valid value, not an unknown state.
        for key in ["AP_293","TLSSC_3FD","DND","GOG","GOG_GATE"] {
            let (ble, engine)=try await connected { $0.deviceFlags=0 }
            guard let mask = XiaoteBoxEngine.flagMask(key) else { fatalError("missing known feature mask") }
            let initialState = XiaoteBoxEngine.isSwitchOn(0, key)
            try check(engine.recognizedSwitchValue(key) == initialState && engine.canEditRecognizedSwitches,
                      "confirmed initial state disabled a recognized control")
            await engine.toggle(key)
            let firstState = !initialState
            try check(ble.writes == [mask] && engine.recognizedSwitchValue(key) == firstState,
                      "recognized control failed to toggle only its own bit")
            await engine.toggle(key)
            try check(ble.writes == [mask,0] && engine.recognizedSwitchValue(key) == initialState,
                      "recognized control failed to restore its initial bit state")
        }
        let (directPeer, directEngine)=try await connected { $0.deviceFlags=0xF0 }
        await directEngine.setR79Flag(0x02,on:true)
        await directEngine.setR79Flag(0x02,on:false)
        try check(directPeer.writes == [0xF2,0xF0] && directEngine.flags == 0xF0,
                  "recognized single-bit write lost unrelated bits")
        let (conflictPeer, conflictEngine)=try await connected { $0.deviceFlags=0xF0 }
        await conflictEngine.setR79Flag(0x01,on:true)
        try check(conflictPeer.writes == [0xD1] && conflictEngine.flags == 0xD1
                  && conflictPeer.logs.contains { $0.contains("已自动关闭 EAP 界面层级注入") },
                  "AP enable did not automatically clear EAP and report verified closure")
        // Preserve changes made externally since the displayed snapshot; do not flip a fresh bit blindly.
        let (peer, app)=try await connected { $0.deviceFlags=0x28 }
        peer.deviceFlags=0x4A
        await app.toggle("AP_293")
        try check(peer.writes == [0x4B] && app.flags == 0x4B,"write lost externally changed unrelated bits")
        peer.deviceFlags=0x4A
        await app.toggle("AP_293") // display was ON; fresh device already OFF: keep it OFF.
        try check(peer.writes.last == 0x4A,"write inverted the user's intended target after refresh")
        let (ignored, ignoredEngine)=try await connected { $0.deviceFlags=8; $0.ignoreWrites=true }
        await ignoredEngine.toggle("AP_293")
        try check(ignoredEngine.flags == 8 && ignoredEngine.intentFlags == 8,"write intent leaked into actual state")
        try check(ignored.logs.contains { $0.contains("回读不一致") },"mismatched readback not reported")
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
        try check(readingResult && readingEngine.recognizedSwitchMask == 0x7F,"successful refresh did not restore recognized controls")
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
            let expected = initial & 0x18
            try check(offPeer.writes == [expected] && offPeer.deviceFlags == expected
                      && offEngine.flags == expected,"allOff did not keep exactly the original 0x08/0x10 bits")
            try check((offPeer.deviceFlags & 0x18) == (initial & 0x18) && offPeer.deviceFlags & 0xE7 == 0,
                      "allOff lost a mode bit or retained an unconfirmed/reserved feature")
        }
        // An old connection's suspended response must not overwrite a new snapshot.
        let delayed=XiaoteBoxBLE(); delayed.holdNextPageOne=true
        let delayedEngine=XiaoteBoxEngine(ble:delayed)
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
        try await v3FirmwareRecognition()
        try await switchRulesRegression()
        try await localCloneProfileRegression()
        try await operationFeedbackRegression()
        try await automaticFlashCleanup()
    }
}
