//
//  ContentView+Sheets.swift
//  小特盒子2.0 · build26
//  分区：一次只呈现一个系统 sheet —— present / sheetDidDismiss / sheetContent，
//  三个固件弹层（选择、预检、参数），本机文件删除对话框，以及离线预检与分组辅助。
//

import SwiftUI
import Foundation

extension ContentView {
    // MARK: - One system sheet at a time

    func present(_ route: SheetRoute) {
        if sheet != nil {
            pendingSheet = route
            sheet = nil
        } else {
            sheet = route
        }
    }

    func sheetDidDismiss() {
        if let next = pendingSheet {
            pendingSheet = nil
            sheet = next
        }
    }

    @ViewBuilder func sheetContent(_ route: SheetRoute) -> some View {
        switch route {
        case .file:
            DocumentPicker { urls in
                sheet = nil
                if let url = urls.first { load(url) }
            }
        case .share:
            if let shareURL { ShareSheet(items: [shareURL]) }
        case .selection, .preflight, .options:
            NavigationView {
                ScrollView {
                    Group {
                        switch route {
                        case .selection: fwSelectionContent
                        case .preflight: fwPreflightDetails
                        case .options: fwOptionsDetails
                        default: EmptyView()
                        }
                    }
                    .padding(20).frame(maxWidth: AppLayout.maximumWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(Theme.card)
                .accessibilityIdentifier("firmware.popup.\(route.rawValue)")
                .navigationTitle(route.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { sheet = nil }
                            .accessibilityIdentifier("firmware.popup.close.\(route.rawValue)")
                    }
                }
            }
            .navigationViewStyle(.stack)
            .modifier(SheetSizing(fullHeight: route != .options || typeSize.isAccessibilitySize))
        }
    }

    private var fwPreflightDetails: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let firmware = engine.selectedFirmware {
                let result = preflight(firmware)
                StatusLabel(text: result.verdict,
                            symbol: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            color: result.ok ? Theme.ok : Theme.err)
                detailRow("文件名", value: firmware.url?.lastPathComponent ?? firmware.label)
                detailRow("大小", value: result.sizeText)
                detailRow("头长字段", value: result.lenText, good: result.lenOK)
                detailRow("完整性值", value: result.md5Text, good: result.md5OK)
                detailRow("CRC32", value: result.crcText, good: result.crcOK)
                detailRow("向量表", value: result.vectorText, good: result.vectorOK)
                detailRow("版本串", value: result.verText)
                if !firmware.note.isEmpty {
                    Divider().overlay(Theme.line)
                    Text("固件说明").font(.headline).foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(firmware.note).font(.body).foregroundStyle(Theme.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("firmware.preflight.notes")
                }
            } else {
                Text("先选择一个内置固件或导入本地文件，即可离线查看预检和说明。")
                    .font(.body).foregroundStyle(Theme.textBody)
            }
        }
    }

