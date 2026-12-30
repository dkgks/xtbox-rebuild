//
//  ContentView+Components.swift
//  小特盒子2.0 · build26
//  公共视觉组件：语义色板、布局常量、Card、四个按钮样式、StatusLabel、
//  Sheet 定尺、日志滚动锚点，以及预览。
//

import SwiftUI
import Foundation
import UIKit

// MARK: - Semantic appearance

enum Theme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32,
                                 highLight: UInt32? = nil, highDark: UInt32? = nil) -> Color {
        Color(UIColor { traits in
            let darkMode = traits.userInterfaceStyle == .dark
            let high = traits.accessibilityContrast == .high
            let hex = darkMode ? (high ? highDark ?? dark : dark)
                               : (high ? highLight ?? light : light)
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    // 参考 xiaote hub 深色视觉：黑底、深灰卡片、#0066FF 强调；浅色保留等价对照。
    static let bg = adaptive(0xF4F6FA, 0x000000, highLight: 0xFFFFFF, highDark: 0x000000)
    static let card = adaptive(0xFFFFFF, 0x222325, highLight: 0xFFFFFF, highDark: 0x222325)
    static let card2 = adaptive(0xEEF1F6, 0x1A1B1D, highLight: 0xE6EAF1, highDark: 0x1A1B1D)
    static let line = adaptive(0xDCE2EB, 0x2F343D, highLight: 0x8A94A6, highDark: 0x8092AA)
    static let text = adaptive(0x111827, 0xFFFFFF, highLight: 0x000000, highDark: 0xFFFFFF)
    static let textBody = adaptive(0x344054, 0xD8DDE5, highLight: 0x000000, highDark: 0xFFFFFF)
    static let dim = adaptive(0x667085, 0x858D99, highLight: 0x475467, highDark: 0xCBD5E1)
    static let accent = adaptive(0x0066FF, 0x4D94FF, highLight: 0x0047B3, highDark: 0x99C2FF)
    static let button = Color(red: 0, green: 102 / 255, blue: 1)
    static let ok = adaptive(0x128A4A, 0x1BD26D, highLight: 0x0B6B39, highDark: 0x7DE8A8)
    static let okBg = adaptive(0xE8F7EE, 0x102B1D)
    static let warn = adaptive(0x9A6700, 0xFBBF24, highLight: 0x7A5200, highDark: 0xFFD866)
    static let warnBg = adaptive(0xFFF4D6, 0x30230E)
    static let err = adaptive(0xC62828, 0xFF5A5F, highLight: 0xA01818, highDark: 0xFF9A9D)
    static let errBg = adaptive(0xFFF0EE, 0x341B1B)
}

enum AppLayout {
    static let pageInset: CGFloat = 20
    static let cardInset: CGFloat = 16
    static let maximumWidth: CGFloat = 720
    static let minimumHitSize: CGFloat = 44
    static let cardRadius: CGFloat = 20
    static let controlRadius: CGFloat = 24
}

/// 统一的左右对齐信息行：普通字号左右两端对齐，辅助功能字号上下堆叠。
struct LabelValueRow: View {
    let title: String
    let value: String
    var monospaced = false
    var boldValue = false
    var valueColor: Color = Theme.text
    var selectable = false
    var valueIdentifier: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    titleText
                    valueText
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    titleText
                    Spacer(minLength: 8)
                    valueText.multilineTextAlignment(.trailing)
                }
            }
        }
    }

    private var titleText: some View {
        Text(title).font(.footnote).foregroundStyle(Theme.dim)
    }

    private var valueFont: Font {
        if monospaced {
            return boldValue ? .callout.monospaced().weight(.medium) : .callout.monospaced()
        }
        return boldValue ? .callout.weight(.medium) : .callout
    }

    private var baseValue: some View {
        Text(value)
            .font(valueFont)
            .foregroundStyle(valueColor)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var identifiedValue: some View {
        if let valueIdentifier {
            baseValue.accessibilityIdentifier(valueIdentifier)
        } else {
            baseValue
        }
    }

    @ViewBuilder private var valueText: some View {
        if selectable {
            identifiedValue.textSelection(.enabled)
        } else {
            identifiedValue
        }
    }
}

