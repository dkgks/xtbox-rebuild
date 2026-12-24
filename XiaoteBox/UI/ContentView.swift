//
//  ContentView.swift
//  小特盒子2.0 · build26
//  Native navigation, adaptive reading layouts and device-confirmed feedback.
//

import SwiftUI
import Foundation
import UniformTypeIdentifiers
import UIKit

//
//  拆分布局（批次 3a，行为等价，仅按区段搬移，未改任何界面文案与状态语义）：
//    ContentView+Components.swift    公共视觉组件 + ContentView_Previews
//    ContentView+Connection.swift    MARK Connection
//    ContentView+Switches.swift      MARK Switches
//    ContentView+FirmwarePage.swift  MARK Firmware page
//    ContentView+Sheets.swift        MARK One system sheet at a time（含三个固件弹层与离线预检）
//    ContentView+RuntimeLogs.swift   MARK Runtime logs
//    ContentView+Diagnostics.swift   MARK Diagnostics（含本机固件与导入/导出）
//
//  全部 @State / @StateObject / @Environment 与嵌套类型均留在本文件的结构体主体内；
//  各分区以 extension ContentView 承载，跨文件可见的成员已由 private 提升为 internal。
//

// MARK: - App

struct ContentView: View {
    enum SheetRoute: String, Identifiable {
        case selection, preflight, options, file, share
        var id: String { rawValue }
        var title: String {
            switch self {
            case .selection: return "选择固件"
            case .preflight: return "预检与固件说明"
            case .options: return "刷写参数"
            case .file: return "导入固件"
            case .share: return "导出日志"
            }
        }
    }

    struct SwitchItem: Identifiable {
        let id: String
        let label: String
        let description: String
        var experimental = false
        var localCloneDescription: String? = nil
        var inlineTip: String? = nil
        var confirmMessage: String? = nil
        var offLabel: String? = nil
        var onLabel: String? = nil
    }

    struct SwitchGroup: Identifiable {
        let main: SwitchItem
        var additions: [SwitchItem] = []
        var id: String { main.id }
    }

    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @StateObject var ble = XiaoteBoxBLE()
    @StateObject var engine = XiaoteBoxEngine()
    @State private var didLoad = false
    @State var sheet: SheetRoute?
    @State var pendingSheet: SheetRoute?
    @State var flashAgree = false
    @State var localFirmware: [URL] = []
    @State var localDeleteTarget: URL?
    @State var localDeleteMessage = ""
    @State var localDeleteErrorMessage = ""
    @State var showLocalDeleteError = false
    @State var preflightCache: [String: FwPreflight] = [:]
    @State var shareURL: URL?
    @State var importErrorMessage = ""
    @State var showImportError = false
    @State var logExportErrorMessage = ""
    @State var showLogExportError = false
    @State var showAllOffConfirmation = false
    @State var showLocalRiskConfirmation = false
    @State var showArchivedFirmware = false
    @State var localRiskItemID = ""
    @State var localRiskTitle = ""
    @State var localRiskMessage = ""
    @State var showExtendedDiagnostics = false
    @State var logDetailPresented = false
    @State var followLog = true
    @State var logScrollRequest = 0
    @State var logUserDragging = false
    @State var logTailVisible = false
    @State var logExplicitPause = false
    @State var hasCopiedLog = false
    @State var logMode: LogDisplayMode = .summary

    enum LogDisplayMode: String, CaseIterable, Identifiable {
        case summary = "简洁", detailed = "详细"
        var id: String { rawValue }
    }

    // The source site's card hierarchy is visual only. Every item keeps its own switch ID.
    static let standardSwitchGroups: [SwitchGroup] = [
        .init(main: .init(id: "AP_293", label: "AP 自动变道",
                          description: "标准 AP 激活期间，打转向灯拨杆到底即可自动变道",
                          localCloneDescription: "标准 AP 激活期间，打转向灯拨杆到底即可自动变道")),
        .init(main: .init(id: "TLSSC_3FD", label: "红绿灯自动启停",
                          description: "AP 激活期间支持红绿灯自动识别启停"),
              additions: [
                .init(id: "GOG_GATE", label: "高速自动暂停",
                      description: "仅对红绿灯自动启停生效：驶入封闭高速自动暂停，下高速后恢复"),
                .init(id: "GOG", label: "绿灯续行",
                      description: "行驶中遇绿灯且前方有引导车时，尝试免确认跟车通过（红灯刹停后仍需手动起步）",
                      experimental: true)
              ]),
        .init(main: .init(id: "DND", label: "辅助AP提醒",
                          description: "自动辅助处理AP开启时的提醒"))
    ]

    static let additionalSwitches: [SwitchItem] = [
        .init(id: "EAP", label: "EAP 界面层级注入",
              description: "启用界面层级注入与自动泊车。",
              experimental: true),
        .init(id: "SUMMON", label: "召唤解锁",
              description: "单独控制召唤解锁，实际效果取决于当前固件与车辆条件。",
              experimental: true)
    ]

