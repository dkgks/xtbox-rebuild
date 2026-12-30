//
//  ContentView+FirmwarePage.swift
//  小特盒子2.0 · 固件升级页（设备当前固件 + 待刷固件主卡 + 刷写确认）
//

import SwiftUI
import Foundation

extension ContentView {
    // MARK: - Firmware page

    var firmwareSection: some View {
        ScrollView {
            VStack(spacing: 16) {
                firmwareVersionRow
                firmwareMainCard
                flashWarning
                firmwareFlashCard
                homeLink(identifier: "firmware.dial.entry", title: "圆形表盘",
                         subtitle: "读取表盘版本，保存 / 分享 update.bin", symbol: "circle.dashed") {
                    dialFirmwarePage
                }
            }
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.bg.ignoresSafeArea())
        .accessibilityIdentifier("firmware.content")
    }

    private var firmwareVersionRow: some View {
        let connected = ble.state == .ready
        let version = ble.firmwareVersion.isEmpty ? "未读取" : ble.firmwareVersion
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text("设备当前固件").font(.footnote).foregroundStyle(Theme.dim)
                    firmwareVersionText(version, connected: connected)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("设备当前固件").font(.footnote).foregroundStyle(Theme.dim)
                    Spacer(minLength: 8)
                    firmwareVersionText(version, connected: connected)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func firmwareVersionText(_ version: String, connected: Bool) -> some View {
        Text(version)
            .font(.callout.monospaced().weight(.medium))
            .foregroundStyle(connected ? Theme.textBody : Theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("firmware.device-version")
    }

    private var firmwareMainCard: some View {
        let firmware = engine.selectedFirmware
        let result = firmware.map { preflight($0) } ?? FwPreflight()
        let statusBadge: String? = (otaBusy || engine.otaState != .idle || engine.otaFailed) ? otaStatusText : nil
        return Card(title: otaBusy ? "正在刷写" : "待刷固件", badge: statusBadge) {
            HStack(alignment: .center, spacing: 4) {
                Button { scanLocalFirmware(); localDeleteMessage = ""; present(.selection) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(firmware.map { fwRowText($0).title } ?? "选择一个固件")
                                .font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(firmware.map { fwSummarySubtitle($0) }
                                 ?? "内置固件离线可用，也可以导入本地文件。")
                                .font(.footnote).foregroundStyle(Theme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.accent).padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .disabled(otaBusy)
                .accessibilityLabel(firmware.map { "待刷固件：\($0.url?.lastPathComponent ?? $0.id)，\(fwRowText($0).title)" } ?? "选择固件")
                .accessibilityHint("打开内置固件和本机文件列表")
                .accessibilityIdentifier("firmware.trigger.selection")

                Button { present(.file) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "doc.badge.plus").font(.body.weight(.medium))
                        Text("导入").font(.caption2.weight(.medium))
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(RowButtonStyle())
                .foregroundStyle(Theme.accent)
                .disabled(otaBusy)
                .accessibilityLabel("导入固件文件")
                .accessibilityHint("从「文件」App 选择本地固件")
                .accessibilityIdentifier("firmware.import")
            }
            Divider().overlay(Theme.line)
            Button { present(.preflight) } label: {
                disclosureRow("预检与固件说明",
                              detail: firmware == nil ? "选择固件后自动检查，离线可用"
                                  : (result.ok ? "结构预检通过，请核对车辆与固件适配" : result.verdict),
                              symbol: result.ok ? "checkmark.shield" : "doc.text.magnifyingglass")
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("firmware.trigger.preflight")
            if firmware != nil && !result.ok {
                runtimeLogShortcut("查看预检记录", identifier: "firmware.preflight.view-logs")
            }
            Divider().overlay(Theme.line)
            Button { present(.options) } label: {
                disclosureRow("刷写参数", detail: "每包重试 \(engine.flashRetries) 次 · 包间延时 \(engine.flashGapMs) ms",
                              symbol: "slider.horizontal.3")
            }
            .buttonStyle(RowButtonStyle()).disabled(otaBusy)
            .accessibilityIdentifier("firmware.trigger.options")
        }
    }

    private var firmwareFlashCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !engine.otaMessage.isEmpty {
                StatusLabel(text: engine.otaMessage,
                            symbol: engine.otaFailed ? "exclamationmark.triangle.fill" : "info.circle",
                            color: engine.otaFailed ? Theme.err : Theme.textBody)
                    .accessibilityIdentifier("firmware.result")
                if engine.otaFailed {
                    runtimeLogShortcut("查看运行日志", identifier: "firmware.view-logs")
                }
            }
            if engine.otaState == .recovering {
                Button { Task { await engine.recoverAfterOTA() } } label: {
                    Label("重新确认盒子状态", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(ble.state != .ready || deviceOperationBusy || otaBusy)
                .accessibilityIdentifier("firmware.recover")
            }
            if otaBusy {
                ProgressView(value: engine.otaProgress).tint(Theme.accent)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: engine.otaProgress)
                    .accessibilityLabel("固件刷写进度")
            }
            Toggle(isOn: $flashAgree) {
                Text("我已核对固件与车辆适配，知晓中途断电需要重新恢复固件。")
                    .font(.callout).foregroundStyle(Theme.textBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Theme.button).disabled(otaBusy)
            .accessibilityIdentifier("firmware.consent")
            Button { Task { await engine.flash() } } label: {
                HStack(spacing: 8) {
                    if otaBusy { ProgressView().tint(.white) }
                    Text(otaBusy ? otaStatusText : "开始刷写")
                        .monospacedDigit()
                        .modifier(NumericTextTransition())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: engine.otaProgress)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(fwBlockReason != nil)
            .accessibilityIdentifier("firmware.start")
            if let reason = fwBlockReason {
                Text(reason).font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("firmware.block-reason")
            }
        }
        .padding(AppLayout.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func runtimeLogShortcut(_ title: String, identifier: String) -> some View {
        NavigationLink(destination: runtimeLogPage) {
            Label(title, systemImage: "list.bullet.rectangle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle())
        .foregroundStyle(Theme.accent)
        .accessibilityIdentifier(identifier)
    }

    private var flashWarning: some View {
        Label("刷写期间不支持中止 —— 中途断电或退出会写坏固件。请保持前台等它跑完。",
              systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(Theme.warn)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.warnBg))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.warn.opacity(0.28), lineWidth: 1))
            .accessibilityIdentifier("firmware.warning")
    }

    private var fwBlockReason: String? {
        if engine.otaState == .recovering { return "上次刷写状态未确认，请先点「重新确认盒子状态」。" }
        if otaBusy { return "正在刷写，请等待完成。" }
        if engine.isFinishingFlash { return "正在刷新设备状态…" }
        if ble.state != .ready { return "先连接盒子，再开始刷写。" }
        if deviceOperationBusy { return "正在读取或保存设置，请等待完成。" }
        guard let firmware = engine.selectedFirmware else { return "请先选择固件。" }
        if !preflight(firmware).ok { return "预检未通过，请查看详情或更换固件。" }
        if !flashAgree { return "请先核对适配并确认刷写须知。" }
        return nil
    }

    private var otaStatusText: String {
        switch engine.otaState {
        case .idle: return engine.otaFailed ? "上次未完成" : "待刷写"
        case .enteringOTA: return "准备刷写"
        case .flashing: return "刷写中 \(Int(engine.otaProgress * 100))%"
        case .verifying: return "正在校验"
        case .rebooting: return "等待重启"
        case .recovering: return "请确认状态"
        }
    }

    private func disclosureRow(_ title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.body).foregroundStyle(Theme.dim)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Theme.text)
                Text(detail).font(.footnote).foregroundStyle(Theme.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.dim).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
    }

    // MARK: - 圆形表盘 UI 固件（离线）

    var dialFirmwarePage: some View {
        DetailPage(title: "圆形表盘", backIdentifier: "firmware.dial.back") {
            ScrollView {
                VStack(spacing: 16) {
                    dialFirmwareCard
                }
                .padding(.horizontal, AppLayout.pageInset)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .accessibilityIdentifier("firmware.dial.content")
            .task(id: ble.state) {
                guard ble.state == .ready else { return }
                await engine.readDialFirmwareVersion()
            }
        }
    }

    var dialAutoVariant: XTDialVariant? {
        XTDialFirmwareCatalog.variant(forVersion: engine.dialFirmwareVersion)
    }

    var dialActiveVariant: XTDialVariant? {
        dialAutoVariant ?? dialSelectedVariant
    }

    private var dialFirmwareCard: some View {
        let current = engine.dialFirmwareVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let auto = dialAutoVariant
        let active = dialActiveVariant
        let meta = active.flatMap { XTDialFirmwareCatalog.meta(for: $0) }
        let latest = meta.map { !current.isEmpty && current == $0.version } ?? false
        return Card(title: "表盘固件", badge: dialBadge(current: current, meta: meta, latest: latest)) {
            dialVersionRow(current: current)
            if let message = dialMessageText(current: current) {
                Text(message).font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("firmware.dial.message")
            }
            if let auto {
                dialInfoRow("表盘型号", value: "\(auto.title)（\(auto.rawValue)）")
            } else if !(engine.isReadingDialVersion && current.isEmpty) {
                dialVariantSelector(current: current)
            }
            Divider().overlay(Theme.line)
            dialFirmwareDetails(current: current, meta: meta, latest: latest)
            Text("将内置固件保存或分享为 update.bin 后，按圆形仪表盘的手动更新方式（U 盘）安装。本页不会通过蓝牙刷写表盘。")
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("firmware.dial.note")
            Button { prepareDialFirmwareShare() } label: {
                Label("保存 / 分享 update.bin", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(active == nil)
            .accessibilityIdentifier("firmware.dial.share")
        }
    }

    private func dialBadge(current: String, meta: XTDialFirmwareMeta?, latest: Bool) -> String {
        if engine.isReadingDialVersion && current.isEmpty { return "读取中" }
        guard meta != nil else { return current.isEmpty ? "未读取" : "待选择" }
        if current.isEmpty { return "待读取" }
        return latest ? "已是最新" : "可更新"
    }

    private func dialMessageText(current: String) -> String? {
        if !engine.isReadingDialVersion && !engine.dialFirmwareMessage.isEmpty {
            return engine.dialFirmwareMessage
        }
        if current.isEmpty && ble.state != .ready {
            return "连接盒子后可读取表盘版本"
        }
        return nil
    }

    private func dialVersionRow(current: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("当前表盘版本").font(.footnote).foregroundStyle(Theme.dim)
                Text(engine.isReadingDialVersion ? "读取中…" : (current.isEmpty ? "未读取" : current))
                    .font(.body.monospaced())
                    .foregroundStyle(current.isEmpty ? Theme.dim : Theme.textBody)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("firmware.dial.version")
            }
            Spacer(minLength: 0)
            if engine.isReadingDialVersion {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Button {
                    Task { await engine.readDialFirmwareVersion() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(Theme.accent)
                .disabled(ble.state != .ready || otaBusy)
                .accessibilityLabel("读取表盘版本")
                .accessibilityIdentifier("firmware.dial.refresh")
            }
        }
    }

    private func dialVariantSelector(current: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current.isEmpty ? "未读取到表盘版本，请选择表盘型号："
                                 : "无法从版本识别型号，请选择表盘型号：")
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                dialVariantButton(.huarui)
                dialVariantButton(.hancai)
            }
        }
    }

    private func dialVariantButton(_ variant: XTDialVariant) -> some View {
        let selected = dialActiveVariant == variant
        return Button {
            dialSelectedVariant = variant
            AppHaptics.selection()
        } label: {
            Text("\(variant.title)（\(variant.rawValue)）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? Color.white : Theme.textBody)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Capsule().fill(selected ? Theme.button : Theme.card2))
                .overlay(Capsule().stroke(selected ? Color.clear : Theme.line.opacity(0.65), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(variant.title)（\(variant.rawValue)版）")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("firmware.dial.variant.\(variant.rawValue)")
    }

    @ViewBuilder
    private func dialInfoRow(_ title: String, value: String) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.footnote).foregroundStyle(Theme.dim)
                Text(value).font(.callout.monospaced()).foregroundStyle(Theme.textBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.footnote).foregroundStyle(Theme.dim)
                Spacer(minLength: 8)
                Text(value).font(.callout.monospaced()).foregroundStyle(Theme.textBody)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func dialFirmwareDetails(current: String, meta: XTDialFirmwareMeta?, latest: Bool) -> some View {
        if let meta {
            dialInfoRow("内置固件", value: "\(meta.variant.title) \(meta.version)")
            if latest {
                StatusLabel(text: "当前表盘版本已与内置固件一致", symbol: "checkmark.circle.fill", color: Theme.ok)
                    .accessibilityIdentifier("firmware.dial.status")
            } else if !current.isEmpty {
                StatusLabel(text: "可更新至 \(meta.version)", symbol: "arrow.down.circle.fill", color: Theme.accent)
                    .accessibilityIdentifier("firmware.dial.status")
            } else {
                StatusLabel(text: "将保存所选型号对应的内置固件", symbol: "info.circle", color: Theme.dim)
                    .accessibilityIdentifier("firmware.dial.status")
            }
        } else {
            Text("未读取到表盘版本时，请先选择华锐或瀚彩，再保存对应的 update.bin。")
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("firmware.dial.status")
        }
    }

    func prepareDialFirmwareShare() {
        guard let variant = dialActiveVariant,
              let meta = XTDialFirmwareCatalog.meta(for: variant),
              let source = XTDialFirmwareCatalog.fileURL(for: meta) else {
            dialShareErrorMessage = "找不到内置的圆形表盘固件，请重新安装 App 或检查安装包。"
            showDialShareError = true
            return
        }
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: source.path)
        let sourceSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        guard sourceSize == meta.size else {
            dialShareErrorMessage = "内置表盘固件长度不符（清单 \(meta.size) B，实际 \(sourceSize) B）。"
            showDialShareError = true
            return
        }
        let dir = fm.temporaryDirectory.appendingPathComponent("DialFirmware", isDirectory: true)
        let dest = dir.appendingPathComponent("update.bin")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: source, to: dest)
            shareURL = dest
            present(.share)
            ble.log("已准备圆形表盘固件：\(meta.variant.title) \(meta.version) → update.bin")
        } catch {
            shareURL = nil
            if sheet == .share { sheet = nil }
            ble.log("圆形表盘固件准备失败：\(error.localizedDescription)")
            dialShareErrorMessage = "表盘固件未写入临时文件，请检查手机可用存储空间后重试。\n\(error.localizedDescription)"
            showDialShareError = true
        }
    }
}
