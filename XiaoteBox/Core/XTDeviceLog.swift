//
//  XTDeviceLog.swift
//  Xiaote Box 2.0
//
//  Apple 统一日志旁路：把已经进 XTLogStore 的诊断文本，同时写一份到 os.Logger，
//  让真机排障可以直接在 Console.app 里看、可以用 `log collect --device` 抓完整归档，
//  不必再让用户手动导出 txt 再回传。
//
//  与 XTLogStore 的关系：本文件只是旁路的 sink，不改写、不替换、不影响 XTLogStore 的
//  任何既有行为——分级判定、10 秒重复折叠、200/8000 双缓冲、中文映射、exportText 输出
//  格式全部保持原样。唯一的调用点在 XiaoteBoxBLE.log(_:)，即全 App 唯一汇流处。
//
//  最低系统：iOS 15（os.Logger 自 iOS 14 起可用，本文件不依赖更高版本 API）。
//

import Foundation
import os

// MARK: - 分类

/// 粗分类，够用就好：不做业务级细分，避免 logger 数量膨胀到没人筛。
enum XTDeviceLogCategory: String {
    case info
    case ble
    /// `protocol` 是 Swift 关键字，case 名加后缀；rawValue 仍是 "protocol"，Console 里筛这个。
    case protocolFrame = "protocol"
    case flash
    case ui
}

// MARK: - 旁路

enum XTDeviceLog {

    /// 与 App bundle id 一致：Console.app 里按子系统一筛，就是这台设备上 XTBox 的全部日志。
    static let subsystem = "cn.yige5d.xt"

    // MARK: 隐私判断

    /// 结论：统一日志明确使用 `privacy: .public`，不用 os.Logger 的默认私有。
    ///
    /// 理由：
    /// 1. 这批文本本来就是给用户看的：同一份内容会显示在 App 日志面板里，并原样写进
    ///    XTLogStore.exportText 供用户主动导出/复制。统一日志只是把它换一条通道再放一遍，
    ///    没有引入新的读者，也没有提高既有的暴露面。
    /// 2. 内容类别是设备与协议诊断——BLE 字节帧（手机与自家盒子之间的协议数据）、服务/特征
    ///    UUID、RSSI、固件文件名与 CRC/md5t 校验值、开关状态回读结果；不含账号、手机号、
    ///    位置、密钥或任何凭证。
    /// 3. 唯一算得上「用户内容」的只有本地固件文件名（用户自己选的 .bin）。它已经在界面
    ///    日志里明文展示、也随 exportText 明文导出，统一日志与之同级；若按私有处理，反而会
    ///    把这个文件名在 Console 里变成 <private>，排障时正好缺最关键的一条。
    /// 4. 若用默认私有，Console.app 与 `log collect` 只会显示 <private>，必须给设备装一份
    ///    logging profile 才能还原——那等于把这次改造要解决的「真机排障只能靠用户手动导出」
    ///    原样留着，旁路完全失去意义。
    /// 5. iOS 统一日志按进程隔离：别的 App 读不到本 App 的日志，只有设备所有者
    ///    （Console.app / sysdiagnose）能看到，暴露面等于「用户自己导出的那个 txt 文件」。
    ///
    /// 维护约束：以后若有调用点要写凭证、令牌、用户输入原文之类敏感串，必须为那条通道单独
    /// 开一个带 `.private` 的入口，不许直接复用 emit(_:) 把敏感串放进 public 通道。

    // MARK: Logger 实例（每类一个；静态属性由 Swift 保证一次性原子初始化）

    private static let infoLogger = os.Logger(subsystem: subsystem,
                                              category: XTDeviceLogCategory.info.rawValue)
    private static let bleLogger = os.Logger(subsystem: subsystem,
                                             category: XTDeviceLogCategory.ble.rawValue)
    private static let protocolLogger = os.Logger(subsystem: subsystem,
                                                  category: XTDeviceLogCategory.protocolFrame.rawValue)
    private static let flashLogger = os.Logger(subsystem: subsystem,
                                               category: XTDeviceLogCategory.flash.rawValue)
    private static let uiLogger = os.Logger(subsystem: subsystem,
                                            category: XTDeviceLogCategory.ui.rawValue)

    // MARK: 唯一入口

