//
//  ContentView+Switches.swift
//  小特盒子2.0 · build26
//  分区：辅助功能开关（读取 / 保存 / 全部关闭 / 方案切换）。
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
                        DismissToPreviousButton(title: "返回首页连接")
                    }
                }

                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("辅助功能开关")
                            .font(.system(.title, design: .rounded).weight(.bold))
                            .foregroundStyle(Theme.text)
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
                .background(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous)
                    .stroke(Theme.line.opacity(0.55), lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("switches.header-card")

                ForEach(Self.standardSwitchGroups) { group in
                    switchCard(group)
                }
                additionalSwitchSection
                if ble.state == .ready && !engine.isReading {
                    Text(switchFooterNote)
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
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
        switch engine.switchProfile {
        case .localClone:
            return "将写入已识别的功能开关并逐项回读确认；绿灯续行、高速自动暂停与转向灯拨杆类型保持原状态。结果以盒子回读为准。"
        case .standard:
            return "将写入已识别的功能开关并逐项回读确认；绿灯续行与高速自动暂停保持原状态。结果以盒子回读为准。"
        case .unknown:
            return "将关闭已识别的基础功能开关并逐项回读确认；未识别的高级功能位保持原状态。结果以盒子回读为准。"
        }
    }

    private var switchFooterNote: String {
        switch engine.switchProfile {
        case .localClone:
            return "标准固件高级开关是否生效，取决于当前盒子固件报告的能力与车辆条件；全部关闭会保留绿灯续行、高速自动暂停与转向灯拨杆类型。"
        case .standard:
            return "V3固件高级功能是否实际生效，取决于当前固件和车辆条件。状态已保存不代表已完成实车验证。"
        case .unknown:
            return "固件类型未识别；高级功能需手动选择方案后才会显示和写入。"
        }
    }

    private var switchProfileHint: String {
        if ble.state != .ready {
            return "连接并读取后自动识别固件类型。"
        }
        if let manual = engine.manualSwitchProfile {
            return "手动选择：\(manual.title)。"
        }
        if engine.isReading {
            return "正在读取固件信息…"
        }
        switch engine.switchProfile {
        case .localClone:
            return "已自动识别：标准固件。"
        case .standard:
            return "已自动识别：V3固件。"
        case .unknown:
            return "无法自动识别固件类型；请手动选择高级功能方案。"
        }
    }

    private var switchProfilePickerDisabled: Bool {
        !engine.canChangeSwitchProfile || deviceOperationBusy || otaBusy
    }

    private func selectSwitchProfile(_ profile: XiaoteBoxEngine.SwitchProfile?) {
        if let profile {
            _ = engine.setSwitchProfile(profile)
        } else {
            _ = engine.useAutoSwitchProfile()
        }
    }

    @ViewBuilder
    private func switchProfileOptionButton(_ title: String,
                                           profile: XiaoteBoxEngine.SwitchProfile?,
                                           active: Bool) -> some View {
        Group {
            if active {
                Button(title) { selectSwitchProfile(profile) }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button(title) { selectSwitchProfile(profile) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .disabled(switchProfilePickerDisabled)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("switch-profile-option-\(profile?.rawValue ?? "auto")")
    }

    @ViewBuilder
    private var switchProfilePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    switchProfileOptionButton("自动", profile: nil,
                                              active: engine.manualSwitchProfile == nil)
                    switchProfileOptionButton(XiaoteBoxEngine.SwitchProfile.localClone.title,
                                              profile: .localClone,
                                              active: engine.manualSwitchProfile == .localClone)
                    switchProfileOptionButton(XiaoteBoxEngine.SwitchProfile.standard.title,
                                              profile: .standard,
                                              active: engine.manualSwitchProfile == .standard)
                }
            } else {
                Picker("高级功能方案", selection: Binding<XiaoteBoxEngine.SwitchProfile?>(
                    get: { engine.manualSwitchProfile },
                    set: { selectSwitchProfile($0) }
                )) {
                    Text("自动").tag(Optional<XiaoteBoxEngine.SwitchProfile>.none)
                    Text(XiaoteBoxEngine.SwitchProfile.localClone.title)
                        .tag(Optional<XiaoteBoxEngine.SwitchProfile>.some(.localClone))
                    Text(XiaoteBoxEngine.SwitchProfile.standard.title)
                        .tag(Optional<XiaoteBoxEngine.SwitchProfile>.some(.standard))
                }
                .pickerStyle(.segmented)
                .disabled(switchProfilePickerDisabled)
                .accessibilityIdentifier("switch-profile-picker")
            }
            Text(switchProfileHint)
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("switch-profile-hint")
        }
    }

    @ViewBuilder
    private var additionalSwitchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("高级功能").font(.headline).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)
            switchProfilePicker
                .padding(.horizontal, 4)
            if engine.isReading && engine.manualSwitchProfile == nil {
                Card(title: "正在读取固件信息") {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(Theme.accent)
                        Text("读取完成后将自动识别高级功能方案。")
                            .font(.callout).foregroundStyle(Theme.textBody)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("switch-profile-reading")
                }
            } else if ble.state == .ready || engine.manualSwitchProfile != nil {
                switch engine.switchProfile {
                case .localClone:
                    ForEach(Self.localCloneSwitchGroups) { group in
                        switchCard(group)
                    }
                case .standard:
                    ForEach(Self.additionalSwitches) { item in
                        switchCard(SwitchGroup(main: item))
                    }
                case .unknown:
                    Card(title: "未识别固件类型") {
                        Text("暂不显示高级开关，请在上方手动选择高级功能方案。")
                            .font(.callout).foregroundStyle(Theme.textBody)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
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
        .background(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius, style: .continuous)
            .stroke(Theme.line.opacity(0.55), lineWidth: 1))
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
                        .contentShape(Rectangle())
                        .onTapGesture { toggleFromRow(item) }
                    switchControl(item).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    switchTitle(item)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleFromRow(item) }
                    Spacer(minLength: 0)
                    switchControl(item)
                }
            }
            Text(engine.switchProfile == .localClone
                 ? (item.localCloneDescription ?? item.description) : item.description)
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture { toggleFromRow(item) }
            if let tip = item.inlineTip {
                Text(tip).font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if engine.switchProfile == .localClone
                && engine.localCloneCapability(item.id) == .unsupported {
                StatusLabel(text: "需内测固件", symbol: "info.circle", color: Theme.dim)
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
                    HStack(spacing: 8) {
                        switchPillButton(item, label: offLabel, selected: !value,
                                         requested: false, value: value)
                        switchPillButton(item, label: onLabel, selected: value,
                                         requested: true, value: value)
                    }
                    .disabled(!switchEditable)
                    .accessibilityElement(children: .contain)
                    .accessibilityValue(switchAccessibilityValue(item, value: value))
                    .accessibilityIdentifier("feature-switch-\(item.id)")
                } else {
                    Toggle(item.label, isOn: Binding(get: { value }, set: { requested in
                        requestSwitchToggle(item, from: value, to: requested)
                    }))
                    .labelsHidden().tint(Theme.button)
                    .disabled(!switchEditable)
                    .frame(minWidth: 52, minHeight: AppLayout.minimumHitSize)
                    .accessibilityLabel(item.label)
                    .accessibilityHint("仅修改此项，结果以盒子回读为准")
                    .accessibilityValue(switchAccessibilityValue(item, value: value))
                    .accessibilityIdentifier("feature-switch-\(item.id)")
                }
            }
        } else {
            Text("—").font(.body.weight(.medium)).foregroundStyle(Theme.dim)
                .frame(width: 52, height: AppLayout.minimumHitSize)
                .background(Capsule().fill(Theme.card2))
                .accessibilityLabel("\(item.label)，状态未知")
                .accessibilityIdentifier("feature-switch-\(item.id)")
        }
    }

    private var switchEditable: Bool {
        engine.canEditRecognizedSwitches && !deviceOperationBusy && !otaBusy
    }

    private func switchPillButton(_ item: SwitchItem, label: String, selected: Bool,
                                  requested: Bool, value: Bool) -> some View {
        Button(label) {
            requestSwitchToggle(item, from: value, to: requested)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(selected ? Color.white : Theme.textBody)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Capsule().fill(selected ? Theme.button : Theme.card2))
        .overlay(Capsule().stroke(selected ? Color.clear : Theme.line.opacity(0.65), lineWidth: 1))
        .opacity(switchEditable ? 1 : 0.45)
        .disabled(!switchEditable)
        .accessibilityLabel("\(item.label)：\(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func requestSwitchToggle(_ item: SwitchItem, from value: Bool, to requested: Bool) {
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
    }

    private func toggleFromRow(_ item: SwitchItem) {
        guard engine.canEditRecognizedSwitches, !deviceOperationBusy, !otaBusy,
              let value = engine.recognizedSwitchValue(item.id) else { return }
        requestSwitchToggle(item, from: value, to: !value)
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