    /// 标准固件方案（本地克隆网页版）的高级开关集（字段与 `data/adv_ui.json` 对齐）。
    static let localCloneSwitchGroups: [SwitchGroup] = [
        .init(main: .init(
            id: "TLSSC_331", label: "红绿灯防封恢复",
            description: "尝试恢复被限制的红绿灯识别与启停提示（仅适配高级内测固件）；首次开启可能触发车机黑屏重启，请务必在 P 档静止且封闭场地操作",
            confirmMessage: "开启红绿灯防封恢复后，在车辆网关接受配置时可能触发车机黑屏重启。\n请务必确认当前车辆处于【P 档静止】且在封闭场地！\n\n确认开启吗？"),
              additions: [
                .init(id: "TLSSC_331_NR", label: "上电免重启补发",
                      description: "下次上电/唤醒时使用缓存数据短窗抢先补发；需先开启上方的「红绿灯防封恢复」才生效；仅用于辅助减少概率，即使开启仍会有几率触发车机重启，无法完全避免",
                      inlineTip: "提示：车辆休眠后，先在 Tesla App 打开空调唤醒全车，可大幅减少上车重启，并立即激活手机召唤入口。")
              ]),
        .init(main: .init(
            id: "AUTO_BLINKER", label: "自动打灯确认变道",
            description: "领航辅助激活期间监听变道规划并自动拨转向灯确认（手扶方向盘可随时触碰拨杆取消，限封闭场地实测，默认关闭）",
            experimental: true,
            inlineTip: "提示：请在车机设置里把「自定义辅助导航驾驶」中的「变道确认」选项设为「是」，否则自动打灯确认变道不会生效。",
            confirmMessage: "开启自动打灯确认变道后，请全程手扶方向盘并随时准备触碰拨杆取消或接管。\n限封闭场地使用，确认开启吗？"),
              additions: [
                .init(id: "AB_STALKLESS", label: "转向灯拨杆类型",
                      description: "请按实际车型选择：有物理转向拨杆（老款 Model 3/Y、焕新 Model Y、Model Y L、加装标准拨杆的焕新 3）选「有拨杆」；原厂方向盘按键转向（无拨杆焕新 Model 3）选「无拨杆」",
                      offLabel: "有拨杆", onLabel: "无拨杆")
              ]),
        .init(main: .init(
            id: "SUMMON_R79", label: "解锁不限距离召唤",
            description: "同步车机侧手机定位至车身位置以解除近场召唤距离限制（车辆本身需具备召唤功能，限封闭场地实测，默认关闭）",
            experimental: true,
            confirmMessage: "开启不限距离召唤后，仍需车辆本身具备召唤功能并全程保持目视监督。\n限封闭场地使用，确认开启吗？"))
    ]

    var body: some View {
        NavigationView {
            ZStack {
                Theme.bg.ignoresSafeArea()
                homeSection
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
        .tint(Theme.accent)
        .overlay(alignment: .topLeading) { uiTestTypeSizeProbe }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            engine.ble = ble
            engine.loadBundledFirmware()
            for firmware in engine.bundledFirmware { cachePreflight(firmware) }
            #if DEBUG
            seedLocalFirmwareForUITest()
            #endif
            scanLocalFirmware()
        }
        .onChange(of: engine.switchProfile) { _ in
            showAllOffConfirmation = false
            showLocalRiskConfirmation = false
        }
        .onChange(of: engine.selectedFirmware) { firmware in
            flashAgree = false
            if let firmware { cachePreflight(firmware) }
            if sheet == .selection { sheet = nil }
        }
        .onChange(of: ble.state) { state in
            if state != .ready {
                    showAllOffConfirmation = false
                showLocalRiskConfirmation = false
            }
        }
        .onChange(of: engine.otaMessage) { message in
            guard engine.otaState == .idle else { return }
            if engine.otaFailed {
                AppHaptics.error()
            } else if message.contains("固件更新完成") {
                AppHaptics.success()
            }
        }
        .onChange(of: engine.stateFeedback) { feedback in
            switch feedback {
            case .success: AppHaptics.success()
            case .failure: AppHaptics.error()
            default: break
            }
        }
        .sheet(item: $sheet, onDismiss: sheetDidDismiss) { route in
            sheetContent(route)
        }
        .alert("固件导入未完成", isPresented: $showImportError) {
            Button("知道了", role: .cancel) {}
        } message: { Text(importErrorMessage) }
        .alert("日志导出失败", isPresented: $showLogExportError) {
            Button("知道了", role: .cancel) {}
        } message: { Text(logExportErrorMessage) }
    }

    var runtimeLogPage: some View {
        logPanel(active: true)
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .background(Theme.bg.ignoresSafeArea())
            .navigationBarTitle("运行日志", displayMode: .inline)
            .navigationBarBackButtonHidden(true)
            .navigationBarItems(leading: Button {
                closeRuntimeLog()
            } label: {
                Label("返回", systemImage: "chevron.left")
            }
            .accessibilityIdentifier("log.detail.back"))
            .navigationBarHidden(false)
            .background(EdgeSwipeBackEnabler())
            .onDisappear {
                if logDetailPresented { closeRuntimeLog() }
            }
    }

    var otaBusy: Bool {
        switch engine.otaState {
        case .enteringOTA, .flashing, .verifying, .rebooting: return true
        case .idle, .recovering: return false
        }
    }
    var deviceOperationBusy: Bool {
        engine.isReading || engine.pendingSwitch != nil || engine.allOffBusy || engine.isFinishingFlash
    }
    var connectionBusy: Bool {
        switch ble.state {
        case .scanning, .connecting, .discovering: return true
        default: return false
        }
    }

}
