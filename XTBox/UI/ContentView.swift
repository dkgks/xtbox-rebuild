//
//  ContentView.swift
//  小特盒子2.0
//
//  UI：连接 / 功能开关 / 诊断与通信 / 选择固件 / 刷写
//  配色与文案对齐官方静态站的 style.css 与 index.html
//

import SwiftUI
import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 主题

enum Theme {
    static let bg        = Color(hex: 0x0B0F14)
    static let card      = Color(hex: 0x131A22)
    static let card2     = Color(hex: 0x1A222C)
    static let line      = Color(hex: 0x243040)
    static let lineSoft  = Color(hex: 0x2C3A4C)
    static let text      = Color(hex: 0xE6EDF3)
    static let textBody  = Color(hex: 0xCAD6E3)
    static let dim       = Color(hex: 0x8B9CB0)
    static let dimSoft   = Color(hex: 0x6B7C90)
    static let accent    = Color(hex: 0x3B82F6)
    static let button    = Color(hex: 0x2563EB)   // 白字对比度约 5.17:1
    static let accent2   = Color(hex: 0x60A5FA)
    static let ok        = Color(hex: 0x22C55E)
    static let okBg      = Color(hex: 0x0F2A1B)
    static let warn      = Color(hex: 0xF59E0B)
    static let warnBg    = Color(hex: 0x2E2110)
    static let err       = Color(hex: 0xEF4444)
    static let note      = Color(hex: 0xE9C87D)   // 安全须知的暖金字
    static let noteLine  = Color(hex: 0x8A6428)   // 安全须知的描边
    static let errBg     = Color(hex: 0x2E1414)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0,
                  opacity: 1.0)
    }
}

// MARK: - 屏幕适配

private enum AppLayout {
    static let pageInset: CGFloat = 16
    static let cardInset: CGFloat = 16
    static let minimumHitSize: CGFloat = 44
    static let diagnosticGap: CGFloat = 6
    static let diagnosticFieldCount: CGFloat = 11
    static let logDisclosureMinHeight: CGFloat = 56
    static let firmwareListHeight: CGFloat = 288
}

private struct ScaledAppFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

private struct ContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private extension View {
    func onContentHeightChange(subtracting extraHeight: CGFloat = 0,
                               _ perform: @escaping (CGFloat) -> Void) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: ContentHeightPreferenceKey.self,
                                   value: max(0, geometry.size.height - extraHeight))
        })
        .onPreferenceChange(ContentHeightPreferenceKey.self, perform: perform)
    }

    func appFont(_ size: CGFloat, weight: Font.Weight = .regular,
                 design: Font.Design = .default) -> some View {
        modifier(ScaledAppFont(size: size, weight: weight, design: design))
    }
}

// MARK: - 基础组件

struct Card<Content: View>: View {
    let title: String
    let badge: String?
    /// true 时这张卡吃满页面剩下的高度（内部自己开小窗口滚）
    var fillsHeight: Bool = false
    private let spacing: CGFloat
    private let content: () -> Content

    init(title: String, badge: String? = nil, fillsHeight: Bool = false,
         spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.badge = badge
        self.fillsHeight = fillsHeight
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .appFont(16, weight: .semibold)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let badge {
                    Text(badge)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel(badge)
                        .appFont(12, weight: .medium)
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().stroke(Theme.line, lineWidth: 1)
                        )
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? CGFloat.infinity : nil, alignment: .top)
        .padding(AppLayout.cardInset)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct SwitchPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Theme.accent : Theme.lineSoft)
                Circle()
                    .fill(Color.white.opacity(isOn ? 0.95 : 0.7))
                    .padding(2.5)
                    .frame(width: g.size.height, height: g.size.height)
            }
        }
        .frame(width: 44, height: 26)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isOn)
    }
}

struct StatusPill: View {
    enum Kind {
        case ok, warn, err, dim
    }

    let text: String
    let kind: Kind
    var icon: String? = nil

    private var fg: Color {
        switch kind {
        case .ok:   return Theme.ok
        case .warn: return Theme.warn
        case .err:  return Theme.err
        case .dim:  return Theme.dim
        }
    }

    private var bg: Color {
        switch kind {
        case .ok:   return Theme.okBg
        case .warn: return Theme.warnBg
        case .err:  return Theme.errBg
        case .dim:  return Theme.card2
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).appFont(12, weight: .bold)
            }
            Text(text)
                .appFont(12, weight: .semibold)
                .lineLimit(1)
                .truncationMode(.tail)
        }
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(bg))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    /// 禁用时整体变灰（未连盒子 / 未勾风险 / 预检没过都走这条）
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Self.appearance(configuration.label, isEnabled: isEnabled, isPressed: configuration.isPressed)
    }

    fileprivate static func appearance<Label: View>(_ label: Label, isEnabled: Bool, isPressed: Bool = false) -> some View {
        label
            .appFont(15, weight: .semibold)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(isEnabled ? Color.white : Theme.dim)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(minHeight: AppLayout.minimumHitSize)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isEnabled
                          ? Theme.button.opacity(isPressed ? 0.75 : 1)
                          : Theme.card2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isEnabled ? Color.clear : Theme.line, lineWidth: 1)
            )
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    /// 禁用时只留淡字淡框，别让人以为还能点
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Self.appearance(configuration.label, isEnabled: isEnabled, isPressed: configuration.isPressed)
    }

    fileprivate static func appearance<Label: View>(_ label: Label, isEnabled: Bool, isPressed: Bool = false) -> some View {
        label
            .appFont(15, weight: .medium)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(isEnabled ? Theme.textBody : Theme.dim)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(minHeight: AppLayout.minimumHitSize)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Theme.card2.opacity(isEnabled ? (isPressed ? 0.7 : 1) : 0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1)
            )
    }
}

struct NavigationContainer<Content: View>: View {
    private let bottomInset: CGFloat
    private let content: () -> Content

    init(bottomInset: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.bottomInset = bottomInset
        self.content = content
    }

    var body: some View {
        // 容器本身不滚动，由各页面处理内容溢出和底部间距。
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(.horizontal, AppLayout.pageInset)
        .padding(.top, 4)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Theme.bg)
    }
}

// MARK: - 开关条目

/// 开关定义，字段与镜像站 app.js 的 SW_DEFS 一一对应
struct SwitchItem: Identifiable {
    let id: String
    let label: String
    let desc: String
    var inverted = false       // 反向位：位清 0 才是"开"
    var needs: String? = nil   // 依赖位：没开会给出"不会生效"提示
    var specialFw = false     // 需要设备固件支持，实际效果依设备与车辆条件确认
}

// MARK: - 主界面

struct ContentView: View {

    enum DockTab: String, CaseIterable, Identifiable {
        case link, firmware, switches, log

        var id: String { rawValue }

        var title: String {
            switch self {
            case .link:     return "连接"
            case .switches: return "开关"
            case .firmware: return "固件"
            case .log:      return "诊断"
            }
        }

