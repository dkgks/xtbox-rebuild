//
//  XTFirmwareCatalog.swift
//  小特盒子2.0
//
//  内置固件目录：14 个 .bin 随 App 一起打包（Resources/Firmware/，folder reference 复制进 bundle）。
//  主列表 5 个（V3 固件 + 本地克隆 4 个），其余 9 个标记为归档，仅从「归档固件」入口进入。
//  元数据与内置固件清单逐项一致，
//  CRC32 口径见 XTCrc32（从偏移 256 起算），md5t 取固件头 0x25A..0x269 的 16 个 ASCII 字符。
//  自检：App 启动读入后会比对 size / crcHex / md5t，不一致会在日志里报警。
//

import Foundation

struct XTFirmwareMeta {
    let id: String
    let file: String
    let label: String
    let group: String
    let size: Int
    let crcHex: String
    let md5t: String
    let note: String
}

enum XTFirmwareCatalog {

    /// bundle 内的固件目录名（与工程里 Resources/Firmware 对应）
    static let bundleFolder = "Firmware"

    /// 展示顺序：主列表 5 个在前，归档 9 个在后；默认选中的固件见 XiaoteBoxEngine.defaultFirmwareID
    static let all: [XTFirmwareMeta] = [
        // 主列表 5 个：V3 固件 + 本地克隆 4 个
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist_gog_fix",
            file: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist_gog_fix.bin",
            label: "测试版V3",
            group: "",
            size: 54260,
            crcHex: "EE4770A5",
            md5t: "2ED8E7BAE4833F1D",
            note: "测试版，谨慎刷写，有变砖和失去保修的风险"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat",
            file: "mcu_1.1.49_dialcompat_unlocked.bin",
            label: "Model 3/Y 稳定版（已实车验收｜兼容官方表盘）",
            group: "",
            size: 61488,
            crcHex: "9D647DFD",
            md5t: "AEEFB3EECC04F21A",
            note: "适用车型：Model 3（含老款及焕新版）以及 2026 年 4 月前出厂的 Model Y（2026 年 4 月后出厂的 Model Y 及 Model YL 请选下方专用版，刷错不兼容）。包含功能：AP 自动变道、红绿灯自动启停（支持高速自动暂停）、辅助 AP 提醒与开关断电记忆；兼容官方表盘连接，盒子原有功能不受影响。说明：本固件已完成实车验收，仅供个人学习与封闭场地临时测试，不保证长期可用；如需恢复官方原版，请直接使用官方 App（或官方小程序）恢复原厂版本即可。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_yl",
            file: "mcu_1.1.49_yl_unlocked.bin",
            label: "YL / 26年4月后 Y 稳定版（已实车验收｜兼容官方表盘）",
            group: "",
            size: 61828,
            crcHex: "17256BA7",
            md5t: "1CED328A9DCBEEAC",
            note: "适用车型：Model YL 以及 2026 年 4 月后出厂的新款 Model Y（需配套对应线束；Model 3 及更早批次 Model Y 请选上方标准版，刷错不兼容）。包含与标准版一致的辅助功能，并针对该批次车型的车内总线通信架构完成专项适配；兼容官方表盘连接，盒子原有功能不受影响，刷机时无需额外选车型。说明：本固件已完成实车验收，仅供个人学习与封闭场地临时测试，不保证长期可用；如需恢复官方原版，请直接使用官方 App（或官方小程序）恢复原厂版本即可。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_egg",
            file: "mcu_1.1.49_dialcompat_egg.bin",
            label: "Model 3/Y 稳定版 · 彩蛋版（256 帧｜彩蛋解锁）",
            group: "",
            size: 65388,
            crcHex: "6C490D96",
            md5t: "DC4A7C2E6AD8FBD0",
            note: "彩蛋解锁版，已在克隆站点内置；65388 字节 / 256 帧。适用车型：Model 3（含老款及焕新版）以及 2026 年 4 月前出厂的 Model Y（2026 年 4 月后出厂的 Model Y 及 Model YL 请选下方专用版，刷错不兼容）。包含功能：AP 自动变道、红绿灯自动启停（支持高速自动暂停）、辅助 AP 提醒与开关断电记忆；兼容官方表盘连接，盒子原有功能不受影响。说明：本固件已完成实车验收，仅供个人学习与封闭场地临时测试，不保证长期可用；如需恢复官方原版，请直接使用官方 App（或官方小程序）恢复原厂版本即可。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_yl_egg",
            file: "mcu_1.1.49_yl_egg.bin",
            label: "YL / 26年4月后 Y 稳定版 · 彩蛋版（255 帧｜彩蛋解锁）",
            group: "",
            size: 65072,
            crcHex: "A8F9D507",
            md5t: "E2BF7C82F32660F6",
            note: "彩蛋解锁版，已在克隆站点内置；65072 字节 / 255 帧。适用车型：Model YL 以及 2026 年 4 月后出厂的新款 Model Y（需配套对应线束；Model 3 及更早批次 Model Y 请选上方标准版，刷错不兼容）。包含与标准版一致的辅助功能，并针对该批次车型的车内总线通信架构完成专项适配；兼容官方表盘连接，盒子原有功能不受影响，刷机时无需额外选车型。说明：本固件已完成实车验收，仅供个人学习与封闭场地临时测试，不保证长期可用；如需恢复官方原版，请直接使用官方 App（或官方小程序）恢复原厂版本即可。"
        ),
        // 归档 9 个（仅从「归档固件」入口进入）
        XTFirmwareMeta(
            id: "archive_mcu_1.1.49_dialcompat",
            file: "mcu_1.1.49_dialcompat.bin",
            label: "稳定版·表盘兼容（保留官方版本号 1.1.49｜支持官方表盘连接｜已实车验证）",
            group: "归档",
            size: 53816,
            crcHex: "4FF374E3",
            md5t: "D86F5188700A0F6F",
            note: "保留官方表盘连接能力的稳定版，包含打灯变道，红绿灯自动停车"
        ),
        XTFirmwareMeta(
            id: "A1_stock_1.1.49",
            file: "A1_stock_1.1.49.bin",
            label: "官方原版 1.1.49（回退出入口｜刷出问题刷回它｜不带 AP 免打扰）",
            group: "归档",
            size: 48572,
            crcHex: "0BF2721F",
            md5t: "030788716432B472",
            note: "官方原版固件，完全未改动。任何问题都可以刷回这一版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist",
            file: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist.bin",
            label: "测试版V1",
            group: "归档",
            size: 54196,
            crcHex: "8B50253D",
            md5t: "FB33E585476CCBC7",
            note: "测试版，谨慎刷写，有变砖和失去保修的风险"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_eap",
            file: "mcu_1.1.49_dialcompat_eap.bin",
            label: "★ 实验版·表盘兼容 + EAP/召唤（保留官方表盘｜基于测试版｜未实车验证）",
            group: "归档",
            size: 54140,
            crcHex: "342266BE",
            md5t: "DE873A76FEFB07AF",
            note: "在「表盘兼容测试版（dialcompat）」基础上单点补丁：只改一处跳转，其余字节逐字节保留，原有功能（官方表盘/蓝牙/转向灯/0x293/0x3C2/0x238）完全不变。补丁在 0x3FD 帧「已构建完整、即将发送」处拦截：开启召唤 EU 解锁 + EAP 界面，以及 TLSSC 红绿灯、绿灯直行、FSD 激活。其它帧 ID 一律不改。出问题刷「回滚备份」版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_autopark",
            file: "mcu_1.1.49_dialcompat_autopark.bin",
            label: "★ 实验版·表盘兼容 + 自动泊车（保留官方表盘｜基于测试版｜泊车时自动停手）",
            group: "归档",
            size: 54528,
            crcHex: "4387C520",
            md5t: "1FCD5F8809F24872",
            note: "基于「表盘兼容测试版（dialcompat）」的自动泊车版。改动集中在文件尾新增的补丁段与若干挂钩点，无悬空跳转。核心是泊车状态门控：识别到「泊车中」时各挂钩点主动停手——发帧类直接返回不发送，状态写入类改为不写或写 0；另接入泊车状态帧。注意：该帧属 HW4 车身/泊车帧，若本车不是 HW4 则门控不会触发（不影响其它功能）。未实车验证。注：映像头也随之重算过。包数 213，挂钩点与补丁代码分处文件中段与末包；本机已确认 CRC 不过不跳转，刷失败重刷即可。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable",
            file: "mcu_1.1.49_vr4e_stable.bin",
            label: "稳定版（0x293/红绿灯/免打扰已实车验收｜0x238 高速门控待实车验证｜无法连接官方表盘）",
            group: "归档",
            size: 54640,
            crcHex: "0C27A49F",
            md5t: "17E16C2816131F71",
            note: "VR4B-E 协议 v5.1 稳定版，无法连接官方表盘。已实车验收：自动变道、红绿灯启停、免打扰、断电持久化。不含 EAP/召唤位改写。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable_eap",
            file: "mcu_1.1.49_vr4e_stable_eap.bin",
            label: "★ 实验版·稳定版 + EAP/召唤（无法连官方表盘｜基于稳定版｜未实车验证）",
            group: "归档",
            size: 54964,
            crcHex: "D2B9B2D2",
            md5t: "2715AD258069E405",
            note: "在「稳定版（vr4e_stable）」基础上单点补丁：只改一处跳转，其余字节逐字节保留，原有功能（官方表盘/蓝牙/转向灯/0x293/0x3C2/0x238）完全不变。补丁在 0x3FD 帧「已构建完整、即将发送」处拦截：开启召唤 EU 解锁 + EAP 界面，以及 TLSSC 红绿灯、绿灯直行、FSD 激活。其它帧 ID 一律不改。出问题刷「回滚备份」版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_rollback",
            file: "mcu_1.1.49_dialcompat_rollback.bin",
            label: "回滚备份·表盘兼容测试版（实验版出问题刷这个｜与测试版内容相同）",
            group: "归档",
            size: 53816,
            crcHex: "4FF374E3",
            md5t: "D86F5188700A0F6F",
            note: "与「测试版·表盘兼容」逐字节相同，单独备份防止误删。刷了实验版后要恢复原状，刷这个。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable_rollback",
            file: "mcu_1.1.49_vr4e_stable_rollback.bin",
            label: "回滚备份·稳定版（实验版出问题刷这个｜与稳定版内容相同）",
            group: "归档",
            size: 54640,
            crcHex: "0C27A49F",
            md5t: "17E16C2816131F71",
            note: "与「稳定版」逐字节相同，单独备份防止误删。刷了实验版后要恢复原状，刷这个。"
        )
    ]

    static var active: [XTFirmwareMeta] { all.filter { $0.group != "归档" } }
    static var archived: [XTFirmwareMeta] { all.filter { $0.group == "归档" } }

    static func meta(id: String) -> XTFirmwareMeta? {
        all.first { $0.id == id }
    }

    /// 找 bundle 里的固件文件。
    /// folder reference 一般落在 Bundle/Firmware/ 下；某些打包方式会被拍平到根目录，两处都试。
    static func fileURL(for meta: XTFirmwareMeta) -> URL? {
        let bundle = Bundle.main
        let name = (meta.file as NSString).deletingPathExtension
        var candidates: [URL?] = [
            bundle.url(forResource: name, withExtension: "bin", subdirectory: bundleFolder),
            bundle.url(forResource: meta.file, withExtension: nil, subdirectory: bundleFolder),
            bundle.url(forResource: name, withExtension: "bin"),
            bundle.url(forResource: meta.file, withExtension: nil),
            bundle.bundleURL.appendingPathComponent(bundleFolder).appendingPathComponent(meta.file)
        ]
        for c in candidates {
            guard let c else { continue }
            if FileManager.default.fileExists(atPath: c.path) { return c }
        }
        return nil
    }

    static func data(for meta: XTFirmwareMeta) -> [UInt8]? {
        guard let url = fileURL(for: meta), let d = try? Data(contentsOf: url), !d.isEmpty else { return nil }
        return [UInt8](d)
    }
}

