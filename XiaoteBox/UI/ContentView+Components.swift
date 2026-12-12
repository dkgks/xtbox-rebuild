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

    static let bg = adaptive(0xF2F4F7, 0x0B0F14)
    static let card = adaptive(0xFFFFFF, 0x131A22)
    static let card2 = adaptive(0xE9EEF5, 0x1A2532)
    static let line = adaptive(0xD9E0E9, 0x344359, highLight: 0x7B8797, highDark: 0x8092AA)
    static let text = adaptive(0x16202B, 0xE6EDF3, highLight: 0x000000, highDark: 0xFFFFFF)
    static let textBody = adaptive(0x243447, 0xCAD6E3, highLight: 0x000000, highDark: 0xFFFFFF)
    static let dim = adaptive(0x536173, 0x9EADBF, highLight: 0x344155, highDark: 0xCBD5E1)
    static let accent = adaptive(0x1D4ED8, 0x60A5FA, highLight: 0x123BB4, highDark: 0x93C5FD)
    static let button = Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255)
    static let ok = adaptive(0x176A35, 0x4ADE80)
    static let okBg = adaptive(0xEAF7EE, 0x102B1D)
    static let warn = adaptive(0x855000, 0xFBBF24)
    static let warnBg = adaptive(0xFFF4D6, 0x30230E)
    static let err = adaptive(0xB42318, 0xFF8A80)
    static let errBg = adaptive(0xFFF0EE, 0x341B1B)
}

enum AppLayout {
    static let pageInset: CGFloat = 16
    static let cardInset: CGFloat = 16
    static let maximumWidth: CGFloat = 720
    static let minimumHitSize: CGFloat = 44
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
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
    }

    private var heading: some View {
        Text(title).font(.headline).foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var badgeView: some View {
        if let badge {
            Text(badge).font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Color.white : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(enabled ? Theme.button : Theme.card2))
            .opacity(configuration.isPressed ? 0.76 : 1)
            .contentShape(Rectangle())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Theme.accent : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card2))
            .opacity(configuration.isPressed ? 0.66 : 1)
            .contentShape(Rectangle())
    }
}

struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(enabled ? Theme.err : Theme.dim)
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(enabled ? Theme.errBg : Theme.card2))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(enabled ? Theme.err.opacity(0.42) : Theme.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(Rectangle())
    }
}

struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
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
            ContentView(initialTab: .firmware)
                .preferredColorScheme(.light)
                .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                .previewDisplayName("build26 · 浅色固件")
            ContentView(initialTab: .switches)
                .preferredColorScheme(.dark)
                .previewDevice(PreviewDevice(rawValue: "iPhone SE (3rd generation)"))
                .previewDisplayName("build26 · 小屏开关")
            ContentView(initialTab: .firmware)
                .environment(\.dynamicTypeSize, .accessibility3)
                .previewDevice(PreviewDevice(rawValue: "iPhone 13 Pro Max"))
                .previewDisplayName("build26 · 辅助功能字号")
        }
    }
}