        var icon: String {
            switch self {
            case .link:     return "dot.radiowaves.left.and.right"
            case .switches: return "switch.2"
            case .firmware: return "arrow.down.circle"
            case .log:      return "waveform.path.ecg"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var ble = XTBoxBLE()
    @StateObject private var engine = XTBoxEngine()

    @State private var tab: DockTab = .link
    @State private var showPicker = false
    @State private var showShare = false
    @State private var showImportError = false
    @State private var importErrorMessage = ""
    @State private var shareURL: URL?
    private enum FirmwarePopup: Hashable, CaseIterable {
        case selection, preflight, options

        var title: String {
            switch self {
            case .selection: return "选择固件"
            case .preflight: return "预检"
            case .options: return "刷写参数"
            }
        }
    }

    /// 操作区锚点汇总到固件卡，浮层不参与正文布局。
    private enum FirmwareAnchor: Hashable {
        case trigger(FirmwarePopup), viewport, reminder
    }

    private struct FirmwareAnchorPreferenceKey: PreferenceKey {
        static let defaultValue: [FirmwareAnchor: Anchor<CGRect>] = [:]

        static func reduce(value: inout [FirmwareAnchor: Anchor<CGRect>],
                           nextValue: () -> [FirmwareAnchor: Anchor<CGRect>]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    @State private var fwPopup: FirmwarePopup?
    @State private var flashAgree = false
    @State private var localFirmware: [URL] = []
    @State private var diagnosticContentHeight: CGFloat = 0
    @State private var logPanelOpen = false
    @State private var followLog = true
    @State private var hasCopiedLog = false
    @Environment(\.dynamicTypeSize) private var logDynamicTypeSize
    @State private var logMode: LogDisplayMode = .summary
    @State private var showLogExportError = false
    @State private var logExportErrorMessage = ""
    @State private var showV3FirmwareConfirmation = false

    private enum LogDisplayMode: String, CaseIterable, Identifiable {
        case summary = "简洁", detailed = "详细"
        var id: String { rawValue }
    }

    private struct DiagnosticScrollRevision: Equatable {
        let count: Int
        let dropped: Int
        let lastLine: String?
    }

    @State private var preflightCache: [String: FwPreflight] = [:]
    @State private var linkContentHeight: CGFloat = 0
    @State private var firmwarePopupContentHeights: [FirmwarePopup: CGFloat] = [:]

    init(initialTab: DockTab = .link) {
        _tab = State(initialValue: initialTab)
    }

    /// 开关标识与顺序对齐镜像站 app.js 的 SW_DEFS，支持说明以当前设备为准。
    private static let switchDefs: [SwitchItem] = [
        SwitchItem(id: "AP_293",    label: "AP自动变道",
                   desc: "启用 AP 自动变道；与 EAP 界面层级注入互斥，开启时关闭 EAP，后打开的生效。"),
        SwitchItem(id: "TLSSC_3FD", label: "红绿灯自动启停", desc: "识别红绿灯并自动启停（以当前固件与车辆条件为准）。"),
        SwitchItem(id: "GOG",       label: "🚦 绿灯续行",
                   desc: "开启时同步开启高速自动暂停。",
                   inverted: true, needs: "GOG_GATE"),
        SwitchItem(id: "GOG_GATE",  label: "高速自动暂停",
                   desc: "控制高速自动暂停。"),
        SwitchItem(id: "DND",       label: "辅助AP提醒", desc: "控制辅助 AP 提醒。"),
        SwitchItem(id: "EAP",       label: "EAP 界面层级注入",
                   desc: "需固件支持：启用界面层级注入与自动泊车；与 AP自动变道互斥，开启时关闭 AP，后打开的生效。0x3FD mux1 层级改 7+b47，同时启用 0x331 收→改→重发（TLSSC 免重启）。",
                   specialFw: true),
        SwitchItem(id: "SUMMON",    label: "召唤解锁",
                   desc: "需固件支持，并同时启用 EAP；通过 0x3FD mux1 清 b19。",
                   specialFw: true)
    ]

    /// 七项常显；只对已识别项显示当前连接回读的开关值。
    private var visibleSwitches: [SwitchItem] { Self.switchDefs }

    var body: some View {
        VStack(spacing: 0) {
            header
            NavigationContainer(bottomInset: tab == .log ? 4 : 12) {
                switch tab {
                case .link:     linkSection
                case .switches: switchesSection
                case .firmware: firmwareSection
                case .log:      diagnosticsSection
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        .background(Theme.bg.ignoresSafeArea())
        .onChange(of: tab) { _ in
            fwPopup = nil
            logPanelOpen = false
            hasCopiedLog = false
        }
        .onAppear {
            engine.ble = ble
            engine.loadBundledFirmware()
            if preflightCache.isEmpty {
                for fw in engine.bundledFirmware { cachePreflight(fw) }
            }
            if let fw = engine.selectedFirmware { cachePreflight(fw) }
            scanLocalFirmware()
        }
        .onChange(of: engine.selectedFirmware) { fw in
            flashAgree = false
            closeFwPopup()
            if let fw { cachePreflight(fw) }
        }
        // 用「导入模式」的选择器：选中即复制进沙盒，不依赖就地打开
        .sheet(isPresented: $showPicker) {
            DocumentPicker { urls in
                showPicker = false
                guard let url = urls.first else {
                    ble.log("已取消选择固件文件")
                    return
                }
                load(url)
            }
        }
        // 从「文件」App 或其他 App 分享/打开 .bin 到本 App
        .onOpenURL { url in
            ble.log("收到外部文件：\(url.lastPathComponent)")
            load(url)
        }
        .sheet(isPresented: $showShare) {
            if let shareURL { ShareSheet(items: [shareURL]) }
        }
        .alert("固件导入未完成", isPresented: $showImportError) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(importErrorMessage)
        }
        .alert("日志导出失败", isPresented: $showLogExportError) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(logExportErrorMessage)
        }
        .confirmationDialog("确认当前盒子的专属固件", isPresented: $showV3FirmwareConfirmation,
                            titleVisibility: .visible) {
            Button("已安装专属固件") {
                guard !deviceOperationBusy, !otaBusy else { return }
                _ = engine.confirmCurrentV3Firmware()
            }
            .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
            .accessibilityIdentifier("switch-v3-confirm")
            Button("取消", role: .cancel) {}
        } message: {
            Text("请仅在确定当前盒子实际已安装支持 EAP 注入和召唤解锁的专属固件时确认。这是你的确认，不依据待刷文件选择，也不是自动检测；只确认固件类型，不刷固件、不直接写开关。仅本次连接有效，断线后需重新确认。")
        }
        .onChange(of: ble.state) { state in
            if state != .ready { showV3FirmwareConfirmation = false }
        }
    }

    // MARK: 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("小特盒子 2.0")
                    .appFont(20, weight: .semibold)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if ble.state == .ready {
                    StatusPill(text: ble.state.text, kind: .ok, icon: "checkmark.circle.fill")
                } else {
                    StatusPill(text: ble.state.text, kind: stateKind)
                }
            }
        }
        .padding(.horizontal, AppLayout.pageInset)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var stateKind: StatusPill.Kind {
        switch ble.state {
        case .ready: return .ok
        case .scanning, .connecting, .discovering: return .warn
        case .idle: return .dim
        default: return .err
        }
    }

    private var otaBusy: Bool {
        switch engine.otaState {
        case .enteringOTA, .flashing, .verifying, .rebooting: return true
        case .idle, .recovering: return false
        }
    }

    private var deviceOperationBusy: Bool {
        engine.isReading || engine.pendingSwitch != nil || engine.allOffBusy
            || engine.isFinishingFlash
    }

    private var connectionBusy: Bool {
        switch ble.state {
        case .scanning, .connecting, .discovering: return true
        default: return false
        }
    }

    // MARK: 连接（对齐镜像站「1 · 连接盒子」）

    /// 连接提示：镜像站那条 hint 的 iOS 版，按状态换话
    private var linkHint: String {
        switch ble.state {
        case .scanning:
            return "正在搜附近的小特盒子…会自动连接识别到的 XiaoteBox 设备。"
        case .connecting, .discovering:
            return "正在连接，别走开，也别切后台。"
        case .ready:
            return "已连上。开关改动即时写进盒子；「刷新状态」重新读一遍。要换设备先「断开」再连。"
        case .bluetoothOff:
            return "蓝牙没开。去 设置 → 蓝牙 打开，再点「选择盒子并连接」。"
        case .unauthorized:
            return "蓝牙权限被拒。去 设置 → 小特盒子2.0 → 蓝牙 打开。"
        case .unsupported:
            return "这台手机不支持蓝牙低功耗（BLE），换一台再试。"
        case .failed(let m):
            return "\(m)。点「选择盒子并连接」重试。"
        case .idle:
            return "点下面的按钮，搜索并连接附近的小特盒子，自动识别名字以 XiaoteBox 开头的设备。"
        }
    }

    private var linkHintWarn: Bool {
        switch ble.state {
        case .bluetoothOff, .unauthorized, .unsupported, .failed:
            return true
        default:
            return false
        }
    }

    private var linkSection: some View {
        GeometryReader { geometry in
            let extraHeight = linkContentHeight > 0 ? max(0, geometry.size.height - linkContentHeight) : 0
            Group {
                if linkContentHeight > geometry.size.height + 0.5 {
                    // 小屏或大字号仅按原文自然高度整组滚动，须知本身没有滚动窗口。
                    ScrollView(.vertical, showsIndicators: false) {
                        linkCards()
                    }
                } else {
                    // 连接卡保持紧凑，剩余高度均分到三段须知的上下留白。
                    linkCards(extraHeight: extraHeight)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
    }

    /// 紧凑操作区 + 自适应阅读区：须知附注自然落在页面底部。
    private func linkCards(extraHeight: CGFloat = 0) -> some View {
        VStack(spacing: 10) {
            Card(title: "连接盒子", badge: ble.state.text) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(linkHint)
                        .appFont(13)
                        .foregroundStyle(linkHintWarn ? Theme.note : Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)

                    if ble.state == .ready {
                        VStack(alignment: .leading, spacing: 4) {
                            row("设备", ble.deviceName.isEmpty ? "—" : ble.deviceName)
                            row("MCU 版本", ble.firmwareVersion.isEmpty ? "—" : ble.firmwareVersion)
                        }
                    }

                    Button { ble.startScan() } label: {
                        HStack(spacing: 8) {
                            if connectionBusy { ProgressView().tint(Theme.dim) }
                            Text(connectionBusy ? ble.state.text : "选择盒子并连接")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(connectionBusy || ble.state == .ready || otaBusy)

                    HStack(spacing: 8) {
                        Button(connectionBusy ? "取消连接" : "断开") { ble.disconnect() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled((ble.state != .ready && !connectionBusy) || otaBusy)
                        Button(engine.isReading ? "正在刷新…" : "刷新状态") {
                            Task { await engine.readState() }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(ble.state != .ready || deviceOperationBusy || otaBusy)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            safetyCard(extraHeight: extraHeight)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .onContentHeightChange(subtracting: extraHeight) { naturalHeight in
            // 偏好值已扣掉分配的留白，保持自然高度与视口高度相互独立。
            if abs(linkContentHeight - naturalHeight) > 0.5 { linkContentHeight = naturalHeight }
        }
    }

    // MARK: 实车测试安全须知

    /// 一条一段金框：文字照抄实车须知，别改口气
    private func safetyBox(_ text: String, extraHeight: CGFloat = 0) -> some View {
        Text(text)
            .appFont(13)
            .foregroundStyle(Theme.note)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 10 + extraHeight / 2)
            .background(Theme.card2.opacity(0.72))
            .overlay(
                RoundedRectangle(cornerRadius: 10).stroke(Theme.noteLine, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func safetyCard(extraHeight: CGFloat = 0) -> some View {
        Card(title: "实车测试安全须知", badge: "先读再试") {
            VStack(alignment: .leading, spacing: 8) {
                safetyBox("测试前必做： ① 车辆停稳、挂 P 档、空载；② 选封闭场地或空旷路段，不要在公共道路或车流密集处测试；③ 车上不要坐人（尤其不要坐后排）；④ 先确认原厂功能与仪表显示一切正常，再逐项开启。", extraHeight: extraHeight / 3)

                safetyBox("测试中： ① 一次只开一个功能，确认表现正常再开下一个，不要同时叠加多个改动；② 行车中禁止操作手机、禁止刷写固件，需要操作请先停车；③ 任何一步出现异常（仪表报警、异响、动力异常、功能误触发），立即停止测试，关闭对应开关并回退固件。", extraHeight: extraHeight / 3)

                safetyBox("测试边界与可用性提醒： 红绿灯自动启停、绿灯续行等辅助驾驶实验功能，严禁在公共道路上启用或测试，仅限在封闭场地内做功能验证。本工具为临时交流测试用途，不保证持续有效或长期可用，如需恢复官方原版，请直接使用官方 App（或官方小程序）恢复原厂版本即可。", extraHeight: extraHeight / 3)

                Text("建议每次测试前后各记录一次车辆状态（仪表、报警、续航），有问题可对照回溯。")
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 开关

    private var switchBadge: String {
        if ble.state != .ready { return engine.isReading ? engine.readStage : "未连接" }
        if engine.status == nil { return engine.isReading ? "正在读取" : "状态未同步" }
        switch engine.channel {
        case .v5:     return "v5 通道"
        case .covert: return "144/0 隐道"
        case .none:   return engine.isReading ? engine.readStage : "已连接"
        }
    }

    private var switchesSection: some View {
        Card(title: "功能开关", badge: switchBadge, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("连接盒子并同步状态后，仅已识别的开关可操作。未识别项保持灰色「—」，写入后以盒子实际回读为准。")
                            .appFont(13)
                            .foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 10)

                        if ble.state == .ready {
                            v3FirmwareControls
                                .padding(.bottom, 10)
                        }

                        ForEach(visibleSwitches) { sw in
                            switchRow(sw)
                            if sw.id != visibleSwitches.last?.id {
                                Divider().overlay(Theme.line)
                            }
                        }

                        if visibleSwitches.contains(where: { $0.specialFw }) {
                            Text("标注「需固件支持」的功能是否生效，取决于盒子当前固件及车辆条件。待刷文件的选择不代表设备已支持；状态读回一致也不等于功能效果已通过实车验证。")
                                .appFont(12)
                                .foregroundStyle(Theme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 10)
                        }
                        Text("开关改动会立即写入盒子。写入后自动回读校验，回读一致表示设置位已同步。")
                            .appFont(12)
                            .foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                        Text("「全部关闭」保留绿灯续行（0x08）和高速自动暂停（0x10）的当前状态，其余开关全部关闭，包括 EAP 界面层级注入和召唤解锁。")
                            .appFont(12)
                            .foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                    .padding(.bottom, 4)
                }
                .frame(minHeight: 0, maxHeight: .infinity)

                Divider().overlay(Theme.line)
                if ble.state != .ready {
                    Button {
                        tab = .link
                    } label: {
                        Label("先到「连接」页连接小特盒子", systemImage: "arrow.up.forward.app")
                            .appFont(12, weight: .medium)
                            .foregroundStyle(Theme.warn)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    Task { await engine.allOff() }
                } label: {
                    Text(engine.allOffBusy ? "正在关闭…" : "全部关闭（仅保留 0x08 / 0x10）")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                .accessibilityIdentifier("switch-all-off")
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var v3FirmwareControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.v3FirmwareConfirmed {
                Text("专属固件：本次连接由你确认")
                    .appFont(12, weight: .medium)
                    .foregroundStyle(Theme.textBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if engine.v3FirmwareConfirmed {
                    Button("清除确认") {
                        _ = engine.clearCurrentV3FirmwareConfirmation()
                    }
                    .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                    .accessibilityIdentifier("switch-v3-reset")
                } else {
                    Button("专属固件入口") {
                        showV3FirmwareConfirmation = true
                    }
                    .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                    .accessibilityIdentifier("switch-v3-entry")
                }
                Button(engine.isReading ? "正在刷新…" : "刷新开关状态") {
                    Task { await engine.readState() }
                }
                .disabled(ble.state != .ready || deviceOperationBusy || otaBusy)
                .accessibilityIdentifier("switch-state-refresh")
            }
            .buttonStyle(SecondaryButtonStyle())
            Text("由你确认当前实际已安装支持 EAP 注入和召唤解锁的专属固件，非待刷选择或自动检测；不刷固件、不直接写开关。仅本次连接有效，断线后需重新确认。")
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func switchRow(_ sw: SwitchItem) -> some View {
        let connected = ble.state == .ready
        let value = engine.recognizedSwitchValue(sw.id)
        let known = value != nil
        let on = value == true
        let unknownText = !connected ? "状态未同步"
            : (engine.isReading ? "正在读取" : (engine.status == nil ? "状态未同步"
                : ((sw.id == "EAP" || sw.id == "SUMMON") ? "专属固件类型未确认" : "未识别")))
        let unmet = on && (sw.needs.map { engine.recognizedSwitchValue($0) == false } == true)
        let busy = engine.pendingSwitch == sw.id
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(sw.label)
                    .appFont(15, weight: .medium)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if sw.specialFw {
                    Text("需固件支持")
                        .appFont(12, weight: .medium)
                        .foregroundStyle(Theme.warn)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Theme.warnBg))
                }
                if !known {
                    Text(unknownText)
                        .appFont(12, weight: .medium)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(sw.desc)
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                if unmet {
                    Text("高速自动暂停当前关闭")
                        .appFont(12)
                        .foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task { await engine.toggle(sw.id) }
            } label: {
                ZStack {
                    if known {
                        SwitchPill(isOn: on)
                    } else {
                        Capsule()
                            .fill(Theme.lineSoft)
                            .overlay(Text("—").appFont(13, weight: .medium).foregroundStyle(Theme.dim))
                            .frame(width: 44, height: 26)
                    }
                    if busy { ProgressView().tint(Theme.text) }
                }
                .frame(width: 52, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!known || !engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
            .accessibilityLabel(sw.label)
            .accessibilityValue(!connected ? "未连接，状态未知"
                                : (!known ? "\(unknownText)，状态未知" : (on ? "开启" : "关闭")))
            .accessibilityHint(sw.desc)
            .accessibilityIdentifier("feature-switch-\(sw.id)")
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .background(unmet ? Theme.warnBg.opacity(0.55)
                    : (sw.specialFw ? Theme.card2.opacity(0.6) : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: 固件（选择固件 + 预检 + 刷写，对齐刷写台「3 · 选择固件 / 4 · 刷写」）

    /// 固件预检结果：镜像站「3 · 选择固件」那六行，全部离线算，不连盒子也能出结果
    private struct FwPreflight {
        var sizeText = "—"
        var lenText = "—"
        var md5Text = "—"
        var crcText = "—"
        var vectorText = "—"
        var verText = "—"
        var lenOK = false
        var md5OK = false
        var crcOK = false
        var vectorOK = false
        var verdict = "未选固件"
        var ok = false
    }

    private func preflightKey(_ fw: XTBoxEngine.Firmware) -> String {
        fw.url?.absoluteString ?? fw.id
    }

    private func cachePreflight(_ fw: XTBoxEngine.Firmware) {
        preflightCache[preflightKey(fw)] = calculatePreflight(fw)
    }

    private func preflight(_ fw: XTBoxEngine.Firmware) -> FwPreflight {
        preflightCache[preflightKey(fw)] ?? calculatePreflight(fw)
    }

    // 预检只在载入 / 更换文件时重新算，避免每条 BLE 日志都触发整包 CRC 运算。
    private func calculatePreflight(_ fw: XTBoxEngine.Firmware) -> FwPreflight {
        var r = FwPreflight()
        let d = fw.data
        let info = XTCrc32.info(d)
        let meta = XTFirmwareCatalog.meta(id: fw.id)

        r.sizeText = "\(d.count) 字节（\(info.totalNumber) 包 × \(info.packetLength)B）"

        // 0x08000258：映像总长度（u16 小端）。设备在最后一包拿它跟 OTA 申报长度比对，
        // 不一致就报「包 #N 连续失败」并断开。
        if d.count >= 0x25A {
            let hdrLen = Int(d[0x258]) | Int(d[0x259]) << 8
            r.lenOK = (hdrLen == d.count)
            r.lenText = "\(hdrLen) / 实际 \(d.count)"
                + (r.lenOK ? "  ✓ 一致" : "  ✗ 不一致，刷到末包会失败")
        } else {
            r.lenText = "✗ 文件太短，读不到 0x259"
        }

        // 0x025A..0x0269：整固件 MD5[8:24] 大写。bootloader 在末包校验，不符直接复位断开。
        let stored = fw.md5t
        if let want = meta?.md5t, !want.isEmpty {
            r.md5OK = stored.uppercased() == want.uppercased()
            r.md5Text = stored + (r.md5OK ? "  ✓ 一致" : "  ✗ 清单为 \(want)")
        } else {
            r.md5OK = stored.count == 16 && stored.allSatisfy { $0.isHexDigit }
            r.md5Text = stored + (r.md5OK ? "  （外部文件，仅格式校验）" : "  ✗ 不是 16 位十六进制")
        }

        if let want = meta?.crcHex, !want.isEmpty {
            r.crcOK = fw.crcHex.uppercased() == want.uppercased()
            r.crcText = "0x" + fw.crcHex + (r.crcOK ? "  ✓ 与清单一致" : "  ✗ 清单为 0x\(want.uppercased())")
        } else {
            r.crcOK = true
            r.crcText = "0x" + fw.crcHex + "  （外部文件，本地计算）"
        }

        if d.count >= 8 {
            let sp = UInt32(d[0]) | UInt32(d[1]) << 8 | UInt32(d[2]) << 16 | UInt32(d[3]) << 24
            let pc = UInt32(d[4]) | UInt32(d[5]) << 8 | UInt32(d[6]) << 16 | UInt32(d[7]) << 24
            r.vectorOK = (pc & 1) == 1
            r.vectorText = String(format: "SP=0x%08X  Reset=0x%08X", sp, pc)
                + (r.vectorOK ? "（Thumb）" : "（⚠ 不是有效 Thumb 地址）")
        } else {
            r.vectorText = "✗ 文件太短"
        }

        r.verText = (fw.version.isEmpty || fw.version == "—") ? "（未检出）" : fw.version

        r.ok = r.lenOK && r.md5OK && r.crcOK && r.vectorOK
        if r.ok {
            r.verdict = "预检通过"
        } else if !r.crcOK {
            r.verdict = "CRC 不符"
        } else if !r.lenOK {
            r.verdict = "头长字段不符"
        } else if !r.md5OK {
            r.verdict = "完整性值不符"
        } else {
            r.verdict = "向量表异常"
        }
        return r
    }

    private func fwKV(_ k: String, _ v: String, ok: Bool?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(k)
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .frame(minWidth: 60, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Text(v)
                .appFont(12, design: .monospaced)
                .foregroundStyle(ok == nil ? Theme.textBody : (ok! ? Theme.ok : Theme.err))
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private var otaStatusText: String {
        switch engine.otaState {
        case .idle: return "待刷写"
        case .enteringOTA: return "准备刷写"
        case .flashing: return "刷写中 \(Int(engine.otaProgress * 100))%"
        case .verifying: return "校验中"
        case .rebooting: return "等待重启"
        case .recovering: return "需检查日志"
        }
    }

    private var firmwareSection: some View {
        let activePopup = fwPopup
        return Card(title: "选择固件与刷写", badge: otaStatusText, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                fwSelectRow
                fwFixedArea(activePopup: activePopup)

                // 提醒保留完整高度；上方操作区固定排布。
                Text("刷写期间不支持中止 —— 中途断电或退出会写坏固件。请保持前台等它跑完。")
                    .appFont(12)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                    .anchorPreference(key: FirmwareAnchorPreferenceKey.self, value: .bounds) {
                        [.reminder: $0]
                    }
            }
        }
        // 抽屉覆盖正文但不参与排版；滑动和淡入淡出都发生在各自裁剪区域里。
        .overlayPreferenceValue(FirmwareAnchorPreferenceKey.self) { anchors in
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    ForEach(FirmwarePopup.allCases, id: \.self) { popup in
                        if let trigger = anchors[.trigger(popup)],
                           let viewport = anchors[.viewport],
                           let reminder = anchors[.reminder] {
                            let triggerBounds = geometry[trigger]
                            let top = triggerBounds.maxY + 6
                            let availableHeight = max(0, geometry[reminder].minY - 10 - top)
                            let width = max(0, geometry.size.width - AppLayout.cardInset * 2)
                            if width > 0 && availableHeight >= 76 &&
                                (popup == .selection || triggerBounds.minY >= geometry[viewport].minY - 1) {
                                // 固件与预检按内容高度收缩；刷写参数保留原来的高度上限。
                                let height = popup == .options
                                    ? min(AppLayout.firmwareListHeight, availableHeight) : availableHeight
                                fwPopupStage(popup, isOpen: activePopup == popup, width: width, height: height)
                                    .offset(x: AppLayout.cardInset, y: top)
                                    .zIndex(activePopup == popup ? 1 : 0)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func fwPopupStage(_ popup: FirmwarePopup, isOpen: Bool,
                              width: CGFloat, height: CGFloat) -> some View {
        // 容器持续保留，关闭时只移除面板；进出过渡不会穿过入口或常显提醒。
        ZStack(alignment: .top) {
            if isOpen {
                fwPopupPanel(popup) {
                    switch popup {
                    case .selection: fwSelectionContent
                    case .preflight: fwPreflightDetails
                    case .options: fwOptionsDetails
                    }
                }
                .frame(maxHeight: height, alignment: .top)
                .transition(drawerTransition(from: .top))
                .zIndex(1)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
    }

    /// 预检到开始刷写固定排布；抽屉覆盖正文，不添加滚动余量或移动入口。
    private func fwFixedArea(activePopup: FirmwarePopup?) -> some View {
        fwLowerBlock(activePopup: activePopup)
            // 吸收页面剩余高度，操作区保持顶对齐，常显提醒落在卡片底部。
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.bottom, 4)
            .transformAnchorPreference(key: FirmwareAnchorPreferenceKey.self, value: .bounds) { anchors, anchor in
                anchors[.viewport] = anchor
            }
    }

    /// 展开抽屉时，背景操作仅保留同尺寸外观，不实例化 Button。
    @ViewBuilder
    private func fwOperation<Control: View, Appearance: View>(
        _ interactive: Bool, @ViewBuilder control: () -> Control, @ViewBuilder appearance: () -> Appearance
    ) -> some View {
        if interactive {
            control()
        } else {
            appearance().accessibilityHidden(true).allowsHitTesting(false)
        }
    }

    private var drawerAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.20)
    }

    private func drawerTransition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .identity : .move(edge: edge).combined(with: .opacity)
    }

    private func toggleFwPopup(_ popup: FirmwarePopup) {
        if fwPopup == popup {
            closeFwPopup()
        } else {
            withAnimation(drawerAnimation) { fwPopup = popup }
        }
    }

    private func closeFwPopup() {
        guard fwPopup != nil else { return }
        withAnimation(drawerAnimation) { fwPopup = nil }
    }

    /// 一行显示当前固件与预检结论，点按打开选择固件弹窗。
    private var fwSelectRow: some View {
        let sel = engine.selectedFirmware
        let pf = sel.map { preflight($0) } ?? FwPreflight()
        return Button {
            scanLocalFirmware()
            toggleFwPopup(.selection)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("固件")
                        .appFont(12)
                        .foregroundStyle(Theme.dim)
                    Spacer(minLength: 8)
                    if sel != nil {
                        Text(pf.verdict)
                            .appFont(12, weight: .medium)
                            .foregroundStyle(pf.ok ? Theme.ok : Theme.err)
                    }
                    Image(systemName: "chevron.down")
                        .appFont(12, weight: .semibold)
                        .foregroundStyle(Theme.dim)
                        .rotationEffect(.degrees(fwPopup == .selection ? 180 : 0))
                }
                Text(sel.map { fwRowText($0).title } ?? "未选择固件")
                    .appFont(15, weight: .medium)
                    .foregroundStyle(sel == nil ? Theme.dim : Theme.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(sel.map { "\(fwGroupTitle($0)) · \($0.size) 字节 · 点一下换一个" }
                     ?? "包里有 \(engine.bundledFirmware.count) 个，点开挑一个")
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: FirmwareAnchorPreferenceKey.self, value: .bounds) {
            [.trigger(.selection): $0]
        }
        .disabled(otaBusy)
        .accessibilityLabel(sel.map { "当前固件：\($0.url?.lastPathComponent ?? $0.label)" } ?? "未选择固件")
        .accessibilityValue(fwPopup == .selection ? "列表已展开" : "列表已收起")
        .accessibilityHint(fwPopup == .selection ? "点按收起固件列表" : "点按展开内置固件和本机文件")
        .accessibilityIdentifier("firmware.trigger.selection")
    }

    /// 自动预检持续生效，结论常显，详细数据在局部弹窗内查看。
    private func fwPreflightSection(activePopup: FirmwarePopup?) -> some View {
        let sel = engine.selectedFirmware
        let pf = sel.map { preflight($0) } ?? FwPreflight()
        let appearance = {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("预检")
                        .appFont(13, weight: .semibold)
                        .foregroundStyle(Theme.text)
                    Label(sel == nil ? "选一个固件就自动算，离线可用"
                                     : (pf.ok ? "结构预检通过，请核对车辆与固件适配" : "\(pf.verdict)，先别刷；点按查看详情"),
                          systemImage: sel == nil ? "info.circle" : (pf.ok ? "checkmark.circle" : "exclamationmark.triangle"))
                        .appFont(12)
                        .foregroundStyle(sel == nil || pf.ok ? Theme.dim : Theme.err)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .appFont(12, weight: .semibold)
                    .foregroundStyle(Theme.accent2)
            }
            .frame(minHeight: 44)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.lineSoft, lineWidth: 1))
            .contentShape(Rectangle())
        }
        return fwOperation(activePopup == nil || activePopup == .preflight) {
            Button { toggleFwPopup(.preflight) } label: { appearance() }
                .buttonStyle(.plain)
                .accessibilityValue(activePopup == .preflight ? "已展开" : "已收起")
                .accessibilityHint(activePopup == .preflight ? "点按收起预检详情" : "点按查看预检详情和固件说明")
                .accessibilityIdentifier("firmware.trigger.preflight")
        } appearance: {
            appearance()
        }
        .id(FirmwarePopup.preflight)
        .anchorPreference(key: FirmwareAnchorPreferenceKey.self, value: .bounds) {
            [.trigger(.preflight): $0]
        }
    }

    private var fwPreflightDetails: some View {
        let sel = engine.selectedFirmware
        let pf = sel.map { preflight($0) } ?? FwPreflight()
        return VStack(alignment: .leading, spacing: 4) {
            if let fw = sel {
                fwKV("文件名", fw.url?.lastPathComponent ?? fw.label, ok: nil)
                fwKV("大小", pf.sizeText, ok: nil)
                fwKV("头长字段", pf.lenText, ok: pf.lenOK)
                fwKV("完整性值", pf.md5Text, ok: pf.md5OK)
                fwKV("CRC32", pf.crcText, ok: pf.crcOK)
                fwKV("向量表", pf.vectorText, ok: pf.vectorOK)
                fwKV("版本串", pf.verText, ok: nil)

                if !fw.note.isEmpty {
                    Divider()
                        .overlay(Theme.lineSoft)
                        .padding(.vertical, 8)
                    Text("固件说明")
                        .appFont(12, weight: .semibold)
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(fw.note)
                        .appFont(12)
                        .foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("firmware.preflight.notes")
                }
            } else {
                Text(engine.bundledFirmware.isEmpty ? "请先选择或导入一个固件。"
                     : "包内 \(engine.bundledFirmware.count) 个固件随 App 带走，不连盒子也能算出 CRC32 / 头长字段 / md5t。")
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 预检内包含完整固件说明，详情弹窗不推动下方布局。
    private func fwLowerBlock(activePopup: FirmwarePopup?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            fwPreflightSection(activePopup: activePopup)

            fwOperation(activePopup == nil) {
                Button("选择固件文件（.bin）") { showPicker = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(otaBusy)
            } appearance: {
                SecondaryButtonStyle.appearance(Text("选择固件文件（.bin）"), isEnabled: !otaBusy)
            }

            Divider().overlay(Theme.lineSoft)

            fwFlashBlock(activePopup: activePopup)
        }
    }

    /// 当前值始终显示，参数在局部弹窗中调整，关闭后保留设置。
    private func fwOptionsSection(activePopup: FirmwarePopup?) -> some View {
        let appearance = { [self] in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("刷写参数")
                        .appFont(13, weight: .semibold)
                        .foregroundStyle(Theme.text)
                    Text("每包重试 \(engine.flashRetries) 次 · 包间延时 \(engine.flashGapMs) ms")
                        .appFont(12, design: .monospaced)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .appFont(12, weight: .semibold)
                    .foregroundStyle(Theme.accent2)
            }
            .frame(minHeight: 44)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.lineSoft, lineWidth: 1))
            .contentShape(Rectangle())
        }
        return fwOperation(activePopup == nil || activePopup == .options) {
            Button { toggleFwPopup(.options) } label: { appearance() }
                .buttonStyle(.plain)
                .accessibilityValue(activePopup == .options ? "已展开" : "已收起")
                .accessibilityHint(activePopup == .options ? "点按收起刷写参数" : "点按打开刷写参数弹窗")
                .accessibilityIdentifier("firmware.trigger.options")
        } appearance: {
            appearance()
        }
        .id(FirmwarePopup.options)
        .anchorPreference(key: FirmwareAnchorPreferenceKey.self, value: .bounds) {
            [.trigger(.options): $0]
        }
    }

    private var fwOptionsDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            fwStepRow("每包重试", value: $engine.flashRetries, range: 1...20, unit: " 次")
                .disabled(otaBusy)
            fwStepRow("包间延时", value: $engine.flashGapMs, range: 0...500, unit: " ms")
                .disabled(otaBusy)
            Text("丢包频繁就把「包间延时」调到 10–20ms；重试次数越大越耐丢包，代价是失败时等得久。")
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 刷写：参数弹窗入口 + 风险勾选 + 开始刷写，对齐镜像站「4 · 刷写」。
    private func fwFlashBlock(activePopup: FirmwarePopup?) -> some View {
        let sel = engine.selectedFirmware
        let pfOk = sel.map { preflight($0).ok } ?? false
        let flashDisabled = ble.state != .ready || sel == nil || !pfOk || !flashAgree
                            || otaBusy || deviceOperationBusy
        let checkLabel = { [self] in
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: flashAgree ? "checkmark.square.fill" : "square")
                    .appFont(15)
                    .foregroundStyle(flashAgree ? Theme.accent2 : Theme.dim)
                Text("我知道刷写有风险：中途断电会停在 bootloader，回退需重刷官方原版。")
                    .appFont(12)
                    .foregroundStyle(flashAgree ? Theme.textBody : Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        let flashLabel = { [self] in Text(otaBusy ? otaStatusText : "开始刷写") }
        return VStack(alignment: .leading, spacing: 10) {
            Text(engine.otaMessage.isEmpty ? "⚠️ 请注意固件是否正确，选错可能导致盒子变砖" : engine.otaMessage)
                .appFont(12)
                .foregroundStyle(engine.otaMessage.isEmpty || engine.otaFailed
                                 ? Theme.warn : Theme.textBody)
                .fixedSize(horizontal: false, vertical: true)

            fwOptionsSection(activePopup: activePopup)

            if otaBusy {
                ProgressView(value: engine.otaProgress)
                    .tint(Theme.accent)
                    .accessibilityLabel("固件刷写进度")
                Text(otaStatusText)
                    .appFont(13, weight: .medium, design: .monospaced)
                    .foregroundStyle(Theme.accent2)
            }

            fwOperation(activePopup == nil) {
                Button { flashAgree.toggle() } label: { checkLabel() }
                    .buttonStyle(.plain)
                    .disabled(otaBusy)
                    .accessibilityValue(flashAgree ? "已勾选" : "未勾选")
            } appearance: {
                checkLabel()
            }

            fwOperation(activePopup == nil) {
                Button { Task { await engine.flash() } } label: { flashLabel() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(flashDisabled)
            } appearance: {
                PrimaryButtonStyle.appearance(flashLabel(), isEnabled: !flashDisabled)
            }

            if let why = fwBlockReason {
                Text(why)
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("刷写过程中不要锁屏、不要切后台、不要离开 App。刷完盒子会重启并暂时掉线，属正常现象。")
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 「开始刷写」为什么是灰的，直接写出来，不用猜
    private var fwBlockReason: String? {
        if otaBusy { return "正在刷写，等它跑完。" }
        if engine.isFinishingFlash { return "正在刷新设备状态…" }
        if ble.state != .ready { return "先连上盒子，「开始刷写」才会亮。" }
        if deviceOperationBusy { return "正在读取或写入开关，完成后再开始刷写。" }
        guard let fw = engine.selectedFirmware else { return "还没选固件 —— 点上面那行挑一个。" }
        if !preflight(fw).ok { return "预检没过（\(preflight(fw).verdict)），换个固件再刷。" }
        if !flashAgree { return "勾上「我知道刷写有风险」之后才能点。" }
        return nil
    }

    private func fwStepRow(_ title: String, value: Binding<Int>,
                           range: ClosedRange<Int>, unit: String) -> some View {
        Stepper(value: value, in: range) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .appFont(13)
                    .foregroundStyle(Theme.dim)
                Text("\(value.wrappedValue)\(unit)")
                    .appFont(13, weight: .medium, design: .monospaced)
                    .foregroundStyle(Theme.textBody)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.4)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.lineSoft, lineWidth: 1))
        .accessibilityValue("\(value.wrappedValue)\(unit)")
    }

    /// 三类详情共用同款卡内弹窗：标题与关闭按钮固定，正文可滑动且隐藏滚动条。
    private func fwPopupPanel<Content: View>(_ popup: FirmwarePopup,
                                             @ViewBuilder content: () -> Content) -> some View {
        let contentHeight = firmwarePopupContentHeights[popup] ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(popup.title)
                    .appFont(13, weight: .semibold)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if popup == .selection {
                    Text(fwBadge)
                        .appFont(12)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { closeFwPopup() } label: {
                    Text("收起")
                        .appFont(13, weight: .medium)
                        .foregroundStyle(Theme.accent2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("firmware.popup.close.\(popup)")
                    .layoutPriority(1)
                    .accessibilityLabel("关闭\(popup.title)弹窗")
            }
            .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: false) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .onContentHeightChange { height in
                        if abs((firmwarePopupContentHeights[popup] ?? 0) - height) > 0.5 {
                            firmwarePopupContentHeights[popup] = height
                        }
                    }
            }
            .frame(minHeight: 0, maxHeight: contentHeight > 0 ? contentHeight : .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.55)))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card2))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.lineSoft, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firmware.popup.\(popup)")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { closeFwPopup() }
    }

    private var fwSelectionContent: some View {
        // 完整排布后测量总高度，避免惰性列表的估算高度随滚动变化。
        VStack(alignment: .leading, spacing: 8) {
            if !localFirmware.isEmpty {
                Text("本机文件 · \(localFirmware.count)")
                    .appFont(12, weight: .semibold)
                    .foregroundStyle(Theme.accent2)
                    .accessibilityAddTraits(.isHeader)
                ForEach(localFirmware, id: \.self) { url in
                    Button {
                        load(url)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc")
                                .foregroundStyle(Theme.dim)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(url.lastPathComponent)
                                    .appFont(13)
                                    .foregroundStyle(Theme.textBody)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int {
                                    Text("\(size) 字节")
                                        .appFont(12)
                                        .foregroundStyle(Theme.dim)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(Theme.lineSoft)
                }
            }

            ForEach(fwSections, id: \.title) { sec in
                Text("\(sec.title) · \(sec.items.count)")
                    .appFont(12, weight: .semibold)
                    .foregroundStyle(Theme.accent2)
                    .padding(.top, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(sec.items) { fw in
                    Button {
                        engine.selectBundled(id: fw.id)
                        closeFwPopup()
                    } label: {
                        firmwareRow(fw)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("firmware.choice.\(fw.id)")
                    .accessibilityAddTraits(engine.selectedFirmware?.id == fw.id ? .isSelected : [])
                    Divider().overlay(Theme.lineSoft)
                }
            }
            if engine.bundledFirmware.isEmpty {
                Text("包内固件没读到，用下面的按钮从文件选 .bin。")
                    .appFont(13)
                    .foregroundStyle(Theme.dim)
            }
            Text(fwFooter)
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
        }
    }

    // MARK: 内置固件分组

    private struct FwGroup { let title: String; let items: [XTBoxEngine.Firmware] }

    private static let fwGroupOrder = ["★ 推荐先用", "实验版·表盘兼容",
                                      "V-R4 系（不连官方表盘）", "测试版 V3 / V1", "官方与回退"]

    private var fwTotalBytes: Int { engine.bundledFirmware.reduce(0) { $0 + $1.size } }

    private func fwGroupTitle(_ fw: XTBoxEngine.Firmware) -> String {
        let id = fw.id
        if id.contains("_1130_eap331") { return "测试版 V3 / V1" }
        if id.contains("_rollback") || id.hasPrefix("A1_stock") { return "官方与回退" }
        if id.contains("vr4e") { return "V-R4 系（不连官方表盘）" }
        if id.contains("_eap") || id.contains("_autopark") { return "实验版·表盘兼容" }
        return "★ 推荐先用"
    }

    private var fwSections: [FwGroup] {
        var buckets: [String: [XTBoxEngine.Firmware]] = [:]
        for fw in engine.bundledFirmware { buckets[fwGroupTitle(fw), default: []].append(fw) }
        return Self.fwGroupOrder.compactMap { title in
            buckets[title].map { FwGroup(title: title, items: $0) }
        }
    }

    private var fwFooter: String {
        let n = engine.bundledFirmware.count
        let v = engine.bundledVerified
        let check = v == n ? "全部预检通过（长度 / CRC32 / md5t）"
                           : "预检通过 \(v)/\(n)，不一致项见「诊断」→「运行日志」"
        return "共 \(fwTotalBytes) 字节 · \(n) 个\(check)· 点一行就选中并收起抽屉，不用连盒子，离线也能预检。"
    }

    private var fwBadge: String {
        guard !engine.bundledFirmware.isEmpty else { return "未载入" }
        return "\(engine.bundledFirmware.count) 个 · \(fwSections.count) 类"
    }

    /// 把长标签拆成「短名 + 一行要点」：
    /// 「★★ 解锁版·新版稳定（无需激活｜3/Y｜官方表盘兼容｜AP自动变道+红绿灯）」
    ///   → (解锁版·新版稳定, 无需激活 · 3/Y · 官方表盘兼容 · AP自动变道+红绿灯)
    private func fwShortLabel(_ label: String) -> (title: String, sub: String) {
        var head = label
        var tail = ""
        if let i = label.firstIndex(of: "（") ?? label.firstIndex(of: "(") {
            head = String(label[..<i])
            let rest = label[label.index(after: i)...]
            tail = (rest.hasSuffix("）") || rest.hasSuffix(")")) ? String(rest.dropLast()) : String(rest)
        }
        head = head.replacingOccurrences(of: "★★ ", with: "")
                   .replacingOccurrences(of: "★ ", with: "")
        let sub = tail.split(separator: "｜")
            .map { seg -> String in
                // 有的标签把右括号收在第一段里（「（无需激活）｜3/Y｜…」），逐段剥掉
                var t = String(seg).trimmingCharacters(in: .whitespaces)
                while t.hasSuffix("）") || t.hasSuffix(")") { t = String(t.dropLast()) }
                return t.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return (head, sub)
    }

    /// 标签里没有括号说明时（三个 V3 / V1），用 id 补一行短要点
    private func fwRowText(_ fw: XTBoxEngine.Firmware) -> (title: String, sub: String) {
        var r = fwShortLabel(fw.label)
        guard r.sub.isEmpty else { return r }
        if fw.id.contains("eap331") {
            var bits = ["EAP331 实验位", "持久化"]
            if fw.id.contains("nolog") { bits.append("不写调试日志") } else { bits.append("带调试日志通道") }
            if fw.id.hasSuffix("_nolog_persist") { bits.append("未带 gog 修正") }
            r.sub = bits.joined(separator: " · ")
        }
        return r
    }

    private func firmwareRow(_ fw: XTBoxEngine.Firmware) -> some View {
        let selected = engine.selectedFirmware?.id == fw.id
        let parsed = fwRowText(fw)
        let pf = preflight(fw)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(parsed.title)
                    .appFont(13, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? Theme.text : Theme.textBody)
                    .fixedSize(horizontal: false, vertical: true)
                if !parsed.sub.isEmpty {
                    Text(parsed.sub)
                        .appFont(12)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            if !pf.ok {
                Text(pf.verdict)
                    .appFont(12, weight: .semibold)
                    .foregroundStyle(Theme.err)
                    .lineLimit(1)
            }
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .appFont(15)
                .foregroundStyle(selected ? Theme.accent2 : Theme.lineSoft)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: 诊断与运行日志

    private var diagnosticsSection: some View {
        VStack(spacing: 6) {
            GeometryReader { viewport in
                // 浮层只遮盖诊断区下部，不挪动诊断、日志入口或底栏。
                ZStack(alignment: .bottom) {
                    diagnosticsContent(availableHeight: viewport.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(!logPanelOpen)
                        .accessibilityHidden(logPanelOpen)

                    if logPanelOpen {
                        logPanel
                            .frame(height: logPanelHeight(in: viewport.size.height))
                            .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: -4)
                            .transition(drawerTransition(from: .bottom))
                            .zIndex(1)
                    }
                }
                .background(alignment: .top) {
                    // 用同宽、自然高度的诊断卡测量；额外分给字段的行高不参与测量。
                    diagnosticsCard()
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        .onContentHeightChange { diagnosticContentHeight = $0 }
                }
                .clipped()
            }

            logDisclosure
                .layoutPriority(1)
        }
    }

    @ViewBuilder
    private func diagnosticsContent(availableHeight: CGFloat) -> some View {
        if diagnosticContentHeight > 0 && diagnosticContentHeight <= availableHeight {
            // 收紧组距，剩余高度分给 11 条字段，不拉宽分组或在卡片底下占位。
            let extraRowHeight = (availableHeight - diagnosticContentHeight) / AppLayout.diagnosticFieldCount
            diagnosticsCard(extraRowHeight: extraRowHeight)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // 小屏或大字溢出时，滚动整个诊断区，不在卡内套小滚动窗口。
            ScrollView(.vertical, showsIndicators: true) {
                diagnosticsCard()
            }
            .accessibilityIdentifier("diagnostics.list")
        }
    }

    private func diagnosticsCard(extraRowHeight: CGFloat = 0) -> some View {
        Card(title: "诊断与通信", spacing: AppLayout.diagnosticGap) {
            Text("只显示已经读到的数据；“未读取”不代表设备异常。")
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: AppLayout.diagnosticGap) {
                VStack(alignment: .leading, spacing: AppLayout.diagnosticGap) {
                    diagnosticGroupTitle("盒子回报")
                    diagnosticRow("连接状态", ble.state.text, extraRowHeight: extraRowHeight)
                    diagnosticRow("状态同步", engine.status == nil ? "未同步" : "已同步", extraRowHeight: extraRowHeight)
                    diagnosticRow("读取通道", diagnosticChannelText, extraRowHeight: extraRowHeight)
                    diagnosticRow("固件 flags", engine.status == nil ? "未读取" : String(format: "0x%02X", engine.flags), extraRowHeight: extraRowHeight)
                    diagnosticRow("3FD 设位计数", engine.status.map { "\($0.inj3fdSet)" } ?? "未读取", extraRowHeight: extraRowHeight)
                    diagnosticRow("3FD 清位计数", engine.status.map { "\($0.inj3fdClear)" } ?? "未读取", extraRowHeight: extraRowHeight)
                    diagnosticNote("计数来自盒子状态页；它们用于观察回读结果，不代表车辆功能已经通过实车验证。")
                }

                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: AppLayout.diagnosticGap) {
                    diagnosticGroupTitle("App 本地记录")
                    diagnosticRow("保存指令被 App 拦截", "\(engine.dangerBlocked) 次", extraRowHeight: extraRowHeight)
                    diagnosticNote("这是本机 App 的门禁计数，不是盒子上报的诊断数据。")
                }

                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: AppLayout.diagnosticGap) {
                    diagnosticGroupTitle("扩展诊断")
                    diagnosticRow("D1 固件调试帧", "未读取", extraRowHeight: extraRowHeight)
                    diagnosticRow("0x370 EPAS 数据", "未读取", extraRowHeight: extraRowHeight)
                    diagnosticNote("当前版本没有接入刷写台镜像站的 D1 主动上报或第 5 页 EPAS 侦察读取；这里不会用 0 代替未知。")
                }

                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: AppLayout.diagnosticGap) {
                    diagnosticGroupTitle("通信通道")
                    diagnosticRow("144/0 隐道分页", engine.channel == .covert ? "当前通道" : "未使用", extraRowHeight: extraRowHeight)
                    diagnosticRow("v5 / 0x82 分页", engine.channel == .v5 ? "当前通道" : "未使用", extraRowHeight: extraRowHeight, isLast: true)
                }
            }
        }
    }

    private var logDisclosure: some View {
        Button {
            if logPanelOpen { hasCopiedLog = false } else { followLog = true }
            withAnimation(drawerAnimation) { logPanelOpen.toggle() }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("运行日志")
                        .appFont(15, weight: .semibold)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(logSummaryCountText)
                        .appFont(12)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                Label(logPanelOpen ? "收起" : "展开",
                      systemImage: logPanelOpen ? "chevron.down" : "chevron.up")
                    .appFont(13, weight: .semibold)
                    .foregroundStyle(Theme.accent2)
                    .fixedSize()
            }
            .padding(.horizontal, AppLayout.cardInset)
            .padding(.vertical, 7)
            .frame(minHeight: AppLayout.logDisclosureMinHeight)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card2))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.lineSoft, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("log.disclosure")
        .accessibilityLabel("运行日志")
        .accessibilityValue(logSummaryCountText + (logPanelOpen ? "，已展开" : "，已收起"))
        .accessibilityHint(logPanelOpen ? "收起运行日志" : "向上展开运行日志")
        .accessibilitySortPriority(logPanelOpen ? 1 : 0)
    }

    private func logPanelHeight(in availableHeight: CGFloat) -> CGFloat {
        let largeText = logDynamicTypeSize.isAccessibilitySize
        let fraction: CGFloat = largeText ? 0.88 : 0.72
        let preferredMinimum: CGFloat = largeText ? 440 : 360
        return min(max(0, availableHeight - 8), max(preferredMinimum, availableHeight * fraction))
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("日志显示方式", selection: $logMode) {
                ForEach(LogDisplayMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: AppLayout.minimumHitSize)
            .accessibilityIdentifier("log.mode")
            .accessibilityHint("简洁显示关键事件，详细显示最近的原始数据；切换模式恢复跟随最新日志")
            .onChange(of: logMode) { _ in followLog = true }
            .layoutPriority(1)

            if !logDynamicTypeSize.isAccessibilitySize { logModeNotice }

            logTimeline
                .frame(minHeight: 0, maxHeight: .infinity)

            logActions
                .layoutPriority(1)
        }
        .padding(AppLayout.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.lineSoft, lineWidth: 1)
            .allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("运行日志面板")
        .accessibilityIdentifier("log.panel")
    }

    private var logModeNotice: some View {
        Text(logMode == .summary
             ? "后台数据已收起 \(ble.logStore.hiddenRoutineCount) 条 · 详细模式可查看"
             : "原始收发数据 · 仅显示最近 200 条")
            .appFont(12)
            .foregroundStyle(Theme.dim)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var logActions: some View {
        if logDynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                logExportButton
                logCopyButton
            }
        } else {
            HStack(spacing: 8) {
                logExportButton
                logCopyButton
            }
        }
    }

    private var logExportButton: some View {
        Button("导出诊断日志") { exportLog() }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("log.export")
    }

    private var logCopyButton: some View {
        Button { copyLog() } label: {
            Label(hasCopiedLog ? "已复制" : "复制日志", systemImage: "doc.on.doc")
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityIdentifier("log.copy")
        .accessibilityLabel("复制日志")
        .accessibilityValue(hasCopiedLog ? "已复制" : "尚未复制")
        .accessibilityHint("复制完整中文摘要和原始诊断记录到剪贴板")
    }

    private var diagnosticChannelText: String {
        guard ble.state == .ready else { return "未连接" }
        switch engine.channel {
        case .v5: return "v5 / 0x82"
        case .covert: return "144/0"
        case .none: return engine.isReading ? engine.readStage : "未确认"
        }
    }

    private func diagnosticGroupTitle(_ title: String) -> some View {
        Text(title)
            .appFont(13, weight: .semibold)
            .foregroundStyle(Theme.accent2)
            .accessibilityAddTraits(.isHeader)
    }

    private func diagnosticRow(_ label: String, _ value: String,
                               extraRowHeight: CGFloat, isLast: Bool = false) -> some View {
        Group {
            if logDynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .appFont(12)
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(value)
                        .appFont(13, design: .monospaced)
                        .foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                row(label, value)
            }
        }
        // 末行的额外行高放在文字上方；卡底仍只留既有内边距。
        .padding(.top, isLast ? extraRowHeight : extraRowHeight / 2)
        .padding(.bottom, isLast ? 0 : extraRowHeight / 2)
    }

    private func diagnosticNote(_ text: String) -> some View {
        Text(text)
            .appFont(12)
            .foregroundStyle(Theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var logSummaryCountText: String {
        "关键事件 \(ble.logStore.entries.count) 条"
    }

    private var diagnosticScrollRevision: DiagnosticScrollRevision {
        DiagnosticScrollRevision(count: ble.logStore.diagnosticLines.count,
                                 dropped: ble.logStore.droppedDiagnosticLines,
                                 lastLine: ble.logStore.diagnosticLines.last)
    }

    private var logTimeline: some View {
        // 先复制最近的原始数据，再枚举局部数组；不把切片索引用于源数组。
        let diagnosticLines = logMode == .detailed
            ? Array(ble.logStore.diagnosticLines.suffix(200)) : []
        return ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if logDynamicTypeSize.isAccessibilitySize { logModeNotice }
                    logBufferNote
                    if logMode == .summary {
                        if ble.logStore.entries.isEmpty {
                            Text("暂无关键事件。连接盒子后，这里会记录连接、操作结果和异常。")
                                .appFont(14)
                                .foregroundStyle(Theme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            ForEach(ble.logStore.entries) { entry in
                                logSummaryRow(entry)
                            }
                        }
                    } else if diagnosticLines.isEmpty {
                        Text("暂无原始数据。连接盒子后可在这里查看收发记录。")
                            .appFont(14)
                            .foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(diagnosticLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .appFont(14, design: .monospaced)
                                .foregroundStyle(Theme.textBody)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Color.clear.frame(height: 1).id("log-tail")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(.trailing, 4)
            }
            .id(logMode)
            .accessibilityIdentifier(logMode == .summary ? "log.summary.list" : "log.detail.list")
            .simultaneousGesture(DragGesture().onChanged { _ in followLog = false })
            .onAppear { scrollLogToTail(reader) }
            .onChange(of: ble.logStore.summaryRevision) { _ in
                if logMode == .summary { scrollLogToTail(reader) }
            }
            .onChange(of: diagnosticScrollRevision) { _ in
                if logMode == .detailed { scrollLogToTail(reader) }
            }
            .onChange(of: logMode) { _ in scrollLogToTail(reader) }
            .onChange(of: followLog) { _ in scrollLogToTail(reader) }
        }
    }

    private var logBufferNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("导出附带中文摘要和最近 \(XTLogStore.diagnosticLimit) 条原始记录。")
            if ble.logStore.droppedSummaryEntries > 0 || ble.logStore.droppedDiagnosticLines > 0 {
                Text("更早记录已移出：关键事件 \(ble.logStore.droppedSummaryEntries) 条、原始记录 \(ble.logStore.droppedDiagnosticLines) 条。")
            }
        }
        .appFont(12)
        .foregroundStyle(Theme.dim)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 4)
    }

    private func scrollLogToTail(_ reader: ScrollViewProxy) {
        guard logPanelOpen && followLog else { return }
        // 打开面板或切换模式后等新内容完成布局，再寻找尾部锚点。
        DispatchQueue.main.async {
            if logPanelOpen && followLog { reader.scrollTo("log-tail", anchor: .bottom) }
        }
    }

    private func logSummaryRow(_ entry: XTLogEntry) -> some View {
        let style = logLevelStyle(entry.level)
        let important = entry.level == .warning || entry.level == .error
        return VStack(alignment: .leading, spacing: 5) {
            Group {
                if logDynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        logTimestamp(entry)
                        logLevelLabel(entry.level)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        logTimestamp(entry)
                        logLevelLabel(entry.level)
                    }
                }
            }
            Text(entry.message)
                .appFont(14, weight: important ? .medium : .regular)
                .foregroundStyle(Theme.textBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if entry.repetitions > 1 {
                Text("已重复 \(entry.repetitions) 次")
                    .appFont(12)
                    .foregroundStyle(Theme.dim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(style.background))
        .accessibilityElement(children: .combine)
    }

    private func logTimestamp(_ entry: XTLogEntry) -> some View {
        Text(entry.timeText)
            .appFont(12, design: .monospaced)
            .foregroundStyle(Theme.dim)
    }

    private func logLevelLabel(_ level: XTLogLevel) -> some View {
        let style = logLevelStyle(level)
        return Label(level.rawValue, systemImage: style.symbol)
            .appFont(12, weight: .semibold)
            .foregroundStyle(style.color)
    }

    private func logLevelStyle(_ level: XTLogLevel) -> (symbol: String, color: Color, background: Color) {
        switch level {
        case .info: return ("info.circle", Theme.dim, .clear)
        case .success: return ("checkmark.circle", Theme.ok, .clear)
        case .warning: return ("exclamationmark.triangle.fill", Theme.warn, Theme.warnBg)
        case .error: return ("xmark.octagon.fill", Theme.err, Theme.errBg)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(k)
                .appFont(12)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Text(v)
                .appFont(13, design: .monospaced)
                .foregroundStyle(Theme.textBody)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 底部 Dock

    private var dock: some View {
        HStack(spacing: 0) {
            ForEach(DockTab.allCases) { t in
                Button {
                    tab = t
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).appFont(20)
                        Text(t.title).appFont(12, weight: tab == t ? .semibold : .medium)
                    }
                    .foregroundStyle(tab == t ? Theme.accent2 : Theme.dim)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .background(Theme.card.ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().fill(Theme.line).frame(height: 1), alignment: .top)
    }

    // MARK: 动作

    /// 扫 App 自己的 Documents / Inbox：Finder 文件共享、或「文件」App 里拖进来的 .bin
    private func scanLocalFirmware() {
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

    private func load(_ url: URL) {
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
        let fw = XTBoxEngine.firmware(fromFile: url, data: data)
        engine.selectedFirmware = fw
        closeFwPopup()
        ble.log("已选择本地固件：\(url.lastPathComponent) · \(fw.size) 字节")
        ble.log("  CRC \(fw.crcHex) · md5t \(fw.md5t)")
    }

    private func copyLog() {
        #if canImport(UIKit)
        // 与导出共用完整缓冲区及截断说明；只写剪贴板，不读取已有内容。
        UIPasteboard.general.string = ble.logStore.exportText
        hasCopiedLog = true
        #endif
    }

    private func exportLog() {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "xtbox-log-\(f.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try ble.logStore.exportText.write(to: url, atomically: true, encoding: .utf8)
            shareURL = url
            showShare = true
            ble.log("已导出诊断：\(name)")
        } catch {
            shareURL = nil
            showShare = false
            ble.log("日志导出失败：\(error.localizedDescription)")
            logExportErrorMessage = "诊断日志未保存，请检查手机可用存储空间后重试。\n\(error.localizedDescription)"
            showLogExportError = true
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            ForEach(ContentView.DockTab.allCases) { tab in
                ContentView(initialTab: tab)
                    .preferredColorScheme(.dark)
                    .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                    .previewDisplayName("13 Pro Max · \(tab.title)")
            }
            ContentView(initialTab: .switches)
                .preferredColorScheme(.dark)
                .environment(\.dynamicTypeSize, .accessibility3)
                .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                .previewDisplayName("13 Pro Max · 大字开关")
        }
    }
}
