//
//  XiaoteBoxBLE.swift
//  Xiaote Box 2.0
//
//  Web Bluetooth 那一层的原生对应物：设备过滤、GATT 发现、订阅、串行写队列、请求-应答
//

import Foundation
import CoreBluetooth
import Combine

// MARK: - 连接状态

enum XTConnState: Equatable {
    case idle
    case bluetoothOff
    case unauthorized
    case unsupported
    case scanning
    case connecting
    case discovering
    case ready
    case failed(String)

    var text: String {
        switch self {
        case .idle:        return "未连接"
        case .bluetoothOff: return "蓝牙未开启"
        case .unauthorized: return "蓝牙权限被拒绝"
        case .unsupported:  return "本机不支持 BLE"
        case .scanning:     return "正在搜索盒子…"
        case .connecting:   return "正在连接…"
        case .discovering:  return "正在读取服务…"
        case .ready:        return "已连接"
        case let .failed(m): return m
        }
    }
}

// MARK: - 错误

enum XTBLEError: LocalizedError {
    case notReady
    case timeout
    case unexpected(String)
    case writeFailed
    case disconnected

    var errorDescription: String? {
        switch self {
        case .notReady:        return "未连接盒子"
        case .timeout:         return "写入超时，请靠近盒子重试"
        case let .unexpected(m): return m
        case .writeFailed:     return "写入失败"
        case .disconnected:    return "连接已断开"
        }
    }
}

// MARK: - 一次性 continuation

final class XTCont<T> {
    private var cont: CheckedContinuation<T, Error>?

    init(_ c: CheckedContinuation<T, Error>) { cont = c }

    func resume(_ r: Result<T, Error>) {
        guard let c = cont else { return }
        cont = nil
        c.resume(with: r)
    }
}

// MARK: - 串行写队列

enum XTWriteRoute {
    case data
    case ota
}

final class XTWriteQueue {

    private var items: [(Data, XTWriteRoute, (Result<Void, Error>) -> Void)] = []
    private var currentToken: Int?
    private var tokenSeed = 0
    private(set) var busy = false
    /// 当前在飞 token，供 BLE 回调对齐
    private(set) var lastToken: Int = -1

    func enqueue(_ data: Data, route: XTWriteRoute = .data,
                 completion: @escaping (Result<Void, Error>) -> Void) {
        items.append((data, route, completion))
        pump()
    }

    /// 由上层实际写 BLE 时调用，拿到 token
    func nextToken() -> Int? {
        tokenSeed += 1
        currentToken = tokenSeed
        lastToken = tokenSeed
        return currentToken
    }

    func didFinishCurrent(token: Int, result: Result<Void, Error>) {
        guard token == currentToken else { return }
        currentToken = nil
        var cb: ((Result<Void, Error>) -> Void)?
        if !items.isEmpty { cb = items.removeFirst().2 }
        busy = !items.isEmpty
        cb?(result)
        pump()
    }

    func reset(error: Error) {
        let pending = items
        items.removeAll()
        currentToken = nil
        busy = false
        for (_, _, cb) in pending { cb(.failure(error)) }
    }

    var onNeedSend: ((Data, XTWriteRoute, Int) -> Void)?
    var pendingCount: Int { items.count }

    private func pump() {
        guard currentToken == nil, let head = items.first else { return }
        guard let token = nextToken() else { return }
        busy = true
        onNeedSend?(head.0, head.1, token)
    }
}

// MARK: - BLE 主类

final class XiaoteBoxBLE: NSObject, ObservableObject {

    // 对外状态
    @Published private(set) var state: XTConnState = .idle
    @Published private(set) var deviceName: String = ""
    @Published private(set) var firmwareVersion: String = ""
    @Published private(set) var maxWriteLength: Int = 20
    @Published private(set) var logStore = XTLogStore()
    /// 保留旧调用入口；详细数据与中文关键事件在 logStore 中独立保存。
    var logLines: [String] { logStore.diagnosticLines }
    @Published private(set) var dangerSeenCount: Int = 0
    @Published private(set) var dangerBlockedCount: Int = 0
    /// 最近一次被危险帧守卫拦下的帧摘要，供诊断页定位原因。
    @Published private(set) var lastDangerBlockedDetail: String = ""
    /// 校验和不符的接收帧数。观察期靠它判断盒子实际口径是否与本地一致；
    /// 切到硬失败后，这里统计的是被丢弃的帧数。详见 `XTFrame.ChecksumEnforcement`。
    @Published private(set) var checksumMismatchCount: Int = 0
    /// `.withoutResponse` 发送时「系统写缓冲区还没排空」的次数。
    /// 只用于判断固定 0.02s 续发节奏是否偏快；不参与任何成功判定，也不改发送时序。
    @Published private(set) var withoutResponseBackpressureCount: Int = 0

