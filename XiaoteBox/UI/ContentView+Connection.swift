//
//  ContentView+Connection.swift
//  小特盒子2.0 · build26
//  分区：连接盒子（搜索 / 断开 / 刷新状态 / 测试须知）。
//

import SwiftUI
import Foundation
import UIKit

extension ContentView {
    // MARK: - Connection

    private var linkHint: String {
        switch ble.state {
        case .scanning: return "正在搜索附近的盒子，将自动连接第一个匹配设备。"
        case .connecting, .discovering: return "正在准备通信，请保持 App 在前台。"
        case .ready: return "开关改动即时写入盒子，并自动回读核对。更换盒子前请先断开。"
        case .bluetoothOff: return "请先在系统设置中打开蓝牙，再重新搜索。"
        case .unauthorized: return "蓝牙权限未开启，请前往系统设置允许本 App 使用蓝牙。"
        case .unsupported: return "此设备不支持蓝牙低功耗，请换一台支持 BLE 的设备。"
        case .failed(let message): return "\(message)。请确认盒子已上电、未被其他手机占用，再重新搜索。"
        case .idle: return "给盒子通电并靠近手机，点击搜索即可自动连接。附近有多个盒子时，请仅给目标盒子通电。"
        }
    }

    var linkSection: some View {
        ScrollView {
            VStack(spacing: 20) {
                Card(title: "连接盒子") {
                    Text(linkHint).font(.callout).foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                    if ble.state == .ready {
                        detailRow("设备", value: ble.deviceName.isEmpty ? "—" : ble.deviceName)
                        detailRow("固件版本", value: ble.firmwareVersion.isEmpty ? "未读取" : ble.firmwareVersion)
                    }
                    Button { ble.startScan() } label: {
                        HStack(spacing: 8) {
                            if connectionBusy { ProgressView().tint(.white) }
                            Text(connectionBusy ? ble.state.text : "搜索并自动连接")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(connectionBusy || ble.state == .ready || otaBusy)
                    .accessibilityIdentifier("connection.search")
                    if ble.state == .unauthorized {
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.buttonStyle(SecondaryButtonStyle())
                    }
                    adaptiveActions {
                        Button(connectionBusy ? "取消连接" : "断开连接") { ble.disconnect() }
                            .disabled((ble.state != .ready && !connectionBusy) || otaBusy)
                        Button(engine.isReading ? "正在刷新…" : "刷新状态") {
                            Task { await engine.readState() }
                        }
                        .disabled(ble.state != .ready || deviceOperationBusy || otaBusy)
                    }
                    feedbackView(engine.stateFeedback, identifier: "connection.feedback")
                }
                Card(title: "使用须知") {
                    Text("操作前先停稳车辆、挂 P 档。刷写时保持 App 在前台，等待盒子完成并重连。")
                        .font(.callout).foregroundStyle(Theme.textBody)
                    DisclosureGroup("查看完整测试须知") { safetyDetails.padding(.top, 12) }
                        .font(.body).tint(Theme.accent)
                }
            }
            .padding(.horizontal, AppLayout.pageInset).padding(.bottom, 20)
        }
        .accessibilityIdentifier("connection.content")
    }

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
