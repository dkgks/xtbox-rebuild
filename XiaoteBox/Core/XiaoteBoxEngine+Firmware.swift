//
//  XiaoteBoxEngine+Firmware.swift
//  Xiaote Box 2.0
//
//  业务层：固件清单载入（内置固件校验与外部文件选择）
//  拆分自 XiaoteBoxEngine.swift，方法本体逐字未改；仅跨文件可见性 private → internal。
//

import Foundation

extension XiaoteBoxEngine {

    // MARK: 固件载入

    /// 读包内固件；每个都跟清单里的 size / CRC32 / md5t 对一遍，对不上就报警（防止打包串包）
    func loadBundledFirmware() {
        guard !bundledLoaded else { return }
        bundledLoaded = true
        var out: [Firmware] = []
        var verified = 0
        for meta in XTFirmwareCatalog.all {
            guard let bytes = XTFirmwareCatalog.data(for: meta) else {
                ble?.log("⚠️ 包内缺少固件：\(meta.file)")
                continue
            }
            let fw = Firmware(id: meta.id, label: meta.label, note: meta.note, group: meta.group,
                              url: XTFirmwareCatalog.fileURL(for: meta), data: bytes)
            var ok = true
            if fw.size != meta.size {
                ble?.log("⚠️ \(meta.file) 长度不符：包内 \(meta.size) / 实测 \(fw.size)")
                ok = false
            } else if fw.crcHex != meta.crcHex {
                ble?.log("⚠️ \(meta.file) CRC32 不符：清单 \(meta.crcHex) / 实测 \(fw.crcHex)")
                ok = false
            } else if fw.md5t != meta.md5t {
                ble?.log("⚠️ \(meta.file) md5t 不符：清单 \(meta.md5t) / 固件头 \(fw.md5t)")
                ok = false
            }
            if ok { verified += 1 }
            out.append(fw)
        }
        bundledFirmware = out
        bundledVerified = verified
        if out.isEmpty {
            ble?.log("⚠️ 内置固件一个都没读到，请用「从文件选择」导入 .bin")
        } else {
            var totalBytes = 0
            for fw in out { totalBytes += fw.size }
            let archived = out.filter { $0.group == "归档" }.count
            ble?.log("内置固件已载入 \(out.count) 个（主列表 \(out.count - archived) + 归档 \(archived)，\(totalBytes) 字节）· 校验通过 \(verified)/\(out.count)")
        }

        // 预选默认固件（当前为 mcu_1.1.49_dialcompat_egg）；用户没手动选过时才这样，避免覆盖他自己的选择。
        if selectedFirmware == nil,
           let def = out.first(where: { $0.id == Self.defaultFirmwareID }) {
            selectedFirmware = def
            ble?.log("默认已选：\(def.group) · \(def.label)")
            ble?.log("  \(def.size) 字节 · CRC \(def.crcHex) · md5t \(def.md5t)（可在固件页换）")
        }
    }

    func selectBundled(id: String) {
        loadBundledFirmware()
        guard let fw = bundledFirmware.first(where: { $0.id == id }) else {
            ble?.log("内置固件里没有 \(id)")
            return
        }
        guard fw.size > 0 else { ble?.log("\(fw.label) 是空文件"); return }
        selectedFirmware = fw
        ble?.log("已选择内置固件：\(fw.group) · \(fw.label)")
        ble?.log("  \(fw.size) 字节 · CRC \(fw.crcHex) · md5t \(fw.md5t)")
    }

    // MARK: - 圆形表盘 UI 固件

    private func dialVersionText(_ bytes: [UInt8]) -> String {
        let printable = bytes.filter { (0x20...0x7E).contains($0) }
        let raw = String(bytes: printable, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return "" }
        // 版本串形如 HUARN_20250612 / HANCN_20250612；只取日期后缀前的部分，
        // 避免应答里尾随的可打印校验/状态字节被拼进版本串。
        if let range = raw.range(of: #"^[A-Za-z][A-Za-z0-9_.-]*_\d{6,8}"#, options: .regularExpression) {
            return String(raw[range])
        }
        return raw
    }

    /// 新表盘协议：0xB0/0x04 查询，0xB0/0x05 返回 ASCII 版本串。
    private func queryDialVersionNew(on transport: XiaoteBoxBLE) async -> String? {
        do {
            let payload = try await transport.request(frame: XTFrame.build(0xB0, 0x04, []),
                                                       expect: [(0xB0, 0x05)],
                                                       timeoutMs: 2000)
            let text = dialVersionText(payload)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }

    /// 旧表盘协议：0xFE/0x00 内嵌 [0x2E, dataType, len, ...value, checksum]，dataType 135 查版本。
    private func queryDialVersionOld(on transport: XiaoteBoxBLE) async -> String? {
        let dataType: UInt8 = 135
        let value: [UInt8] = [0, 0]
        let inner: [UInt8] = [dataType, UInt8(value.count)] + value
        let sum = inner.reduce(0) { ($0 + Int($1)) & 0xFF }
        let checksum = UInt8((255 ^ sum) & 0xFF)
        let frame = XTFrame.build(0xFE, 0x00, [0x2E] + inner + [checksum])
        do {
            let payload = try await transport.request(frame: frame,
                                                      expect: [(0xFE, 0x00)],
                                                      timeoutMs: 2000)
            guard payload.count >= 4 else { return nil }
            let replyType = payload[1]
            guard replyType == dataType else { return nil }
            var body = Array(payload.dropFirst(3))
            if replyType != 247, !body.isEmpty { body.removeLast() }
            let text = dialVersionText(body)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }

    /// 依次尝试新、旧表盘协议读取当前表盘 UI 固件版本；失败时保留空版本让界面提供手动型号选择。
    @discardableResult
    func readDialFirmwareVersion() async -> String? {
        guard let transport = ble, transport.state == .ready else {
            dialFirmwareMessage = "连接盒子后可读取表盘版本"
            return nil
        }
        if otaState == .enteringOTA || otaState == .flashing
            || otaState == .verifying || otaState == .rebooting {
            dialFirmwareMessage = "正在刷写盒子，暂不读取表盘版本"
            return nil
        }
        if isReadingDialVersion { return nil }
        let readID = UUID()
        dialReadID = readID
        isReadingDialVersion = true
        dialFirmwareMessage = ""
        let session = connectionID
        let generation = transport.connectionGeneration
        defer { if dialReadID == readID { isReadingDialVersion = false } }

        var version: String?
        if let found = await queryDialVersionNew(on: transport), !found.isEmpty {
            version = found
        } else if let found = await queryDialVersionOld(on: transport), !found.isEmpty {
            version = found
        }
        guard isCurrentConnection(session: session, generation: generation, on: transport) else { return nil }
        if let version {
            dialFirmwareVersion = version
            dialFirmwareMessage = ""
            transport.log("圆形表盘版本：\(version)")
            return version
        }
        dialFirmwareVersion = ""
        dialFirmwareMessage = "未读取到表盘版本，请手动选择型号"
        transport.log("圆形表盘版本读取失败：请确认圆形表盘已通电并在范围内")
        return nil
    }

    static func firmware(fromFile url: URL, data: Data) -> Firmware {
        let bytes = [UInt8](data)
        let name = url.deletingPathExtension().lastPathComponent
        let label: String
        if bytes.count < 47_000 {
            label = "⚠️ 文件只有 \(bytes.count) 字节，不像 MCU 固件（正常约 47–54 KB），确认没选错？"
        } else {
            label = name
        }
        return Firmware(id: url.lastPathComponent, label: label, note: "", group: "外部文件",
                        url: url, data: bytes)
    }
}