    /// 自动收尾用连接代次隔离旧请求；主动断开另有独立代次，禁止延时任务重新拉起连接。
    private(set) var connectionGeneration = UUID()
    private(set) var userDisconnectGeneration = UUID()
    var connectedDeviceID: UUID? { peripheral?.identifier }

    /// 隐道（改造固件）是否已确认过
    var covertConfirmed = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var chars: [String: CBCharacteristic] = [:]
    private var notifyChars: [CBCharacteristic] = []
    private var pendingCharacteristicServices = Set<ObjectIdentifier>()
    private var pendingNotifyChars = Set<ObjectIdentifier>()
    private var servicesDiscovered = false
    private let demux = XTRxDemux()
    private let writeQueue = XTWriteQueue()

    private var waiters: [String: [(id: Int, cb: (Result<[UInt8], Error>) -> Void)]] = [:]
    private var waiterSeed = 0
    private var chunkRemaining: [Data] = []
    private var chunkChar: CBCharacteristic?
    private var chunkToken: Int?
    private var activeWriteToken: Int?
    private var activeWriteChar: CBCharacteristic?
    private var activeWriteType: CBCharacteristicWriteType = .withoutResponse
    private var wantReconnect = false
    private var reconnectTask: Task<Void, Never>?
    private var discoverStart: Date?
    private var seenNames: [String] = []
    private var pendingScan = false
    private var scanRequestID = UUID()
    private var userDisconnected = false
    private var rescanTries = 0
    private var skipLogged = 0

    private let serviceData = CBUUID(string: XTO.uuidData)
    private let serviceOTA  = CBUUID(string: XTO.uuidOTA)
    private let serviceNUS  = CBUUID(string: XTO.uuidNUS)
    private var knownServices: [CBUUID] {
        [serviceData, serviceOTA, serviceNUS,
         CBUUID(string: XTO.uuidDataWrite), CBUUID(string: XTO.uuidOTAWrite),
         CBUUID(string: XTO.uuidNUSRX)]
    }

