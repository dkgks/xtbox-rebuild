//
//  ContentView+Connection.swift
//  小特盒子2.0 · 首页 / 设置 / 详情页导航
//

import SwiftUI
import Foundation
import UIKit

private struct ConnectionPresentation {
    let symbol: String
    let color: Color
    let hint: String
}

extension ContentView {
    // MARK: - Home

    private var connectionPresentation: ConnectionPresentation {
        switch ble.state {
        case .scanning:
            return ConnectionPresentation(symbol: "antenna.radiowaves.left.and.right", color: Theme.accent,
                                          hint: "正在搜索附近的盒子，将自动连接第一个匹配设备。")
        case .connecting, .discovering:
            return ConnectionPresentation(symbol: "antenna.radiowaves.left.and.right", color: Theme.accent,
                                          hint: "正在准备通信，请保持 App 在前台。")
        case .ready:
            return ConnectionPresentation(symbol: "checkmark.circle.fill", color: Theme.ok,
                                          hint: "开关改动即时写入盒子，并自动回读核对。更换盒子前请先断开。")
        case .bluetoothOff:
            return ConnectionPresentation(symbol: "exclamationmark.triangle.fill", color: Theme.err,
                                          hint: "请先在系统设置中打开蓝牙，再重新搜索。")
        case .unauthorized:
            return ConnectionPresentation(symbol: "exclamationmark.triangle.fill", color: Theme.err,
                                          hint: "蓝牙权限未开启，请前往系统设置允许本 App 使用蓝牙。")
        case .unsupported:
            return ConnectionPresentation(symbol: "exclamationmark.triangle.fill", color: Theme.err,
                                          hint: "此设备不支持蓝牙低功耗，请换一台支持 BLE 的设备。")
        case .failed(let message):
            return ConnectionPresentation(symbol: "exclamationmark.triangle.fill", color: Theme.err,
                                          hint: "\(message)。请确认盒子已上电、未被其他手机占用，再重新搜索。")
        case .idle:
            return ConnectionPresentation(symbol: "circle.dotted", color: Theme.dim,
                                          hint: "给盒子通电并靠近手机，点击搜索即可自动连接。附近有多个盒子时，请仅给目标盒子通电。")
        }
    }

