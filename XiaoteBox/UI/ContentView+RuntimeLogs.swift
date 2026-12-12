//
//  ContentView+RuntimeLogs.swift
//  小特盒子2.0 · build26
//  分区：运行日志（入口卡片 / 面板 / 时间线 / 分级样式 / 跟随滚动）。
//

import SwiftUI
import Foundation

extension ContentView {
    // MARK: - Runtime logs

    private var extremeLogType: Bool { typeSize >= .accessibility4 }

    var logDisclosure: some View {
        let latest = ble.logStore.entries.last
        let count = ble.logStore.entries.count
        let message = latest?.message ?? "连接盒子后，这里会记录连接、操作结果和异常。"
        return Card(title: "运行日志", badge: count == 0 ? "暂无记录" : "\(count) 条") {
            Button {
                openRuntimeLogFromDiagnostic()
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let latest {
                            Text(latest.timeText).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                            Label(latest.level.rawValue, systemImage: logLevelStyle(latest.level).symbol)
                                .font(.caption).foregroundStyle(logLevelStyle(latest.level).color)
                            if latest.repetitions > 1 {
                                Text("×\(latest.repetitions)").font(.caption).foregroundStyle(Theme.dim)
                            }
                        } else {
                            Text("最近事件").font(.footnote).foregroundStyle(Theme.dim)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 4) {
                            Text("查看")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote.weight(.medium)).foregroundStyle(Theme.accent)
                    }
                    Text(message).font(.callout).foregroundStyle(Theme.textBody)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("log.preview.message")
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("运行日志，最新：\(message)")
            .accessibilityValue("关键事件 \(count) 条，查看全部")
            .accessibilityHint("打开完整运行日志")
            .accessibilityIdentifier("log.disclosure")
        }
    }

    private func openRuntimeLogFromDiagnostic() {
        hasCopiedLog = false
        followLog = true
        logExplicitPause = false
        logUserDragging = false
        logScrollRequest += 1
        logDetailPresented = true
    }

    func closeRuntimeLog() {
        logDetailPresented = false
        hasCopiedLog = false
        logUserDragging = false
    }