    override init() {
        super.init()
        writeQueue.onNeedSend = { [weak self] data, route, token in
            self?.write(data, route: route, token: token)
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: 日志

    func log(_ s: String) {
        // 全 App 唯一汇流点：先按原样进 XTLogStore（行为零改动），再旁路一份进 Apple 统一日志。
        // 旁路只加 sink，不做过滤、折叠或格式化，两条通道互不影响；
        // 隐私判定与理由见 Core/XTDeviceLog.swift 的 privacy 注释。
        logStore.append(s)
        XTDeviceLog.emit(s)
    }

    /// 引擎读到版本号后回填，供界面与简洁日志展示。
    func updateFirmwareVersion(_ v: String) {
        let changed = firmwareVersion != v
        firmwareVersion = v
        if changed, !v.isEmpty { log("盒子固件版本：\(v)") }
    }

    // MARK: 扫描 / 断开

    func startScan() {
        userDisconnected = false
        connectionGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        scanRequestID = UUID()
        let requestID = scanRequestID
        pendingScan = true
        guard central.state == .poweredOn else {
            switch central.state {
            case .poweredOff:    state = .bluetoothOff
            case .unauthorized:  state = .unauthorized
            case .unsupported:   state = .unsupported
            default:             state = .idle
            }
            return
        }
        pendingScan = false
        state = .scanning
        log("开始搜索 XiaoteBox…（全设备扫描，按名字过滤）")
        seenNames.removeAll()
        skipLogged = 0
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        // 8 秒还没连上就把"为啥没搜到"写进日志，省得瞎猜
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.state == .scanning, self.scanRequestID == requestID else { return }
            self.central.stopScan()
            self.state = .failed("没找到小特盒子")
            self.log("⚠️ 8 秒没搜到 XiaoteBox：确认盒子已上电、别被另一台手机占着、距离 3 米内；扫描到的设备名已列在上面")
            self.log("已扫到的设备：\(self.seenNames.isEmpty ? "（一个都没有，蓝牙可能被系统限制）" : self.seenNames.joined(separator: "、"))")
        }
    }

    func disconnect() {
        userDisconnected = true
        userDisconnectGeneration = UUID()
        scanRequestID = UUID()
        pendingScan = false
        central.stopScan()
        wantReconnect = false
        reconnectTask?.cancel()
        if let p = peripheral {
            log("已请求断开盒子连接")
            central.cancelPeripheralConnection(p)
        }
        cleanupConnection()
    }

    func wantReconnectAfterOTA() {
        guard !userDisconnected, state != .ready, state != .scanning,
              state != .connecting, state != .discovering else { return }
        wantReconnect = true
        scheduleReconnect()
    }

    // MARK: 私有：连接

    private func connect(_ p: CBPeripheral) {
        connectionGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting
        log("正在连接 \(p.name ?? "盒子")…")
        central.connect(p, options: nil)
    }

    private func cleanupConnection() {
        connectionGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        chars.removeAll()
        notifyChars.removeAll()
        pendingCharacteristicServices.removeAll()
        pendingNotifyChars.removeAll()
        servicesDiscovered = false
        chunkRemaining.removeAll()
        chunkChar = nil
        chunkToken = nil
        activeWriteToken = nil
        activeWriteChar = nil
        demux.reset()
        writeQueue.reset(error: XTBLEError.disconnected)
        failAllWaiters(XTBLEError.disconnected)
        peripheral = nil
        state = .idle
    }

    private func failAllWaiters(_ e: Error) {
        let all = waiters
        waiters.removeAll()
        var failed = Set<Int>()
        for (_, list) in all {
            for w in list where failed.insert(w.id).inserted { w.cb(.failure(e)) }
        }
    }

    /// 断开/失败后自动重扫，最多 5 次；成功连上就清零
    private func rescanSoon(after seconds: Double) {
        guard !wantReconnect, !userDisconnected else { return } // OTA 重连与用户主动断开另行处理
        guard rescanTries < 5 else {
            log("自动重扫已停（连续 5 次没连上）：点「选择盒子并连接」再试")
            return
        }
        rescanTries += 1
        let requestID = scanRequestID
        let generation = connectionGeneration
        let disconnectGeneration = userDisconnectGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.userDisconnected, !self.wantReconnect,
                  self.connectionGeneration == generation,
                  self.userDisconnectGeneration == disconnectGeneration,
                  self.scanRequestID == requestID, self.state != .ready,
                  self.state != .scanning, self.state != .connecting,
                  self.state != .discovering else { return }
            self.startScan()
        }
    }