struct Card<Content: View>: View {
    let title: String
    var badge: String? = nil
    private let content: () -> Content
    @Environment(\.dynamicTypeSize) private var typeSize

    init(title: String, badge: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.badge = badge
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { heading; badgeView }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    heading
                    Spacer(minLength: 0)
                    badgeView
                }
            }
            content()
        }
        .padding(AppLayout.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var heading: some View {
        Text(title).font(.headline).foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var badgeView: some View {
        if let badge {
            Text(badge).font(.footnote).foregroundStyle(Theme.dim)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous)
                .stroke(Theme.line.opacity(0.55), lineWidth: 1))
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurface())
    }
}

// MARK: - Edge swipe back

/// 重新启用导航栈的原生左边缘右滑返回手势。
/// SwiftUI 自定义返回按钮会隐藏系统返回键，系统随之禁用 interactivePopGestureRecognizer；
/// 这里在子页面出现时把它的 delegate 接回来，手势仍由 UIKit 原生交互式转场驱动。
private final class EdgeSwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigationController else { return false }
        return navigationController.viewControllers.count > 1
            && navigationController.transitionCoordinator == nil
    }
}

final class EdgeSwipeBackHost: UIViewController {
    private let gestureDelegate = EdgeSwipeBackDelegate()
    private weak var attachedRecognizer: UIGestureRecognizer?
    private var previousDelegate: UIGestureRecognizerDelegate?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        DispatchQueue.main.async { [weak self] in self?.attach() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attach()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        detach()
    }

    func attach() {
        guard let navigationController,
              let recognizer = navigationController.interactivePopGestureRecognizer else { return }
        if attachedRecognizer !== recognizer {
            previousDelegate = recognizer.delegate
            attachedRecognizer = recognizer
        }
        gestureDelegate.navigationController = navigationController
        recognizer.delegate = gestureDelegate
        recognizer.isEnabled = true
    }

    private func detach() {
        guard let recognizer = attachedRecognizer,
              (recognizer.delegate as AnyObject?) === gestureDelegate else { return }
        recognizer.delegate = previousDelegate
        attachedRecognizer = nil
        previousDelegate = nil
    }
}

struct EdgeSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EdgeSwipeBackHost {
        EdgeSwipeBackHost()
    }

    func updateUIViewController(_ uiViewController: EdgeSwipeBackHost, context: Context) {
        DispatchQueue.main.async { [weak uiViewController] in uiViewController?.attach() }
    }
}

/// 子页面统一外壳：深色背景、内联标题、自定义返回按钮与统一的返回标识。
struct DetailPage<Content: View>: View {
    let title: String
    let backIdentifier: String
    private let onBack: (() -> Void)?
    private let content: () -> Content
    @Environment(\.presentationMode) private var presentationMode

    init(title: String, backIdentifier: String, onBack: (() -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.backIdentifier = backIdentifier
        self.onBack = onBack
        self.content = content
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            content()
                .frame(maxWidth: AppLayout.maximumWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .navigationBarTitle(title, displayMode: .inline)
        .navigationBarHidden(false)
        .navigationBarBackButtonHidden(true)
        .navigationBarItems(leading: Button {
            onBack?()
            presentationMode.wrappedValue.dismiss()
        } label: {
            Label("返回", systemImage: "chevron.left")
        }
        .accessibilityIdentifier(backIdentifier))
        .tint(Theme.accent)
        .background(EdgeSwipeBackEnabler())
    }
}

/// 运行日志页外壳：复用子页面导航壳，并在进入/离开时整理日志状态。
struct RuntimeLogPageContainer<Content: View>: View {
    let onAppearAction: () -> Void
    let onBack: () -> Void
    private let content: () -> Content

    init(onAppearAction: @escaping () -> Void,
         onBack: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.onAppearAction = onAppearAction
        self.onBack = onBack
        self.content = content
    }

    var body: some View {
        DetailPage(title: "运行日志", backIdentifier: "log.detail.back", onBack: onBack) {
            content()
        }
        .onAppear(perform: onAppearAction)
        .onDisappear(perform: onBack)
    }
}

// MARK: - Haptics
// 触觉生成器按需创建，调用点都位于主线程的视图/反馈回调。

/// 与视觉结果同一帧触发的触觉反馈；克制使用，只用于操作结果与破坏性确认。
@MainActor
enum AppHaptics {
    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    static func warning() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)
    }