// MARK: - 圆形表盘 UI 固件（离线内置）

enum XTDialVariant: String, CaseIterable, Identifiable {
    case huarui = "A"
    case hancai = "B"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .huarui: return "华锐"
        case .hancai: return "瀚彩"
        }
    }

    /// 版本串识别标记（参考官方 otaList：包含 HUAR → A，包含 HANC → B）。
    var matchToken: String {
        switch self {
        case .huarui: return "HUAR"
        case .hancai: return "HANC"
        }
    }
}

struct XTDialFirmwareMeta {
    let variant: XTDialVariant
    let file: String
    let version: String
    let size: Int
    let sha256: String
    let note: String
}

enum XTDialFirmwareCatalog {

    /// bundle 内的圆形表盘固件目录名（与工程里 Resources/DialFirmware 对应）
    static let bundleFolder = "DialFirmware"

    /// 固件来自网络公开收集的 A（HUARN）/ B（HANCN）两条记录，随 App 离线打包。
    static let all: [XTDialFirmwareMeta] = [
        XTDialFirmwareMeta(
            variant: .huarui,
            file: "dial_huarui_HUARN_20250612.bin",
            version: "HUARN_20250612",
            size: 5_853_472,
            sha256: "39d457538cb395d8c97ddd3eaa2fb19f88c4e8bfd54ca3bef8dcdda4c2310f86",
            note: "新增手机仪表盘协议支持"
        ),
        XTDialFirmwareMeta(
            variant: .hancai,
            file: "dial_hancai_HANCN_20250612.bin",
            version: "HANCN_20250612",
            size: 5_853_808,
            sha256: "fe601f1be7e2fc3606f728b8ac8793d1b65cedcb7dc07d915a691f2cae8c729f",
            note: "新增手机仪表盘协议支持"
        )
    ]

