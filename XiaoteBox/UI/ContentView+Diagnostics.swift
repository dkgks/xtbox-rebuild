//
//  ContentView+Diagnostics.swift
//  小特盒子2.0 · build26
//  分区：诊断页、本机固件扫描与删除、文件导入、日志复制与导出。
//

import SwiftUI
import Foundation
import UIKit

extension ContentView {
    // MARK: - Diagnostics

    var diagnosticsSection: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: "盒子回报", badge: engine.status == nil ? "未同步" : "已同步") {
                    Text("只显示已经读到的数据；“未读取”不代表设备异常。")
                        .font(.callout).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    diagnosticRow("连接状态", value: ble.state.text)
                    diagnosticRow("状态同步", value: engine.status == nil ? "未同步" : "已同步")
                    diagnosticRow("读取通道", value: diagnosticChannelText)
                    diagnosticRow("固件 flags", value: engine.status == nil ? "未读取" : String(format: "0x%02X", engine.flags))
                    diagnosticRow("固件 reserved", value: engine.status.map { String(format: "0x%02X", $0.reserved) } ?? "未读取")
                    diagnosticRow("3FD 设位计数", value: engine.status.map { "\($0.inj3fdSet)" } ?? "未读取")
                    diagnosticRow("3FD 清位计数", value: engine.status.map { "\($0.inj3fdClear)" } ?? "未读取")
                    Text("计数来自盒子状态页，用于观察回读结果，不代表车辆功能已经通过实车验证。")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Card(title: "通信通道", badge: diagnosticChannelText) {
                    diagnosticRow("144/0 隐道分页", value: engine.channel == .covert ? "当前通道" : "未使用")
                    diagnosticRow("v5 / 0x82 分页", value: engine.channel == .v5 ? "当前通道" : "未使用")
                    Text("收发通道来自当前连接的实际状态读取。")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Card(title: "App 本地记录", badge: "本机") {
                    diagnosticRow("保存指令被 App 拦截", value: "\(engine.dangerBlocked) 次")
                    detailRow("最近拦截详情", value: ble.lastDangerBlockedDetail.isEmpty ? "无" : ble.lastDangerBlockedDetail)
                    diagnosticRow("接收帧校验和不符", value: "\(engine.checksumMismatch) 次")
                    diagnosticRow("校验和策略", value: XTFrame.isChecksumVerified ? "硬失败（丢帧）" : "观察（告警放行）")
                    diagnosticRow("写缓冲区未排空", value: "\(engine.writeBackpressure) 次")
                    diagnosticRow("上次结果帧 CRC", value: otaResultCRCText)
                    Text("这是本机的指令检查计数，不是盒子上报的诊断数据。")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Card(title: "扩展诊断") {
                    DisclosureGroup(isExpanded: $showExtendedDiagnostics) {
                        VStack(alignment: .leading, spacing: 12) {
                            detailRow("D1 固件调试帧", value: "未读取")
                            detailRow("0x370 EPAS 数据", value: "未读取")
                            Text("当前版本尚未接入这些扩展字段；未读取的数据不会以 0 代替。")
                                .font(.footnote).foregroundStyle(Theme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 10)
                    } label: {
                        Text("未接入的扩展字段").font(.callout).foregroundStyle(Theme.dim)
                    }
                    .tint(Theme.accent)
                    .accessibilityIdentifier("diagnostics.extended")
                }
                diagnosticsLogEntry
            }
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.bg.ignoresSafeArea())
        .accessibilityIdentifier("diagnostics.list")
    }

    @ViewBuilder
    private func diagnosticRow(_ title: String, value: String) -> some View {
        if typeSize.isAccessibilitySize {
            detailRow(title, value: value)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.footnote).foregroundStyle(Theme.dim)
                Spacer(minLength: 8)
                Text(value).font(.callout.monospaced()).foregroundStyle(Theme.textBody)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var diagnosticsLogEntry: some View {
        let count = ble.logStore.entries.count
        let rawCount = min(200, ble.logStore.diagnosticLines.count)
        return NavigationLink(destination: runtimeLogPage) {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.body.weight(.medium)).foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text("查看运行日志")
                        .font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                    Text("关键事件 \(count) 条 · 原始记录 \(rawCount) 条")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.dim)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous)
                .stroke(Theme.line.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel("查看运行日志，关键事件 \(count) 条")
        .accessibilityIdentifier("diagnostics.open.logs")
    }

    private var diagnosticChannelText: String {
        guard ble.state == .ready else { return "未连接" }
        switch engine.channel {
        case .v5: return "v5 / 0x82"
        case .covert: return "144/0"
        case .none: return engine.isReading ? engine.readStage : "未确认"
        }
    }

    /// 结果帧 CRC 的展示口径：明确区分「还没刷过」「刷过但这帧没带 CRC」「带了」。
    /// 这一行是观察期的取证入口，等真机样本攒够再决定要不要把它变成成功条件。
    private var otaResultCRCText: String {
        if let crc = engine.otaResultCRC {
            return String(format: "0x%08X（仅记录）", crc)
        }
        if engine.otaResultPayloadLength > 0 {
            return "未附带（\(engine.otaResultPayloadLength) 字节）"
        }
        return "未回报"
    }

    /// 扫 App 自己的 Documents / Inbox：Finder 文件共享、或「文件」App 里拖进来的 .bin
    func scanLocalFirmware() {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let d = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(d)
            dirs.append(d.appendingPathComponent("Inbox", isDirectory: true))
        }
        var out: [URL] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir,
                                                          includingPropertiesForKeys: [.fileSizeKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for u in items where ["bin", "fw", "img"].contains(u.pathExtension.lowercased()) {
                out.append(u)
            }
        }
        localFirmware = out.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    #if DEBUG
    /// 仅 UI 测试使用：带 `-UITestSeedLocalFirmware` 启动参数时，往 Documents 放一个假固件，
    /// 用来验收「本机文件」的删除入口。Release 构建里整段不编译。
    func seedLocalFirmwareForUITest() {
        guard ProcessInfo.processInfo.arguments.contains("-UITestSeedLocalFirmware") else { return }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let target = docs.appendingPathComponent("ui-test-local.bin")
        guard !FileManager.default.fileExists(atPath: target.path) else { return }
        try? Data(repeating: 0x5A, count: 4096).write(to: target, options: .atomic)
    }

    /// 仅 UI 测试使用：把 App **实际拿到**的 dynamicTypeSize 暴露成一个可读的无障碍元素。
    ///
    /// 启动参数 `-UIPreferredContentSizeCategoryName` 只是向系统「请求」一个字号，
    /// 系统有没有真的应用，只有读回 App 自己的 environment 才有结论。
    /// 元素固定 1×1 且不挡点击，除了无障碍树以外不产生任何可见影响。
    var uiTestTypeSizeProbe: some View {
        Text(typeSize.uiTestName)
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .accessibilityHidden(false)
            .accessibilityIdentifier("uiTest.dynamicTypeSize")
            .accessibilityLabel(typeSize.uiTestName)
            .allowsHitTesting(false)
    }
    #endif

    #if !DEBUG
    /// Release 构建里探针整段不编译，这里只留一个空视图占位，保证 body 里的 overlay 写法不变。
    var uiTestTypeSizeProbe: some View { EmptyView() }
    #endif

    /// 删掉本机导入的固件文件：同名的 Documents / Inbox 副本一起清掉，再刷新列表
    func deleteLocalFirmware(_ url: URL) {
        guard !otaBusy else {
            localDeleteErrorMessage = "正在刷写固件，等盒子重连后再删文件。"
            showLocalDeleteError = true
            return
        }
        let name = url.lastPathComponent
        let targets = localFirmware.filter { $0.lastPathComponent == name }
        let toRemove = targets.isEmpty ? [url] : targets
        var removed = 0
        var lastError: String?
        for target in toRemove {
            do {
                try FileManager.default.removeItem(at: target)
                removed += 1
            } catch {
                lastError = error.localizedDescription
            }
        }
        if removed == 0 {
            let detail = lastError ?? "未知错误"
            localDeleteErrorMessage = "删不掉 \(name)：\(detail)"
            showLocalDeleteError = true
            ble.log("⚠️ 删除本机固件失败：\(name) · \(detail)")
            scanLocalFirmware()
            return
        }
        if engine.selectedFirmware?.url?.lastPathComponent == name {
            engine.selectedFirmware = nil
        }
        scanLocalFirmware()
        localDeleteMessage = "已删除本机文件：\(name)（共 \(removed) 份）"
        ble.log("🗑️ 已删除本机固件：\(name) · \(removed) 份")
    }

    func load(_ url: URL) {
        guard !otaBusy else {
            importErrorMessage = "正在刷写固件，请等待盒子重连后再选择新文件。"
            showImportError = true
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var bytes = try? Data(contentsOf: url)
        if bytes == nil {
            // 就地打开失败时，把文件复制到临时目录再读一次（绕过 some provider 的读取限制）
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: tmp)
            if (try? FileManager.default.copyItem(at: url, to: tmp)) != nil {
                bytes = try? Data(contentsOf: tmp)
            }
        }
        guard let data = bytes else {
            ble.log("⚠️ 读不到这个文件：\(url.lastPathComponent)")
            ble.log("   如果它在 iCloud 里，先在「文件」App 里下载到本机再选一次。")
            importErrorMessage = "读不到 \(url.lastPathComponent)。如果文件在 iCloud，请先在「文件」App 里下载到本机，再重新选择。"
            showImportError = true
            return
        }
        guard !data.isEmpty else {
            ble.log("⚠️ 文件是空的：\(url.lastPathComponent)")
            importErrorMessage = "\(url.lastPathComponent) 是空文件，请重新下载完整固件后再选择。"
            showImportError = true
            return
        }
        let fw = XiaoteBoxEngine.firmware(fromFile: url, data: data)
        engine.selectedFirmware = fw
        if sheet == .selection { sheet = nil }
        ble.log("已选择本地固件：\(url.lastPathComponent) · \(fw.size) 字节")
        ble.log("  CRC \(fw.crcHex) · md5t \(fw.md5t)")
    }

    func copyLog() {
        #if canImport(UIKit)
        // 与导出共用完整缓冲区及截断说明；只写剪贴板，不读取已有内容。
        UIPasteboard.general.string = ble.logStore.exportText
        hasCopiedLog = true
        #endif
    }

    func exportLog() {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "XiaoteBox-log-\(f.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try ble.logStore.exportText.write(to: url, atomically: true, encoding: .utf8)
            shareURL = url
            present(.share)
            ble.log("已导出诊断：\(name)")
        } catch {
            shareURL = nil
            if sheet == .share { sheet = nil }
            ble.log("日志导出失败：\(error.localizedDescription)")
            logExportErrorMessage = "诊断日志未保存，请检查手机可用存储空间后重试。\n\(error.localizedDescription)"
            showLogExportError = true
        }
    }
}

#if DEBUG
/// 仅 UI 测试使用：把 DynamicTypeSize 翻成可断言、可读日志的稳定短名。
///
/// 系统没给 `DynamicTypeSize` 提供 `description`，而 UI 测试必须能把「请求的字号」和
/// 「App 实际拿到的字号」逐字比对。这里按 `allCases` 的声明顺序取名，不写 switch：
/// 少一个 switch 就少一次「枚举是不是 frozen、要不要 @unknown default」的编译分歧。
/// 顺序与大小关系一致（xSmall → accessibility5 递增），但测试只认名字，不依赖大小比较。
extension DynamicTypeSize {
    private static let uiTestNames = [
        "xSmall", "small", "medium", "large", "xLarge", "xxLarge", "xxxLarge",
        "accessibility1", "accessibility2", "accessibility3", "accessibility4", "accessibility5",
    ]

    var uiTestName: String {
        guard let index = DynamicTypeSize.allCases.firstIndex(of: self),
              index < DynamicTypeSize.uiTestNames.count else {
            // 系统新增了字号：宁可让用例红（读数是 unknown），也不要静默按旧名字通过。
            return "unknown"
        }
        return DynamicTypeSize.uiTestNames[index]
    }
}
#endif