    static func error() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
    }

    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
}

/// iOS 16 起为进度百分比提供数字滚动过渡；旧系统保持纯文本更新。
struct NumericTextTransition: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Color.white : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: AppLayout.controlRadius, style: .continuous)
                .fill(enabled ? Theme.button.opacity(configuration.isPressed ? 0.86 : 1) : Theme.card2))
            .opacity(configuration.isPressed ? 0.94 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Theme.accent : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: AppLayout.controlRadius, style: .continuous)
                .fill(configuration.isPressed && enabled ? Theme.line.opacity(0.7) : Theme.card2))
            .opacity(configuration.isPressed ? 0.86 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Theme.err : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: AppLayout.controlRadius, style: .continuous)
                .fill(enabled ? (configuration.isPressed ? Theme.err.opacity(0.16) : Theme.errBg) : Theme.card2))
            .overlay(RoundedRectangle(cornerRadius: AppLayout.controlRadius, style: .continuous)
                .stroke(enabled ? Theme.err.opacity(0.42) : Theme.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct RowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(enabled && configuration.isPressed ? Theme.card2.opacity(0.75) : Color.clear))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.42 : (configuration.isPressed ? 0.72 : 1))
            .scaleEffect(enabled && configuration.isPressed && !reduceMotion ? 0.99 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 仅图标按钮（如删除）：保留 44pt 热区，同时给出按压底色与轻微缩放。
struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.4 : (configuration.isPressed ? 0.62 : 1))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(configuration.isPressed ? Theme.errBg : Color.clear))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// 双选项胶囊的统一外观（开关页与表盘型号选择共用）。
    func pillStyle(selected: Bool, enabled: Bool = true, expands: Bool = false) -> some View {
        self
            .font(.footnote.weight(.semibold))
            .foregroundStyle(selected ? Color.white : Theme.textBody)
            .padding(.horizontal, 12)
            .frame(maxWidth: expands ? CGFloat.infinity : nil, minHeight: AppLayout.minimumHitSize)
            .background(Capsule().fill(selected ? Theme.button : Theme.card2))
            .overlay(Capsule().stroke(selected ? Color.clear : Theme.line.opacity(0.65), lineWidth: 1))
            .opacity(enabled ? 1 : 0.45)
    }
}

struct StatusLabel: View {
    let text: String
    let symbol: String
    let color: Color
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.footnote.weight(.medium)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

struct SheetSizing: ViewModifier {
    var fullHeight = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            if fullHeight {
                content.presentationDetents([.large]).presentationDragIndicator(.visible)
            } else {
                content.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
        } else {
            content
        }
    }
}

struct LogTailPositionKey: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Preview

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            ContentView()
                .preferredColorScheme(.light)
                .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                .previewDisplayName("build26 · 浅色首页")
            ContentView()
                .preferredColorScheme(.dark)
                .previewDevice(PreviewDevice(rawValue: "iPhone SE (3rd generation)"))
                .previewDisplayName("build26 · 小屏首页")
            ContentView()
                .environment(\.dynamicTypeSize, .accessibility3)
                .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                .previewDisplayName("build26 · 首页辅助功能字号")
        }
    }
}
