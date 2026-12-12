//
//  XTFirmwareCatalog.swift
//  小特盒子2.0
//
//  内置固件目录：12 个 .bin 随 App 一起打包（Resources/Firmware/，folder reference 复制进 bundle）。
//  元数据与 XT盒子刷写台工作台 web/fw/manifest.json 的 saved[] 逐项一致，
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

    /// 展示顺序：能直接用的在前，回滚备份在后
    static let all: [XTFirmwareMeta] = [
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_unlocked",
            file: "mcu_1.1.49_dialcompat_unlocked.bin",
            label: "★★ 解锁版·新版稳定（无需激活）｜3/Y｜官方表盘兼容｜AP自动变道+红绿灯",
            group: "解锁版",
            size: 61248,
            crcHex: "169EA02E",
            md5t: "676F63B63DE55FCF",
            note: "这是新版稳定固件的【解锁版】：在官方原样固件基础上做了单点处理，使其不再需要联网激活——页面开关不再灰、开关能真正写进 NVM、CAN 注入生效。效果=新版官方全部功能（AP 自动变道 / 红绿灯启停含高速自动暂停）照常可用。★ 与官方原样版功能一致，区别仅在于跳过激活校验。未实车验证，刷前留回滚。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat",
            file: "mcu_1.1.49_dialcompat.bin",
            label: "稳定版·表盘兼容（保留官方版本号 1.1.49｜支持官方表盘连接｜已实车验证）",
            group: "稳定版",
            size: 53816,
            crcHex: "4FF374E3",
            md5t: "D86F5188700A0F6F",
            note: "保留官方表盘连接能力的稳定版，包含打灯变道，红绿灯自动停车"
        ),
        XTFirmwareMeta(
            id: "A1_stock_1.1.49",
            file: "A1_stock_1.1.49.bin",
            label: "官方原版 1.1.49（回退出入口｜刷出问题刷回它｜不带 AP 免打扰）",
            group: "官方原版",
            size: 48572,
            crcHex: "0BF2721F",
            md5t: "030788716432B472",
            note: "官方原版固件，完全未改动。任何问题都可以刷回这一版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_1130_eap331_log_persist_gog_fix",
            file: "mcu_1.1.49_dialcompat_1130_eap331_log_persist_gog_fix.bin",
            label: "测试版V3+日志",
            group: "测试版",
            size: 54404,
            crcHex: "93B2A32C",
            md5t: "0CBD1A251F653F02",
            note: "在测试版V3基础上加装调试日志通道；页面「设备调试日志」面板可看固件内部状态（flags/钩子命中/mux/层级）。其余补丁完全相同。谨慎刷写。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist_gog_fix",
            file: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist_gog_fix.bin",
            label: "测试版V3",
            group: "测试版",
            size: 54260,
            crcHex: "EE4770A5",
            md5t: "2ED8E7BAE4833F1D",
            note: "测试版，谨慎刷写，有变砖和失去保修的风险"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist",
            file: "mcu_1.1.49_dialcompat_1130_eap331_nolog_persist.bin",
            label: "测试版V1",
            group: "测试版",
            size: 54196,
            crcHex: "8B50253D",
            md5t: "FB33E585476CCBC7",
            note: "测试版，谨慎刷写，有变砖和失去保修的风险"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_eap",
            file: "mcu_1.1.49_dialcompat_eap.bin",
            label: "★ 实验版·表盘兼容 + EAP/召唤（保留官方表盘｜基于测试版｜未实车验证）",
            group: "实验版",
            size: 54140,
            crcHex: "342266BE",
            md5t: "DE873A76FEFB07AF",
            note: "在「表盘兼容测试版（dialcompat）」基础上单点补丁：只改一处跳转，其余字节逐字节保留，原有功能（官方表盘/蓝牙/转向灯/0x293/0x3C2/0x238）完全不变。补丁在 0x3FD 帧「已构建完整、即将发送」处拦截：开启召唤 EU 解锁 + EAP 界面，以及 TLSSC 红绿灯、绿灯直行、FSD 激活。其它帧 ID 一律不改。出问题刷「回滚备份」版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_autopark",
            file: "mcu_1.1.49_dialcompat_autopark.bin",
            label: "★ 实验版·表盘兼容 + 自动泊车（保留官方表盘｜基于测试版｜泊车时自动停手）",
            group: "其他",
            size: 54528,
            crcHex: "4387C520",
            md5t: "1FCD5F8809F24872",
            note: "基于「表盘兼容测试版（dialcompat）」的自动泊车版。改动集中在文件尾新增的补丁段与若干挂钩点，无悬空跳转。核心是泊车状态门控：识别到「泊车中」时各挂钩点主动停手——发帧类直接返回不发送，状态写入类改为不写或写 0；另接入泊车状态帧。注意：该帧属 HW4 车身/泊车帧，若本车不是 HW4 则门控不会触发（不影响其它功能）。未实车验证。注：映像头也随之重算过。包数 213，挂钩点与补丁代码分处文件中段与末包；本机已确认 CRC 不过不跳转，刷失败重刷即可。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable",
            file: "mcu_1.1.49_vr4e_stable.bin",
            label: "稳定版（0x293/红绿灯/免打扰已实车验收｜0x238 高速门控待实车验证｜无法连接官方表盘）",
            group: "稳定版",
            size: 54640,
            crcHex: "0C27A49F",
            md5t: "17E16C2816131F71",
            note: "VR4B-E 协议 v5.1 稳定版，无法连接官方表盘。已实车验收：自动变道、红绿灯启停、免打扰、断电持久化。不含 EAP/召唤位改写。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable_eap",
            file: "mcu_1.1.49_vr4e_stable_eap.bin",
            label: "★ 实验版·稳定版 + EAP/召唤（无法连官方表盘｜基于稳定版｜未实车验证）",
            group: "实验版",
            size: 54964,
            crcHex: "D2B9B2D2",
            md5t: "2715AD258069E405",
            note: "在「稳定版（vr4e_stable）」基础上单点补丁：只改一处跳转，其余字节逐字节保留，原有功能（官方表盘/蓝牙/转向灯/0x293/0x3C2/0x238）完全不变。补丁在 0x3FD 帧「已构建完整、即将发送」处拦截：开启召唤 EU 解锁 + EAP 界面，以及 TLSSC 红绿灯、绿灯直行、FSD 激活。其它帧 ID 一律不改。出问题刷「回滚备份」版。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_dialcompat_rollback",
            file: "mcu_1.1.49_dialcompat_rollback.bin",
            label: "回滚备份·表盘兼容测试版（实验版出问题刷这个｜与测试版内容相同）",
            group: "回滚备份",
            size: 53816,
            crcHex: "4FF374E3",
            md5t: "D86F5188700A0F6F",
            note: "与「测试版·表盘兼容」逐字节相同，单独备份防止误删。刷了实验版后要恢复原状，刷这个。"
        ),
        XTFirmwareMeta(
            id: "mcu_1.1.49_vr4e_stable_rollback",
            file: "mcu_1.1.49_vr4e_stable_rollback.bin",
            label: "回滚备份·稳定版（实验版出问题刷这个｜与稳定版内容相同）",
            group: "回滚备份",
            size: 54640,
            crcHex: "0C27A49F",
            md5t: "17E16C2816131F71",
            note: "与「稳定版」逐字节相同，单独备份防止误删。刷了实验版后要恢复原状，刷这个。"
        )
    ]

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
