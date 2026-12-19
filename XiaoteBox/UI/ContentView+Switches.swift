//
//  ContentView+Switches.swift
//  小特盒子2.0 · build26
//  分区：辅助功能开关（读取 / 保存 / 全部关闭 / 专属固件确认）。
//

import SwiftUI
import Foundation

extension ContentView {
    // MARK: - Switches

    private var switchStateLabel: String {
        if ble.state != .ready { return "未连接" }
        if engine.isReading { return "正在读取" }
        return engine.status == nil ? "未读取" : "已读取"
    }

    var switchesSection: some View {
        ScrollView {
            VStack(spacing: 16) {
                if ble.state != .ready {
                    Card(title: "先连接盒子") {
                        Text("连接并同步状态后，可以查看和调整已识别的功能。灰色横线表示状态未知。")
                            .font(.callout).foregroundStyle(Theme.textBody)
                        Button("前往连接") { tab = .link }.buttonStyle(PrimaryButtonStyle())
                    }
                }

                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("辅助功能开关")
                            .font(.title3.weight(.bold)).foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Text(switchStateLabel)
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.dim)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().fill(Theme.card2))
                            .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                            .accessibilityIdentifier("switch-state-badge")
                    }

                    Text("小特盒子原有功能不受影响；不同车型及车机软件版本可能存在差异，不保证所有车辆的功能均可用。")
                        .font(.callout.weight(.medium)).foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)

                    switchProfilePicker

                    if typeSize.isAccessibilitySize {
                        VStack(spacing: 8) {
                            readSwitchesButton
                            allOffButton
                        }
                    } else {
                        HStack(spacing: 10) {
                            readSwitchesButton
                            allOffButton
                        }
                    }

                    Text("读取状态后再调整开关；写入结果以小特盒子回读为准。")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    feedbackView(engine.stateFeedback, identifier: "switch-state-feedback")
                    feedbackView(engine.bulkSwitchFeedback, identifier: "switch-all-off-feedback",
                                 haptics: true)
                }
                .padding(AppLayout.cardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("switches.header-card")

                ForEach(Self.standardSwitchGroups) { group in
                    switchCard(group)
                }
                additionalSwitchSection
                Text(engine.switchProfile == .localClone
                     ? "标准固件高级开关是否生效，取决于当前盒子固件报告的能力与车辆条件；全部关闭会保留绿灯续行、高速自动暂停与转向灯拨杆类型。"
                     : "功能是否实际生效，取决于当前固件和车辆条件。状态已保存不代表已完成实车验证。")
                    .font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, AppLayout.pageInset).padding(.bottom, 20)
        }
        .accessibilityIdentifier("switches.content")
        .confirmationDialog("确认关闭全部功能开关？", isPresented: $showAllOffConfirmation,
                            titleVisibility: .visible) {
            Button("全部关闭", role: .destructive) {
                guard !deviceOperationBusy, !otaBusy else { return }
                Task { await engine.allOff() }
            }
            .accessibilityIdentifier("switch-all-off-confirm")
            Button("取消", role: .cancel) {}
        } message: {
            Text(allOffConfirmationMessage)
        }
        .alert(localRiskTitle, isPresented: $showLocalRiskConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认开启", role: .destructive) {
                let id = localRiskItemID
                guard !id.isEmpty else { return }
                AppHaptics.warning()
                Task { await engine.toggle(id, confirmed: true) }
            }
        } message: {
            Text(localRiskMessage)
        }
    }

    private var allOffConfirmationMessage: String {
        engine.switchProfile == .localClone
            ? "将写入已识别的功能开关并逐项回读确认；绿灯续行、高速自动暂停与转向灯拨杆类型保持原状态。结果以盒子回读为准。"
            : "将写入已识别的功能开关并逐项回读确认；绿灯续行与高速自动暂停保持原状态。结果以盒子回读为准。"
    }

    @ViewBuilder
    private var switchProfilePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("开关方案", selection: Binding(
                get: { engine.switchProfile },
                set: { profile in _ = engine.setSwitchProfile(profile) }
            )) {
                ForEach(XiaoteBoxEngine.SwitchProfile.allCases) { profile in
                    Text(profile.title).tag(profile)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!engine.canChangeSwitchProfile || deviceOperationBusy || otaBusy)
            .accessibilityIdentifier("switch-profile-picker")
            Text(engine.switchProfile == .localClone
                 ? "当前：标准固件开关。0x20 / 0x40 / 0x80 及扩展位与 V3固件方案不同；高级项按盒子固件报告的能力开放。"
                 : "当前：V3固件开关。EAP 与召唤解锁需先手动确认专属固件。")
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var additionalSwitchSection: some View {
        if engine.switchProfile == .localClone {
            VStack(alignment: .leading, spacing: 12) {
                Text("标准固件高级功能").font(.headline).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 4)
                ForEach(Self.localCloneSwitchGroups) { group in
                    switchCard(group)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("新增功能").font(.headline).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 4)
                ForEach(Self.additionalSwitches) { item in
                    switchCard(SwitchGroup(main: item))
                }
                if ble.state == .ready { v3FirmwareControls }
            }
        }
    }

    private var readSwitchesButton: some View {
        Button {
            Task { await engine.readState() }
        } label: {
            HStack(spacing: 8) {
                if engine.isReading { ProgressView().tint(.white).controlSize(.small) }
                Text(engine.isReading ? "正在读取…" : "读取当前开关")
            }
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(ble.state != .ready || deviceOperationBusy || otaBusy)
        .accessibilityIdentifier("switch-state-refresh")
    }

    private var allOffButton: some View {
        Button {
            AppHaptics.warning()
            showAllOffConfirmation = true
        } label: {
            HStack(spacing: 8) {
                if engine.allOffBusy { ProgressView().controlSize(.small).tint(Theme.err) }
                Text(engine.allOffBusy ? "正在关闭…" : "全部关闭")
            }
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumHitSize)
        }
        .buttonStyle(DestructiveButtonStyle())
        .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
        .accessibilityIdentifier("switch-all-off")
    }

    private var v3FirmwareControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            adaptiveActions {
                if engine.v3FirmwareConfirmed {
                    Button("清除固件确认") { _ = engine.clearCurrentV3FirmwareConfirmation() }
                        .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                        .accessibilityIdentifier("switch-v3-reset")
                } else {
                    Button("确认专属固件") { showV3FirmwareConfirmation = true }
                        .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                        .accessibilityIdentifier("switch-v3-entry")
                }
            }
            Text(engine.v3FirmwareConfirmed ? "本次连接的专属固件类型已由你确认。"
                 : "EAP 与召唤需先确认盒子实际安装了专属固件；选择待刷文件不会确认设备能力。")
                .font(.footnote).foregroundStyle(Theme.dim)
        }
    }

    private func switchCard(_ group: SwitchGroup) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switchRow(group.main)
            if !group.additions.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(group.additions) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            Divider().overlay(Theme.line)
                            switchRow(item, isAdditional: true)
                        }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.line).frame(width: 2)
                        .accessibilityHidden(true)
                }
                .padding(.leading, typeSize.isAccessibilitySize ? 4 : 8)
                Text("附加设置分别保存，切换时仅修改当前项。")
                    .font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(AppLayout.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .accessibilityIdentifier("switch-card-\(group.id)")
    }

    private func switchRow(_ item: SwitchItem, isAdditional: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if isAdditional {
                Text("附加设置").font(.footnote.weight(.medium)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if typeSize >= .xxxLarge {
                VStack(alignment: .leading, spacing: 8) {
                    switchTitle(item)
                    switchControl(item).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    switchTitle(item)
                    Spacer(minLength: 0)
                    switchControl(item)
                }
            }
            Text(engine.switchProfile == .localClone
                 ? (item.localCloneDescription ?? item.description) : item.description)
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let tip = item.inlineTip {
                Text(tip).font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if engine.switchProfile == .localClone
                && engine.localCloneCapability(item.id) == .unsupported {
                StatusLabel(text: "需内测固件", symbol: "info.circle", color: Theme.dim)
            } else if item.specialFirmware && !engine.v3FirmwareConfirmed {
                StatusLabel(text: "需确认当前固件", symbol: "info.circle", color: Theme.dim)
            }
            feedbackView(engine.switchFeedback[item.id] ?? .idle,
                         identifier: "switch-feedback-\(item.id)",
                         haptics: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func switchTitle(_ item: SwitchItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.label).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if item.experimental {
                Text("实验性").font(.footnote.weight(.medium)).foregroundStyle(Theme.warn)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.warnBg))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func switchControl(_ item: SwitchItem) -> some View {
        if let value = engine.recognizedSwitchValue(item.id) {
            HStack(spacing: 6) {
                if engine.pendingSwitch == item.id {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                if let offLabel = item.offLabel, let onLabel = item.onLabel {
                    Text(value ? onLabel : offLabel)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.textBody)
                        .frame(minWidth: 48, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                Toggle(item.label, isOn: Binding(get: { value }, set: { requested in
                    guard requested != value else { return }
                    if requested, let message = item.confirmMessage {
                        localRiskItemID = item.id
                        localRiskTitle = "确认开启「\(item.label)」？"
                        localRiskMessage = message
                        showLocalRiskConfirmation = true
                        return
                    }
                    AppHaptics.selection()
                    Task { await engine.toggle(item.id) }
                }))
                .labelsHidden().tint(Theme.accent)
                .disabled(!engine.canEditRecognizedSwitches || deviceOperationBusy || otaBusy)
                .frame(minWidth: 52, minHeight: AppLayout.minimumHitSize)
                .accessibilityLabel(item.label)
                .accessibilityHint("仅修改此项，结果以盒子回读为准")
                .accessibilityValue(switchAccessibilityValue(item, value: value))
                .accessibilityIdentifier("feature-switch-\(item.id)")
            }
        } else {
            Text("—").font(.body.weight(.medium)).foregroundStyle(Theme.dim)
                .frame(width: 52, height: AppLayout.minimumHitSize)
                .background(Capsule().fill(Theme.card2))
                .accessibilityLabel("\(item.label)，状态未知")
                .accessibilityIdentifier("feature-switch-\(item.id)")
        }
    }

    private func switchAccessibilityValue(_ item: SwitchItem, value: Bool) -> String {
        if let offLabel = item.offLabel, let onLabel = item.onLabel {
            return value ? onLabel : offLabel
        }
        return value ? "已开启" : "已关闭"
    }

    func feedbackView(_ feedback: XiaoteBoxEngine.OperationFeedback,
                      identifier: String,
                      haptics: Bool = false) -> some View {
        Group {
            if let message = feedback.message {
                HStack(alignment: .top, spacing: 8) {
                    switch feedback {
                    case .working: ProgressView().controlSize(.small)
                    case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                    case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.err)
                    case .idle: EmptyView()
                    }
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(feedback.isFailure ? Theme.err : Theme.dim)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(identifier)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: feedback)
        .onChange(of: feedback) { newValue in
            guard haptics else { return }
            switch newValue {
            case .success: AppHaptics.success()
            case .failure: AppHaptics.error()
            default: break
            }
        }
    }
}