    private var fwOptionsDetails: some View {
        VStack(alignment: .leading, spacing: 24) {
            Stepper(value: $engine.flashRetries, in: 1...20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("每包重试").font(.body)
                    Text("\(engine.flashRetries) 次").font(.callout.monospacedDigit()).foregroundStyle(Theme.dim)
                }
            }
            .accessibilityIdentifier("firmware.retries")
            .accessibilityValue("\(engine.flashRetries) 次")
            Stepper(value: $engine.flashGapMs, in: 0...500) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("包间延时").font(.body)
                    Text("\(engine.flashGapMs) ms").font(.callout.monospacedDigit()).foregroundStyle(Theme.dim)
                }
            }
            .accessibilityIdentifier("firmware.gap")
            .accessibilityValue("\(engine.flashGapMs) ms")
            Text("丢包较多时，可尝试将包间延时调至 10–20 ms。增加重试次数会延长失败前的等待时间。修改即时保留。")
                .font(.callout).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.text)
        .disabled(otaBusy)
    }

    private var fwSelectionContent: some View {
        let active = engine.bundledFirmware.filter { $0.group != "归档" }
        let archived = engine.bundledFirmware.filter { $0.group == "归档" }
        return VStack(alignment: .leading, spacing: 24) {
            if !localFirmware.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeading("本机文件")
                    Text("点右侧垃圾桶可把导入的文件从手机里删掉。")
                        .font(.footnote).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(localFirmware, id: \.self) { url in
                        HStack(spacing: 4) {
                            Button { load(url); sheet = nil } label: {
                                Label(url.lastPathComponent, systemImage: "doc")
                                    .font(.body).foregroundStyle(Theme.textBody)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityIdentifier("firmware.local.\(url.lastPathComponent)")
                            Button { localDeleteTarget = url } label: {
                                Image(systemName: "trash")
                                    .font(.body)
                                    .foregroundStyle(Theme.err)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(IconButtonStyle())
                            .disabled(otaBusy)
                            .accessibilityLabel("删除本机文件")
                            .accessibilityValue(url.lastPathComponent)
                            .accessibilityHint("从手机里删除这个导入的固件文件")
                            .accessibilityIdentifier("firmware.local.delete.\(url.lastPathComponent)")
                        }
                        Divider().overlay(Theme.line)
                    }
                }
            }
            if !localDeleteMessage.isEmpty {
                Text(localDeleteMessage)
                    .font(.footnote).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("firmware.local.delete-result")
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(active) { firmware in
                    firmwareChoiceRow(firmware)
                }
            }
            if !archived.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showArchivedFirmware.toggle()
                        }
                    } label: {
                        HStack {
                            sectionHeading("归档固件（\(archived.count)）")
                            Spacer(minLength: 0)
                            Image(systemName: showArchivedFirmware ? "chevron.down" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("firmware.archive.entry")
                    .accessibilityValue(showArchivedFirmware ? "已展开" : "已折叠")

                    if showArchivedFirmware {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(archived) { firmware in
                                firmwareChoiceRow(firmware)
                            }
                        }
                        .padding(.top, 8)
                    }
                }
            }
            Text("共 \(active.count) 个主固件、\(archived.count) 个归档固件，结构预检通过 \(engine.bundledVerified) 个。选择一项即可返回，之后仍需核对车辆适配。")
                .font(.footnote).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .confirmationDialog("删除本机固件文件？", isPresented: deleteDialogPresented,
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let url = localDeleteTarget { deleteLocalFirmware(url) }
                localDeleteTarget = nil
            }
            .accessibilityIdentifier("firmware.local.delete.confirm")
            Button("取消", role: .cancel) { localDeleteTarget = nil }
        } message: {
            Text(localDeleteTarget.map { "将从手机里删除 \($0.lastPathComponent)，App 列表会立即刷新。已导入到「文件」App 其他位置的原件不受影响。" } ?? "")
        }
        .alert("删除未完成", isPresented: $showLocalDeleteError) {
            Button("知道了", role: .cancel) {}
        } message: { Text(localDeleteErrorMessage) }
    }

    private func firmwareChoiceRow(_ firmware: XiaoteBoxEngine.Firmware) -> some View {
        VStack(spacing: 0) {
            Button {
                engine.selectBundled(id: firmware.id)
                sheet = nil
            } label: { firmwareRow(firmware) }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("firmware.choice.\(firmware.id)")
            .accessibilityAddTraits(engine.selectedFirmware?.id == firmware.id ? .isSelected : [])
            Divider().overlay(Theme.line)
        }
    }

    private var deleteDialogPresented: Binding<Bool> {
        Binding(get: { localDeleteTarget != nil },
                set: { if !$0 { localDeleteTarget = nil } })
    }

    private func firmwareRow(_ firmware: XiaoteBoxEngine.Firmware) -> some View {
        let selected = engine.selectedFirmware?.id == firmware.id
        let parsed = fwRowText(firmware)
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(parsed.title).font(.body.weight(selected ? .semibold : .regular)).foregroundStyle(Theme.text)
                if !parsed.sub.isEmpty { Text(parsed.sub).font(.footnote).foregroundStyle(Theme.dim) }
                if !preflight(firmware).ok {
                    StatusLabel(text: preflight(firmware).verdict,
                                symbol: "exclamationmark.triangle", color: Theme.err)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(selected ? Theme.accent : Theme.dim)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44).padding(.vertical, 4)
    }

    func detailRow(_ title: String, value: String, good: Bool? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(Theme.dim)
            Text(value).font(.body.monospaced())
                .foregroundStyle(good.map { $0 ? Theme.ok : Theme.err } ?? Theme.textBody)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
    /// 固件预检结果：选择固件页那六行，全部离线算，不连盒子也能出结果
    struct FwPreflight {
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

    private func preflightKey(_ fw: XiaoteBoxEngine.Firmware) -> String {
        fw.url?.absoluteString ?? fw.id
    }

    func cachePreflight(_ fw: XiaoteBoxEngine.Firmware) {
        preflightCache[preflightKey(fw)] = calculatePreflight(fw)
    }

    func preflight(_ fw: XiaoteBoxEngine.Firmware) -> FwPreflight {
        preflightCache[preflightKey(fw)] ?? calculatePreflight(fw)
    }

    // 预检只在载入 / 更换文件时重新算，避免每条 BLE 日志都触发整包 CRC 运算。
    private func calculatePreflight(_ fw: XiaoteBoxEngine.Firmware) -> FwPreflight {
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

    private var fwTotalBytes: Int { engine.bundledFirmware.reduce(0) { $0 + $1.size } }

    func fwSummarySubtitle(_ fw: XiaoteBoxEngine.Firmware) -> String {
        let archive = fw.group == "归档" ? "归档固件 · " : ""
        return "\(archive)\(fw.size.formatted()) 字节"
    }

    private var fwFooter: String {
        let n = engine.bundledFirmware.count
        let v = engine.bundledVerified
        let check = v == n ? "全部预检通过（长度 / CRC32 / md5t）"
                           : "预检通过 \(v)/\(n)，不一致项可前往「诊断」查看运行日志"
        return "共 \(fwTotalBytes) 字节 · \(n) 个\(check)"
    }

    private var fwBadge: String {
        guard !engine.bundledFirmware.isEmpty else { return "未载入" }
        let archived = engine.bundledFirmware.filter { $0.group == "归档" }.count
        return "\(engine.bundledFirmware.count - archived) 个 · \(archived) 归档"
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
    func fwRowText(_ fw: XiaoteBoxEngine.Firmware) -> (title: String, sub: String) {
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
}