    func logPanel(active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("关键事件 · \(ble.logStore.entries.count) 条")
                        .font(.footnote).foregroundStyle(Theme.dim)
                    Text("原始记录 · \(min(200, ble.logStore.diagnosticLines.count)) 条")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 0)
                if extremeLogType {
                    Menu {
                        Button { exportLog() } label: { Label("导出", systemImage: "square.and.arrow.up") }
                            .accessibilityLabel("导出诊断日志")
                            .accessibilityIdentifier("log.export")
                        Button { copyLog() } label: { Label(hasCopiedLog ? "已复制" : "复制日志", systemImage: "doc.on.doc") }
                            .accessibilityLabel("复制日志")
                            .accessibilityValue(hasCopiedLog ? "已复制" : "尚未复制")
                            .accessibilityIdentifier("log.copy")
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.body).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("日志操作")
                    .accessibilityIdentifier("log.actions")
                }
            }
            .accessibilityIdentifier("log.panel.header")
            Picker("日志显示方式", selection: $logMode) {
                ForEach(LogDisplayMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented).frame(minHeight: 44)
            .accessibilityIdentifier("log.mode")
            .onChange(of: logMode) { _ in
                logExplicitPause = false
                followLog = true
                logScrollRequest += 1
            }
            HStack(spacing: 8) {
                Button {
                    followLog.toggle()
                    logExplicitPause = !followLog
                    if followLog { logScrollRequest += 1 }
                } label: {
                    Label(followLog ? "暂停跟随" : "继续跟随",
                          systemImage: followLog ? "pause.circle" : "play.circle")
                        .font(.footnote.weight(.medium)).frame(minHeight: 44)
                }
                .buttonStyle(RowButtonStyle()).foregroundStyle(Theme.accent)
                .accessibilityIdentifier("log.follow")
                .accessibilityValue(followLog ? "跟随最新" : "已暂停")
                Spacer(minLength: 0)
                if !followLog && !extremeLogType {
                    Button {
                        logExplicitPause = false
                        followLog = true
                        logScrollRequest += 1
                    } label: {
                        Label("最新", systemImage: "arrow.down.to.line")
                            .font(.footnote.weight(.medium)).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(RowButtonStyle()).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("log.latest")
                }
            }
            if otaBusy {
                ProgressView(value: engine.otaProgress).tint(Theme.accent)
                    .accessibilityLabel("固件刷写进度")
            }
            logTimeline(active: active).frame(minHeight: 60, maxHeight: .infinity)
            if !extremeLogType {
                adaptiveActions {
                    Button { exportLog() } label: { Label("导出", systemImage: "square.and.arrow.up") }
                        .accessibilityLabel("导出诊断日志").accessibilityIdentifier("log.export")
                    Button { copyLog() } label: {
                        Label(hasCopiedLog ? "已复制" : "复制", systemImage: "doc.on.doc")
                    }
                    .accessibilityLabel("复制日志")
                    .accessibilityValue(hasCopiedLog ? "已复制" : "尚未复制")
                    .accessibilityHint("复制完整中文摘要和原始诊断记录")
                    .accessibilityIdentifier("log.copy")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("log.panel")
        .accessibilityAction(.escape) { closeRuntimeLog() }
        .onAppear { if active { logScrollRequest += 1 } }
        .onChange(of: active) { visible in
            if visible { logScrollRequest += 1 }
        }
    }

    private func logTimeline(active: Bool) -> some View {
        let diagnosticLines = logMode == .detailed ? Array(ble.logStore.diagnosticLines.suffix(200)) : []
        return GeometryReader { viewport in
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if logMode == .summary {
                            if ble.logStore.entries.isEmpty {
                                Text("暂无关键事件。连接盒子后，这里会记录连接、操作结果和异常。")
                                    .font(.body).foregroundStyle(Theme.dim)
                            }
                            ForEach(ble.logStore.entries) { entry in logSummaryRow(entry) }
                        } else if diagnosticLines.isEmpty {
                            Text("暂无原始数据。连接后可查看收发记录。")
                                .font(.body).foregroundStyle(Theme.dim)
                        } else {
                            ForEach(Array(diagnosticLines.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.callout.monospaced()).foregroundStyle(Theme.textBody)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Color.clear.frame(height: 1).id("log-tail")
                            .background(GeometryReader { tail in
                                Color.clear.preference(key: LogTailPositionKey.self,
                                                       value: tail.frame(in: .named("log.viewport")).maxY)
                            })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 4).textSelection(.enabled)
                }
                .coordinateSpace(name: "log.viewport")
                .accessibilityIdentifier(logMode == .summary ? "log.summary.list" : "log.detail.list")
                .simultaneousGesture(DragGesture(minimumDistance: 8)
                    .onChanged { _ in
                        logUserDragging = true
                        logExplicitPause = false
                        followLog = false
                    }
                    .onEnded { _ in
                        logUserDragging = false
                        if logTailVisible { followLog = true }
                    })
                .onPreferenceChange(LogTailPositionKey.self) { position in
                    guard active else { return }
                    logTailVisible = position >= 0 && position <= viewport.size.height + 12
                    if logTailVisible && !logUserDragging && !logExplicitPause { followLog = true }
                }
                .onAppear { if active { scrollLogToTail(reader) } }
                .onChange(of: ble.logStore.summaryRevision) { _ in
                    if active && logMode == .summary { scrollLogToTail(reader) }
                }
                .onChange(of: ble.logStore.diagnosticLines.last) { _ in
                    if active && logMode == .detailed { scrollLogToTail(reader) }
                }
                .onChange(of: logScrollRequest) { _ in if active { scrollLogToTail(reader) } }
                .onChange(of: active) { visible in if visible { scrollLogToTail(reader) } }
            }
        }
    }

    private func scrollLogToTail(_ reader: ScrollViewProxy) {
        guard logDetailPresented && followLog else { return }
        DispatchQueue.main.async {
            guard logDetailPresented && followLog else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { reader.scrollTo("log-tail", anchor: .bottom) }
        }
    }

    private func logSummaryRow(_ entry: XTLogEntry) -> some View {
        let style = logLevelStyle(entry.level)
        return VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.timeText).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                    Label(entry.level.rawValue, systemImage: style.symbol).font(.footnote).foregroundStyle(style.color)
                }
            } else {
                HStack(spacing: 10) {
                    Text(entry.timeText).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                    Label(entry.level.rawValue, systemImage: style.symbol).font(.caption).foregroundStyle(style.color)
                }
            }
            Text(entry.message).font(.callout).foregroundStyle(Theme.textBody)
                .fixedSize(horizontal: false, vertical: true)
            if entry.repetitions > 1 {
                Text("已重复 \(entry.repetitions) 次").font(.caption).foregroundStyle(Theme.dim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(style.background))
        .accessibilityElement(children: .combine)
    }

    private func logLevelStyle(_ level: XTLogLevel) -> (symbol: String, color: Color, background: Color) {
        switch level {
        case .info: return ("info.circle", Theme.dim, Theme.card2)
        case .success: return ("checkmark.circle", Theme.ok, Theme.card2)
        case .warning: return ("exclamationmark.triangle.fill", Theme.warn, Theme.warnBg)
        case .error: return ("xmark.octagon.fill", Theme.err, Theme.errBg)
        }
    }
}