    static func meta(for variant: XTDialVariant) -> XTDialFirmwareMeta? {
        all.first { $0.variant == variant }
    }

    /// 参考官方 otaList：版本串包含 HUAR → A（华锐），包含 HANC → B（瀚彩）。
    static func variant(forVersion version: String) -> XTDialVariant? {
        let value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return XTDialVariant.allCases.first { value.contains($0.matchToken) }
    }

    /// 设备当前版本与内置固件的关系。内置固件只代表「本软件内置最新固件」，不宣称高于设备版本。
    enum VersionRelation {
        case same, deviceOlder, deviceNewer, unknown
    }

    static func relation(deviceVersion: String, bundledVersion: String) -> VersionRelation {
        let device = deviceVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !device.isEmpty else { return .unknown }
        if device == bundledVersion { return .same }
        guard let deviceDate = versionDate(device),
              let bundledDate = versionDate(bundledVersion) else { return .unknown }
        if deviceDate < bundledDate { return .deviceOlder }
        if deviceDate > bundledDate { return .deviceNewer }
        return .same
    }

    private static func versionDate(_ version: String) -> Int? {
        guard let suffix = version.split(separator: "_").last,
              (6...8).contains(suffix.count),
              let value = Int(suffix) else { return nil }
        return value
    }

    /// 找 bundle 里的圆形表盘固件文件（folder reference 或拍平到根目录都兼容）。
    static func fileURL(for meta: XTDialFirmwareMeta) -> URL? {
        let bundle = Bundle.main
        let candidates: [URL?] = [
            bundle.url(forResource: meta.file, withExtension: nil, subdirectory: bundleFolder),
            bundle.url(forResource: meta.file, withExtension: nil)
        ]
        for c in candidates {
            guard let c else { continue }
            if FileManager.default.fileExists(atPath: c.path) { return c }
        }
        return nil
    }
}
