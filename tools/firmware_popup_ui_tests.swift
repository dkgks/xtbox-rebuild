import XCTest

/// Runs against the shipped SwiftUI screens, without Bluetooth or injected UI state.
final class FirmwarePopupUITests: XCTestCase {
    private var app: XCUIApplication!
    private var variant = "unstarted"
    private var interruptionMonitor: NSObjectProtocol?
    private let firstFirmwareID = "mcu_1.1.49_dialcompat_unlocked"
    private let secondFirmwareID = "mcu_1.1.49_dialcompat"
    // Catalog bookends catch an explanation truncated after its opening lines.
    private let firstNotePrefix = "这是作者 2026-11-30/12-01 新版稳定固件的【解锁版】"
    private let firstNoteSuffix = "★ 与官方原样版功能一致，区别仅在于跳过激活校验。未实车验证，刷前留回滚。"
    private let secondNote = "保留官方表盘连接能力的稳定版，包含打灯变道，红绿灯自动停车"
    private let flashWarning = "刷写期间不支持中止 —— 中途断电或退出会写坏固件。请保持前台等它跑完。"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        interruptionMonitor = addUIInterruptionMonitor(withDescription: "Bluetooth permission") { [weak self] alert in
            self?.dismissBluetoothPermission(alert) ?? false
        }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0 {
            capture("failure")
            print("FIRMWARE_UI_FAILURE_HIERARCHY \(variant)\n\(app.debugDescription)")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "\(variant)-accessibility-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        if let monitor = interruptionMonitor { removeUIInterruptionMonitor(monitor) }
        interruptionMonitor = nil
        app.terminate()
        app = nil
    }

    func testFixedFirmwareAreaAndAdaptiveDrawersAtDefaultTextSize() throws {
        try runFirmwareFlow(category: "UICTContentSizeCategoryL", name: "default")
    }

    func testFixedFirmwareAreaAndAdaptiveDrawersAtLargeTextSize() throws {
        try runFirmwareFlow(category: "UICTContentSizeCategoryXXXL", name: "XXXL")
    }

    private func runFirmwareFlow(category: String, name: String) throws {
        variant = name
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-UIPreferredContentSizeCategoryName", category
        ]
        app.launch()
        let systemAlert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if systemAlert.waitForExistence(timeout: 3) { _ = dismissBluetoothPermission(systemAlert) }

        // The app launches on the connection page; navigate using its real dock button.
        let firmwareTab = app.buttons["固件"]
        try require("Firmware dock button is tappable") { firmwareTab.exists && firmwareTab.isHittable }
        firmwareTab.tap()
        try require("Firmware selection trigger appears") { self.trigger("selection").exists }
        assertNoStandaloneNotes()

        try verifyFixedFirmwareArea()
        assertNoManualRecovery()