    private var linkHint: String { connectionPresentation.hint }

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? "2.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "—"
        return "\(short) (\(build))"
    }

    var homeSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Xiaote Box")
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("智能控制中心")
                            .font(.subheadline)
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 0)
                    NavigationLink(destination: settingsPage) {
                        Image(systemName: "gearshape.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Theme.card))
                            .overlay(Circle().stroke(Theme.line.opacity(0.55), lineWidth: 1))
                    }
                    .accessibilityLabel("设置")
                    .accessibilityIdentifier("home.open.settings")
                }

                ZStack(alignment: .leading) {
                    StatusLabel(text: ble.state.text, symbol: connectionSymbol, color: connectionColor)
                        .id(ble.state.text)
                        .transition(.opacity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Theme.card))
                        .overlay(Capsule().stroke(Theme.line.opacity(0.55), lineWidth: 1))
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: ble.state.text)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("connection.status")

                connectionCard

                VStack(alignment: .leading, spacing: 12) {
                    Text("功能").font(.headline).foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    homeLink(identifier: "home.open.switches", title: "开关设置",
                             subtitle: "辅助功能与高级开关", symbol: "switch.2") { switchesPage }
                    homeLink(identifier: "home.open.firmware", title: "固件升级",
                             subtitle: "选择固件、预检与刷写", symbol: "arrow.down.circle") { firmwarePage }
                    homeLink(identifier: "home.open.diagnostics", title: "设备诊断",
                             subtitle: "查看设备回报与诊断信息", symbol: "waveform.path.ecg") { diagnosticsPage }
                }

                Text("xiaote hub")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.dim.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.top, 20)
            .padding(.bottom, 28)
        }
        .background(Theme.bg.ignoresSafeArea())
        .accessibilityIdentifier("home.content")
    }

    private var connectionCard: some View {
        Card(title: "连接盒子", badge: ble.state == .ready ? "已连接" : nil) {
            Text(linkHint).font(.callout).foregroundStyle(Theme.textBody)
                .fixedSize(horizontal: false, vertical: true)
            if ble.state == .ready {
                infoRow("设备", value: ble.deviceName.isEmpty ? "—" : ble.deviceName)
                infoRow("当前固件", value: ble.firmwareVersion.isEmpty ? "未读取" : ble.firmwareVersion)
                adaptiveActions {
                    Button("断开连接") { ble.disconnect() }
                        .disabled(otaBusy)
                        .accessibilityIdentifier("connection.disconnect")
                    Button(engine.isReading ? "正在刷新…" : "刷新状态") {
                        Task { await engine.readState() }
                    }
                    .disabled(deviceOperationBusy || otaBusy)
                    .accessibilityIdentifier("connection.refresh")
                }
            } else {
                Button { ble.startScan() } label: {
                    HStack(spacing: 8) {
                        if connectionBusy { ProgressView().tint(.white) }
                        Text(connectionBusy ? ble.state.text : "搜索并自动连接")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(connectionBusy || otaBusy)
                .accessibilityIdentifier("connection.search")
                if ble.state == .unauthorized {
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.buttonStyle(SecondaryButtonStyle())
                }
                if connectionBusy {
                    Button("取消连接") { ble.disconnect() }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("connection.cancel")
                }
            }
            feedbackView(engine.stateFeedback, identifier: "connection.feedback")
        }
    }

    @ViewBuilder
    private func infoRow(_ title: String, value: String) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.footnote).foregroundStyle(Theme.dim)
                Text(value).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.footnote).foregroundStyle(Theme.dim)
                Spacer(minLength: 8)
                Text(value).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func homeLink<Destination: View>(identifier: String, title: String, subtitle: String,
                                             symbol: String, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.accent.opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.dim)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .cardSurface()
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Detail pages

    var switchesPage: some View {
        DetailPage(title: "开关设置", backIdentifier: "switches.back") { switchesSection }
    }

    var firmwarePage: some View {
        DetailPage(title: "固件升级", backIdentifier: "firmware.back") { firmwareSection }
    }

    var diagnosticsPage: some View {
        DetailPage(title: "设备诊断", backIdentifier: "diagnostics.back") { diagnosticsSection }
    }

    var settingsPage: some View {
        DetailPage(title: "设置", backIdentifier: "settings.back") { settingsSection }
    }

    // MARK: - Settings

    var settingsSection: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: "诊断") {
                    NavigationLink(destination: diagnosticsPage) {
                        settingsRowLabel(symbol: "waveform.path.ecg", title: "诊断信息",
                                         subtitle: "设备回报、计数器与通信通道")
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityIdentifier("settings.open.diagnostics")
                    Divider().overlay(Theme.line)
                    NavigationLink(destination: runtimeLogPage) {
                        settingsRowLabel(symbol: "list.bullet.rectangle", title: "运行日志",
                                         subtitle: "关键事件与原始记录")
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityIdentifier("settings.open.logs")
                }

                Card(title: "关于与版本") {
                    infoRow("App", value: "Xiaote Box")
                    infoRow("版本", value: appVersionText)
                    infoRow("设备", value: ble.state == .ready
                        ? (ble.deviceName.isEmpty ? "—" : ble.deviceName) : "未连接")
                    infoRow("设备固件", value: ble.state == .ready
                        ? (ble.firmwareVersion.isEmpty ? "未读取" : ble.firmwareVersion) : "未读取")
                }

                Card(title: "安全须知") {
                    Text("操作前先停稳车辆、挂 P 档。刷写时保持 App 在前台，等待盒子完成并重连。")
                        .font(.callout).foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                    safetyDetails
                }
            }
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.bg.ignoresSafeArea())
        .accessibilityIdentifier("settings.content")
    }

    private func settingsRowLabel(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.medium)).foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Theme.text)
                Text(subtitle).font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.dim).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
    }

    // MARK: - Shared helpers

    var connectionSymbol: String { connectionPresentation.symbol }
    var connectionColor: Color { connectionPresentation.color }

    private var safetyDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("测试前必做：① 车辆停稳、挂 P 档、空载；② 选封闭场地或空旷路段，不要在公共道路或车流密集处测试；③ 车上不要坐人（尤其不要坐后排）；④ 先确认原厂功能与仪表显示一切正常，再逐项开启。")
            Text("测试中：① 一次只开一个功能，确认表现正常再开下一个；② 行车中禁止操作手机、禁止刷写固件，需要操作请先停车；③ 任何一步出现异常，立即停止测试，关闭对应开关并回退固件。")
            Text("红绿灯自动启停、绿灯续行等辅助驾驶实验功能，仅限在封闭场地内做功能验证。实际效果取决于固件与车辆条件。需要恢复官方原版时，使用官方 App 或官方小程序恢复原厂版本。")
            Text("建议每次测试前后记录一次车辆状态，便于核对仪表、报警与续航变化。")
        }
        .font(.callout).foregroundStyle(Theme.textBody)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder func adaptiveActions<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8, content: content).buttonStyle(SecondaryButtonStyle())
        } else {
            HStack(spacing: 8, content: content).buttonStyle(SecondaryButtonStyle())
        }
    }
}