    private func scheduleReconnect() {
        guard wantReconnect, !userDisconnected, state != .ready,
              state != .scanning, state != .connecting, state != .discovering else { return }
        reconnectTask?.cancel()
        let generation = connectionGeneration
        let disconnectGeneration = userDisconnectGeneration
        let requestID = scanRequestID
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.wantReconnect, !self.userDisconnected,
                      self.connectionGeneration == generation,
                      self.userDisconnectGeneration == disconnectGeneration,
                      self.scanRequestID == requestID, self.state != .ready,
                      self.state != .scanning, self.state != .connecting,
                      self.state != .discovering else { return }
                self.log("尝试重新连接…")
                self.startScan()
            }
        }
    }

    private func finishDiscoveryIfPossible() {
        guard state == .discovering, servicesDiscovered,
              pendingCharacteristicServices.isEmpty, pendingNotifyChars.isEmpty else { return }
        let need = [XTO.uuidDataWrite, XTO.uuidDataNotify]
        let hasData = need.allSatisfy { chars[$0] != nil }
        guard hasData else {
            let got = chars.keys.sorted().joined(separator: "、")
            log("⚠️ 还没对上数据通道，已发现特征：\(got.isEmpty ? "（空）" : got)")
            return
        }
        guard chars[XTO.uuidDataNotify]?.isNotifying == true else {
            state = .failed("数据通知订阅失败，请重新连接")
            log("数据通知尚未订阅，暂缓读取状态")
            return
        }
        let hasOTA = chars[XTO.uuidOTAWrite] != nil || chars[XTO.uuidNUSRX] != nil
        wantReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        state = .ready
        rescanTries = 0
        deviceName = peripheral?.name ?? ""
        log("服务与通知就绪，单次写入上限 \(maxWriteLength) 字节")
        if !hasOTA {
            log("⚠️ 没发现 OTA 写入特征：能读状态/开关，但刷固件会失败（固件可能不是改造版）")
        }
    }

    private func preferredWriteChar(route: XTWriteRoute) -> CBCharacteristic? {
        let ids = route == .ota
            ? [XTO.uuidOTAWrite, XTO.uuidDataWrite, XTO.uuidNUSRX]
            : [XTO.uuidDataWrite, XTO.uuidNUSRX, XTO.uuidOTAWrite]
        return ids.compactMap { chars[$0] }.first {
            $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
        }
    }

    // MARK: 写

    private func write(_ data: Data, route: XTWriteRoute, token: Int) {
        guard let p = peripheral, let ch = preferredWriteChar(route: route) else {
            writeQueue.didFinishCurrent(token: token, result: .failure(XTBLEError.notReady))
            return
        }
        let type: CBCharacteristicWriteType = ch.properties.contains(.writeWithoutResponse)
            ? .withoutResponse : .withResponse
        let size = max(1, p.maximumWriteValueLength(for: type))
        activeWriteToken = token
        activeWriteChar = ch
        activeWriteType = type
        if data.count <= size {
            noteWriteBufferPressure(p)
            p.writeValue(data, for: ch, type: type)
            if type == .withoutResponse {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                    self?.finishWrite(token: token, result: .success(()))
                }
            }
        } else {
            chunkRemaining = stride(from: 0, to: data.count, by: size).map {
                data.subdata(in: $0..<min($0 + size, data.count))
            }
            chunkChar = ch
            chunkToken = token
            sendNextChunk()
        }
    }

    private func sendNextChunk() {
        guard let token = chunkToken, activeWriteToken == token else { return }
        guard let p = peripheral, let ch = chunkChar else {
            finishChunks(.failure(XTBLEError.disconnected))
            return
        }
        guard !chunkRemaining.isEmpty else {
            finishChunks(.success(()))
            return
        }
        let head = chunkRemaining.removeFirst()
        noteWriteBufferPressure(p)
        p.writeValue(head, for: ch, type: activeWriteType)
        if activeWriteType == .withoutResponse {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, self.chunkToken == token else { return }
                self.sendNextChunk()
            }
        }
        // withResponse 分包由 didWriteValueFor 的确认推进。
    }

    /// 观察期探针：`.withoutResponse` 分包按固定 0.02s 节奏推进，不看链路是否吃得下。
    ///
    /// `canSendWriteWithoutResponse == false` 就是「系统写缓冲区还满着」的官方信号；
    /// 这里**只计数、只记日志**，绝不改变发送时序 —— 改成按 backpressure 推进属于
    /// 真实时序改动，要先有真机压测数据（日志里这条计数）才能判断值不值得动。
    private func noteWriteBufferPressure(_ p: CBPeripheral) {
        guard activeWriteType == .withoutResponse,
              !p.canSendWriteWithoutResponse else { return }
        withoutResponseBackpressureCount += 1
        if withoutResponseBackpressureCount <= 5 || withoutResponseBackpressureCount % 50 == 0 {
            log("⚠️ 写缓冲区仍未排空（第 \(withoutResponseBackpressureCount) 次），"
                + "固定 0.02s 续发可能比链路快；仅记录，暂不改发送时序")
        }
    }

    private func finishChunks(_ result: Result<Void, Error>) {
        guard let token = chunkToken else { return }
        chunkToken = nil
        chunkChar = nil
        chunkRemaining.removeAll()
        finishWrite(token: token, result: result)
    }

    private func finishWrite(token: Int, result: Result<Void, Error>) {
        guard activeWriteToken == token else { return }
        activeWriteToken = nil
        activeWriteChar = nil
        writeQueue.didFinishCurrent(token: token, result: result)
    }

    // MARK: 请求-应答

    @MainActor
    func request(frame: [UInt8], expect: [(UInt8, UInt8)], timeoutMs: Int = 3000) async throws -> [UInt8] {
        guard state == .ready, peripheral != nil else { throw XTBLEError.notReady }
        guard let inspected = XTFrame.inspect(frame) else {
            throw XTBLEError.unexpected("发送帧格式错误")
        }
        // 保存指令门禁只检查 TX；RX 状态页的相同偏移承载 rsv，而非 gate。
        if XTFrame.isDangerousSaveBox(frame) {
            dangerSeenCount += 1
            dangerBlockedCount += 1
            let gate: UInt8 = inspected.gateBytes.count > 5 ? inspected.gateBytes[5] : 0
            let detail = String(format: "cmd=0x%02X sub=0x%02X len=%d gate=0x%02X",
                                inspected.cmd, inspected.sub, inspected.len, gate)
            lastDangerBlockedDetail = detail
            log("危险帧守卫拦下 TX 144/0（\(detail)）")
            throw XTBLEError.unexpected("保存指令已被门禁拦截")
        }
        let route: XTWriteRoute = inspected.cmd == XTO.Cmd.ota.rawValue ? .ota : .data
        let pairs = expect.isEmpty ? [(UInt8(0x00), UInt8(0x00))] : expect
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[UInt8], Error>) in
            waiterSeed += 1
            let id = waiterSeed
            let once = XTCont(cont)
            let handler: (Result<[UInt8], Error>) -> Void = { [weak self] result in
                self?.dropWaiters(id: id)
                once.resume(result)
            }
            // 先注册，再调用可同步发出通知的写队列。
            for e in pairs {
                let key = "\(e.0):\(e.1)"
                if waiters[key]?.contains(where: { $0.id == id }) != true {
                    waiters[key, default: []].append((id, handler))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(50, timeoutMs))) {
                handler(.failure(XTBLEError.timeout))
            }
            log("TX \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")
            writeQueue.enqueue(Data(frame), route: route) { result in
                if case let .failure(error) = result { handler(.failure(error)) }
            }
        }
    }

    private func dropWaiters(id: Int) {
        for k in Array(waiters.keys) {
            let kept = waiters[k, default: []].filter { $0.id != id }
            waiters[k] = kept.isEmpty ? nil : kept
        }
    }

    private func resolve(cmd: UInt8, sub: UInt8, payload: [UInt8]) {
        let key = "\(cmd):\(sub)"
        guard let head = waiters[key]?.first else { return }
        // handler 清除全部备用 key，避免旧 waiter 吞掉后续请求的应答。
        head.cb(.success(payload))
    }

    private func handleNotification(_ data: Data) {
        let bytes = [UInt8](data)
        for cut in demux.feed(bytes) {
            let frame = cut.bytes
            // 观察期：只告警放行，拿到真机口径后再切硬失败。
            // 硬失败时这里直接 continue，帧不再进入任何解析分支。
            if !cut.checksumMatches {
                checksumMismatchCount += 1
                if XTFrame.isChecksumVerified {
                    log("⚠️ 校验和不符，已丢弃：期望 \(String(format: "%02X", XTFrame.computedChecksum(of: frame)))，"
                        + "实际 \(String(format: "%02X", XTFrame.declaredChecksum(of: frame) ?? 0x00))"
                        + " · \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")
                    continue
                }
                if checksumMismatchCount <= 20 {
                    log("⚠️ 校验和不符但仍放行（\(checksumMismatchCount))：期望 "
                        + "\(String(format: "%02X", XTFrame.computedChecksum(of: frame)))，实际 "
                        + "\(String(format: "%02X", XTFrame.declaredChecksum(of: frame) ?? 0x00))"
                        + " · \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")
                } else if checksumMismatchCount == 21 {
                    log("⚠️ 校验和不符继续出现，暂停逐帧告警，仅累计计数（诊断页可查）")
                }
            }
            guard let ins = XTFrame.inspect(frame) else { continue }
            log("RX \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")
            // 接收帧交给调用方按页帧 / ACK / 授权应答协议解码。
            resolve(cmd: ins.cmd, sub: ins.sub, payload: ins.gateBytes)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension XiaoteBoxBLE: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            state = .idle
            if pendingScan { pendingScan = false; startScan() }
        case .poweredOff:    state = .bluetoothOff; log("蓝牙未开启，请在系统设置中打开蓝牙")
        case .unauthorized:  state = .unauthorized; log("未获得蓝牙权限，请在 设置 → 隐私 → 蓝牙 中允许本 App")
        case .unsupported:   state = .unsupported; log("本设备不支持蓝牙低功耗")
        default:             break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard state == .scanning, !userDisconnected else { return }
        let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = peripheral.name ?? local ?? ""
        let shown = name.isEmpty ? "（无名）\(peripheral.identifier.uuidString.prefix(8))" : name
        if !seenNames.contains(shown), seenNames.count < 40 { seenNames.append(shown) }

        // 连接口径：名字以 XiaoteBox 开头才认；其余一律不连（以前按"名字非空"连，会抢连耳机/手表）
        let lower = name.lowercased()
        let advSvc = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let svcHit = advSvc.contains { knownServices.contains($0) }
        guard lower.hasPrefix("xiaotebox") || lower.contains("xiaote") || svcHit else {
            if state == .scanning {
                skipLogged += 1
                if skipLogged <= 12 { log("跳过 \(shown)（RSSI \(RSSI)），不是小特盒子") }
            }
            return
        }
        log("发现设备 \(shown)（RSSI \(RSSI)）")
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !userDisconnected, self.peripheral?.identifier == peripheral.identifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        log("已连接，正在发现服务…")
        state = .discovering
        discoverStart = Date()
        // 不按 service UUID 过滤：万一固件改了服务表，按 UUID 找会一个服务都发现不到
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard !userDisconnected, self.peripheral?.identifier == peripheral.identifier else { return }
        let why = error?.localizedDescription ?? "未知"
        state = .failed("连接失败：\(why)")
        log("连接失败：\(why)")
        scheduleReconnect()
        rescanSoon(after: 2)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        log("连接已断开\(error.map { "：\($0.localizedDescription)" } ?? "")")
        cleanupConnection()
        scheduleReconnect()
        rescanSoon(after: 1)
    }
}