        // Verify explicit dismissal as well as selecting a bundled firmware row.
        try open("selection")
        let firstChoice = popup("selection").buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "firmware.choice.")
        ).firstMatch
        try require("First bundled firmware choice is visible") { firstChoice.exists && firstChoice.isHittable }
        XCTAssertEqual(firstChoice.identifier, "firmware.choice.\(firstFirmwareID)")
        try close("selection")
        try open("selection", suffix: "choose")
        let choice = app.buttons["firmware.choice.\(firstFirmwareID)"]
        try require("Bundled firmware can be selected") { choice.exists && choice.isHittable }
        choice.tap()
        try require("Selecting firmware dismisses the list") { !self.popup("selection").exists }
        try require("Selected firmware is reflected in the selection trigger") {
            self.trigger("selection").label.contains(self.firstFirmwareID)
        }

        try open("preflight")
        let fileName = popup("preflight").staticTexts["文件名"]
        try require("Preflight content is visible") { fileName.exists && fileName.isHittable }
        let selectedName = popup("preflight").staticTexts["\(firstFirmwareID).bin"]
        try require("Preflight shows the selected file") { selectedName.exists && selectedName.isHittable }
        capture("preflight-content")
        let longPreflightHeight = popup("preflight").frame.height
        try verifyMergedNotes(firmwareID: firstFirmwareID, prefix: firstNotePrefix,
                              suffix: firstNoteSuffix)
        try close("preflight", fromTrigger: true)

        // Exercise presentation lifecycle across the real dock and between panels.
        try open("preflight", suffix: "before-tab-switch")
        let connectionTab = app.buttons["连接"]
        try require("Connection dock button remains usable") { connectionTab.exists && connectionTab.isHittable }
        connectionTab.tap()
        try require("Leaving firmware dismisses its panel") { !self.popup("preflight").exists }
        firmwareTab.tap()
        try open("preflight", suffix: "after-tab-switch")
        try open("selection", suffix: "replaces-preflight")
        try close("selection")
        try open("preflight", suffix: "after-selection-close")
        try verifyMergedNotes(firmwareID: firstFirmwareID, prefix: firstNotePrefix,
                              suffix: firstNoteSuffix, screenshotSuffix: "-reopened")
        try close("preflight")

        // Select a genuinely different bundled row, then reopen to catch stale notes.
        try open("selection", suffix: "change-firmware")
        let secondChoice = popup("selection").buttons["firmware.choice.\(secondFirmwareID)"]
        try reveal(secondChoice, in: popup("selection").scrollViews.firstMatch)
        secondChoice.tap()
        try require("Changing firmware dismisses the list and updates the selection") {
            !self.popup("selection").exists
                && self.trigger("selection").label.contains(self.secondFirmwareID + ".bin")
        }
        try open("preflight", suffix: "changed-firmware")
        if variant == "default" {
            try require("Shorter firmware notes must shrink the preflight drawer after measurement settles") {
                self.popup("preflight").frame.height < longPreflightHeight - 8
            }
        }
        try verifyMergedNotes(firmwareID: secondFirmwareID, prefix: secondNote,
                              suffix: secondNote, screenshotSuffix: "-changed-firmware")
        try close("preflight")
        try open("preflight", suffix: "retained-changed-firmware")
        try verifyMergedNotes(firmwareID: secondFirmwareID, prefix: secondNote,
                              suffix: secondNote, screenshotSuffix: "-changed-firmware-reopened")
        try close("preflight")

        try open("options")
        let retries = retryStepper()
        try require("Retry stepper is present") { retries.exists }
        let initial = try retryValue()
        XCTAssertLessThan(initial, 20, "Fresh retry setting must allow an increment")
        try tapRetryButton(increment: true)
        try require("Increment updates the retry setting") { self.retryValueIfPresent() == initial + 1 }
        capture("options-incremented")
        try close("options", fromTrigger: true)

        try open("options", suffix: "retained-increment")
        XCTAssertEqual(try retryValue(), initial + 1, "Closing and reopening must preserve the changed value")
        try tapRetryButton(increment: false)
        try require("Decrement updates the retry setting") { self.retryValueIfPresent() == initial }
        capture("options-decremented")
        try close("options")

        try open("options", suffix: "retained-decrement")
        XCTAssertEqual(try retryValue(), initial, "Reopening must preserve the decremented value")
        try close("options")

        // A final real tap proves the lower entry did not strand the earlier controls.
        try open("preflight", suffix: "after-options")
        try close("preflight")
        try require("Closing drawers restores all five real operation buttons") {
            [self.trigger("preflight"), self.trigger("options"),
             self.app.buttons["选择固件文件（.bin）"],
             self.app.buttons["我知道刷写有风险：中途断电会停在 bootloader，回退需重刷官方原版。"],
             self.app.buttons["开始刷写"]].allSatisfy {
                $0.exists && $0.frame.height > 0 && (!$0.isEnabled || $0.isHittable)
            }
        }
        assertNoManualRecovery()
        capture("completed")
        try verifyDisconnectedSwitches()
        try verifyLogPage()
    }

    /// The selected bundled file must leave all seven real offline controls unknown and disabled.
    private func verifyDisconnectedSwitches() throws {
        let switchTab = app.buttons["开关"]
        try require("Switch dock button remains reachable") { switchTab.exists && switchTab.isHittable }
        switchTab.tap()
        let allOff = app.buttons["switch-all-off"]
        try require("Switch page shows its real bulk control") { allOff.exists }
        XCTAssertFalse(allOff.isEnabled, "Offline bulk action must remain disabled")
        XCTAssertEqual(allOff.label, "全部关闭（仅保留 0x08 / 0x10）")
        let ruleDescriptions = [
            "开启时同步开启高速自动暂停。",
            "启用 AP 自动变道；与 EAP 界面层级注入互斥，开启时关闭 EAP，后打开的生效。",
            "需固件支持：启用界面层级注入与自动泊车；与 AP自动变道互斥，开启时关闭 AP，后打开的生效。0x3FD mux1 层级改 7+b47，同时启用 0x331 收→改→重发（TLSSC 免重启）。",
            "需固件支持，并同时启用 EAP；通过 0x3FD mux1 清 b19。",
            "「全部关闭」保留绿灯续行（0x08）和高速自动暂停（0x10）的当前状态，其余开关全部关闭，包括 EAP 界面层级注入和召唤解锁。"
        ]
        for description in ruleDescriptions {
            XCTAssertTrue(app.staticTexts[description].exists,
                          "Switch explanations must describe the current rules: \(description)")
        }
        for legacyLabel in ["0x293 全程 AP", "0x3FD 红绿灯启停", "0x3C2 免打扰", "↳ 绿灯续行使能",
                            "⚠ 闸门使能未开，此功能不会生效"] {
            XCTAssertFalse(app.staticTexts[legacyLabel].exists, "Retired switch copy must stay absent")
        }
        for id in ["switch-v3-entry", "switch-v3-reset", "switch-state-refresh"] {
            XCTAssertFalse(app.buttons[id].exists, "Offline layout must not expose connected-only V3 controls")
        }
        // Compare AX geometry in actual screenshot pixels. The UI keeps its explicit 52x44pt
        // frame; the captured @3x failure differed by one pixel plus floating-point noise.
        let raster = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, 0)
        XCTAssertGreaterThan(window.height, 0)
        let scaleX = CGFloat(raster.width) / window.width
        let scaleY = CGFloat(raster.height) / window.height
        XCTAssertTrue(scaleX.isFinite && scaleX >= 1)
        XCTAssertTrue(scaleY.isFinite && scaleY >= 1)
        XCTAssertEqual(scaleX, scaleY, accuracy: 0.000001,
                       "Full-screen screenshot and AX window must share a scale")
        let floatingPointSlackPx: CGFloat = 0.000001
        let keys = ["AP_293","TLSSC_3FD","DND","GOG","GOG_GATE","EAP","SUMMON"]
        let labels = ["AP自动变道", "红绿灯自动启停", "辅助AP提醒", "🚦 绿灯续行",
                      "高速自动暂停", "EAP 界面层级注入", "召唤解锁"]
        for (key, label) in zip(keys, labels) {
            let control = app.buttons["feature-switch-\(key)"]
            try require("Offline \(key) remains visible in the accessibility tree") { control.exists }
            XCTAssertEqual(control.label, label, "Switch accessibility label must use its current name")
            XCTAssertFalse(control.isEnabled, "Offline or unidentified switches must remain disabled")
            XCTAssertEqual(control.value as? String, "未连接，状态未知",
                           "Offline control must retain unknown value rather than a false OFF state")
            let height = control.frame.height
            XCTAssertTrue(height.isFinite)
            print("SWITCH_HIT_AREA \(variant) key=\(key) height_pt=\(height) scale=\(scaleY) minimum_pt=44 tolerance_px=1")
            XCTAssertGreaterThanOrEqual(height * scaleY, 44 * scaleY - 1 - floatingPointSlackPx,
                                        "\(key): preserve the 44pt frame; AX measurement allowance is at most 1px")
        }
        capture("switches-disconnected")
    }

    /// Uses real firmware-selection events already produced above; no fake BLE state or injected logs.
    private func verifyLogPage() throws {
        let diagnosticsTab = app.buttons["诊断"]
        try require("Renamed Diagnostics dock button is reachable") {
            diagnosticsTab.exists && diagnosticsTab.isHittable
        }
        XCTAssertFalse(app.buttons["日志"].exists, "The old dock label is retired")
        diagnosticsTab.tap()

        let diagnostics = app.scrollViews["diagnostics.list"]
        let heading = app.staticTexts["诊断与通信"]
        let lastRow = app.staticTexts["v5 / 0x82 分页"]
        let disclosure = app.buttons["log.disclosure"]
        let panel = app.descendants(matching: .any).matching(identifier: "log.panel").firstMatch
        let mode = app.segmentedControls["log.mode"]
        let summary = app.scrollViews["log.summary.list"]
        let detail = app.scrollViews["log.detail.list"]
        let export = app.buttons["log.export"]
        let copy = app.buttons["log.copy"]
        try require("Diagnostics appear immediately; runtime logs are collapsed") {
            heading.exists && heading.isHittable && disclosure.exists && disclosure.isHittable
                && (disclosure.value as? String)?.contains("已收起") == true
                && !panel.exists && !mode.exists && !summary.exists && !export.exists && !copy.exists
        }
        XCTAssertFalse(app.buttons["diagnostics.drawer"].exists, "Diagnostics is a card, not a disclosure")
        XCTAssertTrue((disclosure.value as? String)?.contains("关键事件") == true)

        XCTAssertFalse(app.buttons["diagnostics.details.open"].exists, "All four build19 groups stay on the page")
        if variant == "default" {
            try require("All diagnosis groups fit without scrolling on the 13 Pro Max at default size") {
                !diagnostics.exists && lastRow.isHittable
            }
        }

        let entryBeforeScroll = disclosure.frame
        if variant == "default" {
            let note = app.staticTexts["计数来自盒子状态页；它们用于观察回读结果，不代表车辆功能已经通过实车验证。"]
            let nextGroup = app.staticTexts["App 本地记录"]
            try require("Tight diagnostic group boundary is visible") { note.isHittable && nextGroup.isHittable }
            let groupGap = nextGroup.frame.minY - note.frame.maxY
            XCTAssertGreaterThanOrEqual(groupGap, 10)
            XCTAssertLessThanOrEqual(groupGap, 18, "Adjacent groups must not stretch apart to fill the viewport")
        }
        let labels = ["盒子回报", "固件 flags", "3FD 设位计数", "3FD 清位计数", "App 本地记录",
                      "保存指令被 App 拦截", "扩展诊断", "D1 固件调试帧", "0x370 EPAS 数据",
                      "通信通道", "144/0 隐道分页", "v5 / 0x82 分页"]
        for label in labels {
            let field = app.staticTexts[label]
            if diagnostics.exists { try reveal(field, in: diagnostics) }
            else { XCTAssertTrue(field.isHittable, "Diagnostic field should fit: \(label)") }
        }
        if diagnostics.exists {
            // A partly visible label isn't enough: align the last row fully inside the viewport.
            for _ in 0..<3 where lastRow.frame.maxY > diagnostics.frame.maxY + 1 {
                diagnostics.swipeUp(velocity: .slow)
            }
        }
        let diagnosticGap = entryBeforeScroll.minY - lastRow.frame.maxY
        let dockGap = diagnosticsTab.frame.minY - entryBeforeScroll.maxY
        XCTAssertTrue(lastRow.isHittable)
        XCTAssertGreaterThanOrEqual(diagnosticGap, -1)
        XCTAssertLessThanOrEqual(diagnosticGap, 28, "No filler below the last diagnostic row")
        XCTAssertGreaterThanOrEqual(dockGap, -1)
        XCTAssertLessThanOrEqual(dockGap, 10, "The log entry should sit directly above the dock")
        XCTAssertEqual(disclosure.frame.minY, entryBeforeScroll.minY, accuracy: 1,
                       "Reading diagnostics must not move the bottom log trigger")
        XCTAssertTrue(app.staticTexts.matching(identifier: "未读取").firstMatch.exists,
                      "Unread extension data must be explicit")
        XCTAssertFalse(app.staticTexts["最后命中层级 b40-42"].exists,
                       "The unread extension offset must not be presented as a valid metric")
        XCTAssertFalse(app.staticTexts["0x370 EPAS 侦察"].exists,
                       "The UI must not claim that EPAS telemetry is implemented")

        if diagnostics.exists {
            capture("diagnostics-tail")
            try reveal(heading, in: diagnostics)
        } else {
            // Both directions, along the inner card edge and away from controls.
            let lastRowBeforeDrag = lastRow.frame
            let headingBeforeDrag = heading.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = app.windows.firstMatch.frame.maxX - 24
            let start = origin.withOffset(CGVector(dx: x, dy: lastRowBeforeDrag.midY))
            let end = origin.withOffset(CGVector(dx: x, dy: headingBeforeDrag.midY))
            start.press(forDuration: 0.05, thenDragTo: end)
            XCTAssertEqual(lastRow.frame.minY, lastRowBeforeDrag.minY, accuracy: 1)
            end.press(forDuration: 0.05, thenDragTo: start)
            XCTAssertEqual(heading.frame.minY, headingBeforeDrag.minY, accuracy: 1)
            XCTAssertEqual(disclosure.frame.minY, entryBeforeScroll.minY, accuracy: 1)
        }
        let headingBeforeOpen = heading.frame
        capture("log-collapsed")

        disclosure.tap()
        try require("Runtime logs open in concise mode with both actions and the dock reachable") {
            (disclosure.value as? String)?.contains("已展开") == true
                && panel.exists && mode.exists && mode.buttons["简洁"].isSelected && summary.isHittable
                && export.exists && export.isHittable && copy.exists && copy.isHittable
                && self.app.buttons["固件"].isHittable
        }
        XCTAssertEqual(disclosure.frame.minY, entryBeforeScroll.minY, accuracy: 1)
        XCTAssertEqual(disclosure.frame.height, entryBeforeScroll.height, accuracy: 1,
                       "Expanding the logs must not move or resize the taller trigger")
        if variant == "default" {
            XCTAssertGreaterThanOrEqual(panel.frame.height, 400, "Use more of the available page to show logs")
        }
        XCTAssertLessThan(mode.frame.minY, disclosure.frame.minY, "The log timeline opens above its trigger")
        XCTAssertLessThanOrEqual(copy.frame.maxY, disclosure.frame.minY + 1,
                                 "The panel must not overlap its trigger or the dock")
        XCTAssertEqual(copy.label, "复制日志")
        XCTAssertFalse(app.buttons["log.follow"].exists, "The old follow control is replaced by copy")
        let raster = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, 0)
        XCTAssertGreaterThan(window.height, 0)
        let scaleX = CGFloat(raster.width) / window.width
        let scaleY = CGFloat(raster.height) / window.height
        XCTAssertTrue(scaleX.isFinite && scaleX >= 1)
        XCTAssertTrue(scaleY.isFinite && scaleY >= 1)
        XCTAssertEqual(scaleX, scaleY, accuracy: 0.000001)
        XCTAssertGreaterThanOrEqual(entryBeforeScroll.height * scaleY, 56 * scaleY - 1 - 0.000001,
                                    "Collapsed log trigger must be at least 56 pt; allow 1px AX error")
        XCTAssertGreaterThanOrEqual(disclosure.frame.height * scaleY, 56 * scaleY - 1 - 0.000001)
        for control in [disclosure, export, copy] {
            XCTAssertGreaterThanOrEqual(control.frame.height * scaleY, 44 * scaleY - 1 - 0.000001,
                                        "Log controls preserve 44pt; AX tolerance is at most 1px")
            XCTAssertGreaterThanOrEqual(control.frame.width * scaleX, 44 * scaleX - 1 - 0.000001)
        }
        XCTAssertGreaterThanOrEqual(copy.frame.minX, export.frame.maxX,
                                    "Copy stays to the right of export")
        let crcDetails = NSPredicate(format: "label CONTAINS %@", " · CRC ")
        XCTAssertEqual(summary.staticTexts.matching(crcDetails).count, 0,
                       "Concise logs must hide firmware checksum metadata")
        capture("log-summary")

        mode.buttons["详细"].tap()
        try require("Detailed mode displays actual original firmware checksum lines") {
            detail.exists && mode.buttons["详细"].isSelected
                && detail.staticTexts.matching(crcDetails).firstMatch.exists
        }
        try require("Detailed mode leaves export and dock available") {
            export.isHittable && self.app.buttons["固件"].isHittable
        }
        capture("log-detailed")
        // Exercise the real copy action. An AX receipt verifies the app handled the tap;
        // it does not pretend a cross-process UIPasteboard read proved paste success.
        let actualCRCLines = detail.staticTexts.matching(crcDetails).allElementsBoundByIndex.map { $0.label }
        copy.tap()
        try require("Copy reports completion inline without changing detailed mode") {
            (copy.value as? String) == "已复制" && mode.buttons["详细"].isSelected
                && detail.exists && copy.isHittable && export.isHittable
        }
        XCTAssertEqual(detail.staticTexts.matching(crcDetails).allElementsBoundByIndex.map { $0.label },
                       actualCRCLines, "Copy must preserve the real firmware checksum log fixture")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Copy feedback must not block the log page")
        XCTAssertFalse(app.sheets.firstMatch.exists, "Copy must not open sharing")
        capture("log-copied")

        // Drag still pauses internal following; changing mode resumes it (source-checked).
        detail.swipeDown(velocity: .slow)
        mode.buttons["简洁"].tap()
        try require("Returning to concise logs leaves copy and export reachable") {
            summary.exists && mode.buttons["简洁"].isSelected && copy.isHittable && export.isHittable
        }
        copy.tap()
        try require("Copy also works in concise mode without changing mode") {
            (copy.value as? String) == "已复制" && mode.buttons["简洁"].isSelected
                && self.app.buttons["固件"].isHittable
        }
        XCTAssertEqual(summary.staticTexts.matching(crcDetails).count, 0,
                       "Copy must not expose raw CRC metadata in concise mode")

        disclosure.tap()
        try require("The same trigger closes the panel and reveals diagnostics again") {
            !panel.exists && !mode.exists && !summary.exists && !copy.exists
                && heading.isHittable && (disclosure.value as? String)?.contains("已收起") == true
        }
        XCTAssertEqual(heading.frame.minY, headingBeforeOpen.minY, accuracy: 1,
                       "Opening and closing logs must not reposition the diagnostics card")
        XCTAssertEqual(disclosure.frame.minY, entryBeforeScroll.minY, accuracy: 1)

        disclosure.tap()
        try require("Logs reopen without stale copy feedback") {
            panel.exists && mode.buttons["简洁"].isSelected && (copy.value as? String) == "尚未复制"
        }
        mode.buttons["详细"].tap()
        try require("Closing and reopening preserves the actual collected log records") {
            detail.exists && detail.staticTexts.matching(crcDetails).firstMatch.exists
        }
        let firmwareTab = app.buttons["固件"]
        try require("Dock remains tappable while the panel is open") { firmwareTab.isHittable }
        firmwareTab.tap()
        try require("Leaving Diagnostics dismisses the log panel") { !panel.exists && !disclosure.exists }
        diagnosticsTab.tap()
        try require("Returning to Diagnostics starts with runtime logs collapsed") {
            heading.isHittable && (disclosure.value as? String)?.contains("已收起") == true && !panel.exists
        }
    }

    private func verifyMergedNotes(firmwareID: String, prefix: String, suffix: String,
                                   screenshotSuffix: String = "") throws {
        let panel = popup("preflight")
        let scrollView = panel.scrollViews.firstMatch
        let heading = scrollView.staticTexts["固件说明"]
        let version = scrollView.staticTexts["版本串"]
        // Query the Text identifier without assuming a selectable Text's element type.
        let note = scrollView.descendants(matching: .any).matching(
            identifier: "firmware.preflight.notes"
        ).firstMatch
        try require("Preflight contains the current firmware and its complete explanation") {
            guard panel.staticTexts[firmwareID + ".bin"].exists, heading.exists,
                  version.exists, note.exists else { return false }
            return [note.label, note.value as? String ?? ""].contains {
                $0.hasPrefix(prefix) && $0.hasSuffix(suffix)
            }
        }
        XCTAssertGreaterThanOrEqual(heading.frame.minY, version.frame.maxY - 1,
                                    "Firmware notes must follow all seven preflight rows")
        try reveal(heading, in: scrollView)
        try reveal(note, in: scrollView)
        // A long Text can be hittable while its last lines are still clipped. Move
        // its lower edge into the actual panel viewport, not the outer page scroller.
        for attempt in 0...8 {
            if note.isHittable && note.frame.maxY <= scrollView.frame.maxY + 1
                && note.frame.maxY > scrollView.frame.minY { break }
            if attempt == 8 { break }
            let previousBottom = note.frame.maxY
            scrollView.swipeUp(velocity: .slow)
            if abs(note.frame.maxY - previousBottom) < 1 { break }
        }
        try require("The final lines of the firmware explanation are readable inside preflight") {
            note.exists && note.isHittable && note.frame.height > 0
                && note.frame.maxY <= scrollView.frame.maxY + 1
                && note.frame.maxY > scrollView.frame.minY
        }
        try require("Flashing warning stays visible while reading notes") {
            let warning = self.app.staticTexts[self.flashWarning]
            return warning.exists && warning.isHittable
        }
        assertNoStandaloneNotes()
        if !screenshotSuffix.contains("reopened") {
            capture("preflight-with-notes\(screenshotSuffix)")
        }
    }

    private func verifyFixedFirmwareArea() throws {
        let window = app.windows.firstMatch.frame
        let warning = app.staticTexts[flashWarning]
        let controls = [trigger("preflight"), trigger("options"),
                        app.buttons["选择固件文件（.bin）"],
                        app.buttons["我知道刷写有风险：中途断电会停在 bootloader，回退需重刷官方原版。"],
                        app.buttons["开始刷写"]]
        try require("All fixed firmware controls are visible without scrolling") {
            warning.exists && warning.isHittable && controls.allSatisfy {
                $0.exists && (!$0.isEnabled || $0.isHittable) && $0.frame.height > 0
                    && $0.frame.minY >= window.minY
                    && $0.frame.maxY <= warning.frame.minY + 1
            }
        }
        XCTAssertEqual(app.scrollViews.count, 0, "Main firmware operation region must contain no scroll view")
        let before = controls.map { $0.frame }
        let warningBefore = warning.frame
        capture("fixed-area-before-drag")
        // Drag along the card's inner edge, away from actionable controls.
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: window.maxX - 24, dy: before.last!.maxY - 4))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: window.maxX - 24, dy: before.first!.minY + 4))
        start.press(forDuration: 0.05, thenDragTo: end)
        for (control, frame) in zip(controls, before) {
            XCTAssertEqual(control.frame.minY, frame.minY, accuracy: 1,
                           "Dragging the operation region must not move its controls")
        }
        end.press(forDuration: 0.05, thenDragTo: start)
        for (control, frame) in zip(controls, before) {
            XCTAssertEqual(control.frame.minY, frame.minY, accuracy: 1)
        }
        XCTAssertEqual(warning.frame.minY, warningBefore.minY, accuracy: 1)
        let dock = app.buttons["固件"].frame
        XCTAssertLessThanOrEqual(warning.frame.maxY, dock.minY + 1,
                                 "Complete warning must remain above the dock")
        capture("fixed-area-after-drag")
    }

    private func assertNoManualRecovery() {
        XCTAssertFalse(app.buttons["firmware.operation.recover"].exists,
                       "Automatic finish must expose no manual recovery action")
        XCTAssertFalse(app.buttons["解除写通道锁定"].exists)
        XCTAssertFalse(app.staticTexts["解除写通道锁定"].exists,
                       "The removed recovery control must leave no placeholder")
        XCTAssertFalse(app.buttons["正在恢复写通道…"].exists)
    }

    private func assertNoStandaloneNotes() {
        XCTAssertFalse(trigger("notes").exists, "Notes must have no standalone trigger")
        XCTAssertFalse(popup("notes").exists, "Notes must have no standalone popup")
        XCTAssertFalse(app.buttons["firmware.popup.close.notes"].exists)
        XCTAssertFalse(app.buttons["展开说明"].exists)
    }

    private func dismissBluetoothPermission(_ alert: XCUIElement) -> Bool {
        let message = ([alert.label] + alert.staticTexts.allElementsBoundByIndex.map { $0.label })
            .joined(separator: " ").lowercased()
        guard message.contains("bluetooth") || message.contains("蓝牙") else { return false }
        for label in ["允许", "好", "Allow", "OK"] {
            let button = alert.buttons[label]
            if button.exists && button.isHittable {
                button.tap()
                return true
            }
        }
        return false
    }

    private func trigger(_ key: String) -> XCUIElement {
        app.buttons["firmware.trigger.\(key)"]
    }

    private func popup(_ key: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "firmware.popup.\(key)").firstMatch
    }

    private func open(_ key: String, suffix: String = "open") throws {
        let entry = trigger(key)
        try reveal(entry, in: app.scrollViews.firstMatch)
        let entryBeforeOpening = entry.frame
        entry.tap()
        let panel = popup(key)
        let closeButton = app.buttons["firmware.popup.close.\(key)"]
        try require("\(key) panel and close control are visible") {
            panel.exists && closeButton.exists && closeButton.isHittable
        }
        try require("\(key) trigger remains above its panel") {
            let visibleEntry = self.trigger(key)
            return self.app.buttons.matching(identifier: "firmware.trigger.\(key)").count == 1
                && visibleEntry.exists && visibleEntry.isHittable
                && visibleEntry.frame.height > 0 && panel.frame.height >= 76
                && visibleEntry.frame.maxY <= panel.frame.minY + 2
        }
        let liveEntry = trigger(key)
        XCTAssertEqual(liveEntry.frame.minY, entryBeforeOpening.minY, accuracy: 1,
                       "The animated drawer must not move its trigger")
        let window = app.windows.firstMatch.frame
        let bounds = panel.frame
        XCTAssertGreaterThanOrEqual(bounds.minX, window.minX - 1)
        XCTAssertLessThanOrEqual(bounds.maxX, window.maxX + 1)
        XCTAssertGreaterThanOrEqual(bounds.minY, window.minY - 1)
        XCTAssertLessThanOrEqual(bounds.maxY, window.maxY + 1, "Panel must stay on screen at \(variant)")
        let warning = app.staticTexts[flashWarning]
        try require("Flashing warning remains visible below every firmware panel") {
            warning.exists && warning.isHittable
        }
        XCTAssertGreaterThanOrEqual(warning.frame.minY, bounds.maxY - 1)
        if key == "selection", warning.frame.minY - 10 - bounds.minY > 320 {
            XCTAssertGreaterThan(bounds.height, 288,
                                 "Long firmware drawer must use available height rather than the old fixed cap")
        }
        XCTAssertLessThanOrEqual(warning.frame.maxY, window.maxY + 1)
        for other in ["selection", "preflight", "options"] where other != key {
            XCTAssertFalse(popup(other).exists, "Only one firmware panel may be open")
        }
        try require("Presented drawer hides background operation controls from accessibility") {
            !self.app.buttons["选择固件文件（.bin）"].exists
                && !self.app.buttons["解除写通道锁定"].exists
                && !self.app.buttons["开始刷写"].exists
                && !self.app.buttons["我知道刷写有风险：中途断电会停在 bootloader，回退需重刷官方原版。"].exists
                && ["preflight", "options"].allSatisfy { entry in
                    let buttons = self.app.buttons.matching(identifier: "firmware.trigger.\(entry)")
                    return buttons.count == (entry == key ? 1 : 0)
                }
        }
        assertNoStandaloneNotes()
        // Keep distinct evidence states; failure teardown still captures every failure.
        if suffix == "open" || suffix == "changed-firmware" {
            capture("\(key)-\(suffix)")
        }
    }

    private func close(_ key: String, fromTrigger: Bool = false) throws {
        let closeButton = app.buttons["firmware.popup.close.\(key)"]
        let dismissal = fromTrigger ? trigger(key) : closeButton
        try require("\(key) dismissal control is tappable") { dismissal.exists && dismissal.isHittable }
        dismissal.tap()
        try require("\(key) panel disappears after closing") { !self.popup(key).exists }
        XCTAssertFalse(app.buttons["firmware.popup.close.\(key)"].exists)
        assertNoStandaloneNotes()
    }

    private func retryStepper() -> XCUIElement {
        popup("options").steppers.matching(NSPredicate(format: "label CONTAINS %@", "每包重试")).firstMatch
    }

    private func retryValueIfPresent() -> Int? {
        guard retryStepper().exists, let value = retryStepper().value as? String else { return nil }
        return Int(value.filter { $0.isNumber })
    }

    private func retryValue() throws -> Int {
        guard let value = retryValueIfPresent() else {
            XCTFail("Retry stepper must expose its numeric accessibilityValue")
            throw FirmwareUIError.failed("Missing retry value")
        }
        return value
    }

    private func tapRetryButton(increment: Bool) throws {
        // UIKit Stepper's child labels are localized. Use the two real buttons in
        // physical LTR order rather than depending on English Increment/Decrement.
        let controls = retryStepper().buttons.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(controls.count, 2, "Native retry Stepper must expose both adjustment buttons")
        guard controls.count == 2 else { throw FirmwareUIError.failed("Missing stepper buttons") }
        let button = controls[increment ? 1 : 0]
        try reveal(button, in: popup("options").scrollViews.firstMatch)
        button.tap()
    }

    private func reveal(_ element: XCUIElement, in scrollView: XCUIElement) throws {
        if element.exists && element.isHittable { return }
        try require("Scrollable firmware content is available") { scrollView.exists && scrollView.isHittable }
        for _ in 0..<8 {
            scrollView.swipeUp(velocity: .slow)
            if element.exists && element.isHittable { return }
        }
        for _ in 0..<8 {
            scrollView.swipeDown(velocity: .slow)
            if element.exists && element.isHittable { return }
        }
        XCTFail("Control remains unreachable through real scrolling: \(element)")
        throw FirmwareUIError.failed("Unreachable firmware control")
    }

    private func require(_ message: String, timeout: TimeInterval = 10,
                         condition: @escaping () -> Bool) throws {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: app
        )
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        guard result == .completed else {
            capture("assertion-failed")
            XCTFail("\(message) (\(variant), result: \(result))")
            throw FirmwareUIError.failed(message)
        }
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "firmware-\(variant)-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private enum FirmwareUIError: Error {
        case failed(String)
    }
}