    /// 由 XiaoteBoxBLE.log(_:) 汇流后调用。文本原样写出：不 trim、不改写、不折叠、不去重，
    /// 与 XTLogStore.diagnosticLines 里那一份逐字符一致（含行首缩进和字节帧空格）。
    /// 任意线程可调用（os.Logger 自身线程安全），不阻塞调用方。
    ///
    /// 已知取舍：统一日志对单条消息长度和每进程的动态内容总量都有配额，超长的 TX/RX 帧行
    /// 可能在 Console 里被截尾。这里是**旁路**，截断不丢原始数据——完整、无截断的那一份
    /// 始终在 XTLogStore.diagnosticLines / exportText 里，两条通道互补而非替代。
    static func emit(_ text: String) {
        // 只拿 trim 后的结果判空；真正写出去的仍是原文。
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let sink = logger(for: classify(text))
        sink.log(level: level(for: text), "\(text, privacy: .public)")
    }

    // MARK: 分类

    // 判定顺序：帧 > 界面/文件操作 > 刷写 > 蓝牙 > 其余。顺序是刻意的：帧行前缀最明确；
    // 界面操作只落在少数几条文本上，先拦下来才能让 ui 这一类有真实流量；「固件」覆盖面太宽，
    // 放在后面兜。
    private static func classify(_ text: String) -> XTDeviceLogCategory {
        if text.hasPrefix("TX ") || text.hasPrefix("RX ") { return .protocolFrame }
        if containsAny(text, uiMarkers) { return .ui }
        if containsAny(text, flashMarkers) { return .flash }
        if containsAny(text, bleMarkers) { return .ble }
        return .info
    }

    private static func logger(for category: XTDeviceLogCategory) -> os.Logger {
        switch category {
        case .info:          return infoLogger
        case .ble:           return bleLogger
        case .protocolFrame: return protocolLogger
        case .flash:         return flashLogger
        case .ui:            return uiLogger
        }
    }

    // MARK: 级别

    /// 只分两档：出问题的行用 .error，其余一律 .default。
    ///
    /// 用 .default 而不是 .debug / .info 是有意的：后两级默认不进持久化存储，只在
    /// `log stream` 实时跟随时可见，Console.app 事后翻不到，`log collect --device` 的归档
    /// 里也抓不到——那样旁路对「用户事后把日志给我」这个主诉就完全无效。.default 就是
    /// C 里的 OS_LOG_TYPE_DEFAULT，在 Console 中显示为 Notice 级别，默认落盘、进归档；
    /// 代价是一次刷写会多出几千行 TX/RX 帧，但整包也就 MB 级，而且可以单独按
    /// `category == "protocol"` 静音。出问题的行升到 .error，Console 里默认高亮、优先保留。
    ///
    /// 这里的级别与 XTLogStore 的展示分级（XTLogLevel）互不相干，只影响统一日志的可筛性。
    private static func level(for text: String) -> OSLogType {
        containsAny(text, errorMarkers) ? .error : .default
    }

    private static func containsAny(_ text: String, _ markers: [String]) -> Bool {
        markers.contains { text.contains($0) }
    }

    // MARK: 词表

    // 「❌ + 失败类词」才算错误；带 ⚠ 的行只是警告，落在 .default（Console 里是 Notice），
    // 不硬塞进 .error——否则错误级别被警告灌满，真出问题时反而不显眼。
    private static let errorMarkers = [
        "❌", "失败", "错误", "超时", "不符", "被拒", "拒绝",
        "中止", "未同步", "未获得", "未开启", "未读到", "已停止", "缺少", "空文件",
    ]

    // 刻意不含「诊断」二字：引擎里「已同步基础开关状态；扩展诊断页不参与开关判定」这类
    // 状态同步行带这个词，带上就会把它错划进 ui。界面动作只靠动作词识别。
    private static let uiMarkers = [
        "导出", "删除", "剪贴板", "文件夹", "文档目录",
    ]

    // 「文件」也归这一类：导入/读取 .bin 的行（读不到这个文件、文件是空的）没有「固件」二字，
    // 但说的就是固件文件；用户删除动作带「删除」二字，已被上面的 ui 先截走。
    private static let flashMarkers = [
        "固件", "CRC", "md5t", "bootloader", "升级模式", "刷写", "OTA",
        "数据包", "包 #", "校验", "bin", "文件",
    ]

    private static let bleMarkers = [
        "蓝牙", "连接", "搜索", "扫描", "设备", "服务", "特征", "通知",
        "订阅", "断开", "重连", "RSSI", "信号", "广播",
    ]
}