// MARK: - CBPeripheralDelegate

extension XiaoteBoxBLE: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !userDisconnected, self.peripheral?.identifier == peripheral.identifier else { return }
        if let error {
            state = .failed("服务发现失败：\(error.localizedDescription)")
            log("服务发现失败：\(error.localizedDescription)")
            return
        }
        let services = peripheral.services ?? []
        servicesDiscovered = true
        pendingCharacteristicServices = Set(services.map { ObjectIdentifier($0) })
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        finishDiscoveryIfPossible()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard !userDisconnected, self.peripheral?.identifier == peripheral.identifier else { return }
        pendingCharacteristicServices.remove(ObjectIdentifier(service))
        if let error { log("特征发现失败：\(error.localizedDescription)") }
        for c in service.characteristics ?? [] {
            let id = c.uuid.uuidString.lowercased()
            chars[id] = c
            let isNotifyTarget = id == XTO.uuidDataNotify || id == XTO.uuidOTANotify || id == XTO.uuidNUSTX
            if (isNotifyTarget || c.properties.contains(.notify) || c.properties.contains(.indicate)),
               !notifyChars.contains(where: { $0 === c }) {
                notifyChars.append(c)
                pendingNotifyChars.insert(ObjectIdentifier(c))
                peripheral.setNotifyValue(true, for: c)
            }
            if c.properties.contains(.writeWithoutResponse) {
                maxWriteLength = max(maxWriteLength, peripheral.maximumWriteValueLength(for: .withoutResponse))
            }
        }
        finishDiscoveryIfPossible()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard !userDisconnected, self.peripheral?.identifier == peripheral.identifier else { return }
        pendingNotifyChars.remove(ObjectIdentifier(characteristic))
        if let error { log("通知订阅失败 \(characteristic.uuid)：\(error.localizedDescription)") }
        if state == .ready, characteristic.uuid.uuidString.lowercased() == XTO.uuidDataNotify,
           !characteristic.isNotifying {
            state = .failed("数据通知已停止，请重新连接")
            log("数据通知已停止，请重新连接")
            failAllWaiters(XTBLEError.notReady)
            return
        }
        finishDiscoveryIfPossible()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, error == nil,
              let d = characteristic.value else { return }
        handleNotification(d)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier,
              let token = activeWriteToken, activeWriteChar === characteristic,
              activeWriteType == .withResponse else { return }
        if chunkToken == token {
            if let error { finishChunks(.failure(error)) }
            else { sendNextChunk() }
        } else {
            let result: Result<Void, Error> = error.map { .failure($0) } ?? .success(())
            finishWrite(token: token, result: result)
        }
    }
}
