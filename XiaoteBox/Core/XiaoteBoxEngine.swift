//
//  XiaoteBoxEngine.swift
//  Xiaote Box 2.0
//
//  业务层：能力判定 / 开关读写 / OTA 状态机 / 固件清单
//

import Foundation
import Combine

@MainActor
final class XiaoteBoxEngine: ObservableObject {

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

    /// 两套开关方案。位定义互相冲突，必须由用户明确选择，不能按待刷固件或版本自动推断。
    enum SwitchProfile: String, CaseIterable, Identifiable {
        case standard
        case localClone

        var id: String { rawValue }
        var title: String {
            switch self {
            case .standard: return "V3固件"
            case .localClone: return "标准固件"
            }
        }
    }

    enum SwitchCapability: Equatable {
        case unknown
        case supported
        case unsupported
    }

    // MARK: 操作反馈

    /// UI-facing outcome for reads and switch operations. The associated message is
    /// intentionally kept close to the operation so a caller can render it without
    /// parsing the diagnostic log.
    enum OperationFeedback: Equatable {
        case idle
        case working(String)
        case success(String)
        case failure(String)

        var message: String? {
            switch self {
            case .idle: return nil
            case let .working(message), let .success(message), let .failure(message): return message
            }
        }

        var isFailure: Bool {
            if case .failure = self { return true }
            return false
        }
    }

    @Published var switchFeedback: [String: OperationFeedback] = [:]
    @Published var stateFeedback: OperationFeedback = .idle
    @Published var bulkSwitchFeedback: OperationFeedback = .idle

    enum SwitchApplyResult {
        case success(String)
        case failure(String)
        case stale
    }

    /// 默认预选固件：测试版 V3（无日志版）
    static let defaultFirmwareID = "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist_gog_fix"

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

    var ble: XiaoteBoxBLE? { didSet { bind() } }

    @Published var support: Support = .unknown
    @Published var isR3b = false
    @Published var isVr4 = false
    @Published var channel: Channel = .none

    @Published var flags: UInt8 = 0
    @Published var intentFlags: UInt8 = 0
    /// 本地克隆方案的扩展状态字节（flags2）；标准方案保持 0。
    @Published var extFlags: UInt8 = 0
    @Published var intentExtFlags: UInt8 = 0
    @Published var switchProfile: SwitchProfile = .localClone
    @Published var status: XTSwitch.Status?
    // 用户对当前连接中已安装支持 EAP/召唤的专属固件的声明；与待刷文件选择分离。
    @Published var confirmedV3FirmwareVersion: String?

    var v3FirmwareConfirmed: Bool {
        guard let version = confirmedV3FirmwareVersion, let ble, ble.state == .ready else { return false }
        return version == ble.firmwareVersion
    }

    @Published var pendingSwitch: String?
    @Published var allOffBusy = false
    @Published var isReading = false
    @Published var readStage = "读取开关状态"

    /// 刷写参数：每包重试次数与包间延时
    @Published var flashRetries: Int = 8
    @Published var flashGapMs: Int = 0

    @Published var otaState: XTO.OtaState = .idle
    @Published var otaProgress: Double = 0
    @Published var otaMessage = ""
    @Published var isFinishingFlash = false
    @Published var otaFailed = false

    @Published private(set) var dangerBlocked = 0
    /// 校验和不符的接收帧计数；观察期靠它判断盒子实际校验和口径。
    @Published private(set) var checksumMismatch = 0
    /// 写缓冲区未排空的次数（`.withoutResponse` 发送时统计）；观察期只看不改时序。
    @Published private(set) var writeBackpressure = 0
    /// 最近一次 OTA 结果帧里解析到的 CRC 字段。**只记录，不作为成功条件**：
    /// 协议文档没写死这 4 字节，真机样本确认前拿它判定会把成功误报成失败。
    /// （写入点在 `XiaoteBoxEngine+OTA.swift` 的 `observeResultCRC`。）
    @Published var otaResultCRC: UInt32?
    /// 最近一次 OTA 结果帧的原始字节数，配合上面的 CRC 判断这条回报到底带没带该字段。
    @Published var otaResultPayloadLength = 0
    @Published var r79Unlocked = false

    @Published var selectedFirmware: Firmware?

    /// 随 App 打包的 11 个固件（Resources/Firmware/），启动后按目录读入
    @Published var bundledVerified = 0   // 长度/CRC32/md5t 三项都对得上的个数
    @Published var bundledFirmware: [Firmware] = []
    @Published var bundledLoaded = false

    private var bag = Set<AnyCancellable>()
    var rebootWatchdog: Task<Void, Never>?
    var rebootRefreshTask: Task<Void, Never>?
    // Internal clock injection keeps regression timers deterministic; production uses 3.5s / 180s.
    var flashSleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    var flashRequestID: UUID?
    var finishingRequestID: UUID?
    var lastPacketConfirmed = false
    var expectedRebootGeneration: UUID?
    struct RebootWait {
        let id: UUID
        let transport: XiaoteBoxBLE
        let deviceID: UUID?
        let userDisconnectGeneration: UUID
        let expectedVersion: String?
    }
    var rebootWait: RebootWait?
    var rebootWaitTransportGeneration: UUID?
    var flashUserDisconnectGeneration: UUID?

    init(ble: XiaoteBoxBLE? = nil) {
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

        ble.$checksumMismatchCount
            .assign(to: &$checksumMismatch)

        ble.$withoutResponseBackpressureCount
            .assign(to: &$writeBackpressure)
    }

    var readRequestID: UUID?
    var readTransportGeneration: UUID?
    var connectionID = UUID()
    var switchSettings: XTSwitch.Settings?
    var writeRequestID: UUID?
}
