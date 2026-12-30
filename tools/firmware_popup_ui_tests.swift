import XCTest

/// build26 UI contract checks for the shipped SwiftUI screens.
///
/// The suite uses the real application state only: no BLE fixture, injected log entries, or
/// accessibility-only state is installed by the test.  The app may therefore remain offline;
/// selecting an existing bundled image is the real event used by the log assertions.
final class FirmwarePopupUITests: XCTestCase {
    private enum Variant: String {
        case `default` = "default"
        case xxxl = "XXXL"
        case ax3 = "AX3"
    }

    private var app: XCUIApplication!
    private var variant = Variant.default
    private var interruptionMonitor: NSObjectProtocol?

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 600
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        interruptionMonitor = addUIInterruptionMonitor(withDescription: "Bluetooth permission") { [weak self] alert in
            self?.dismissBluetoothPermission(alert) ?? false
        }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0 {
            capture("failure")
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "\(variant.rawValue)-accessibility-hierarchy"
            attachment.lifetime = .keepAlways
            add(attachment)
            print("FIRMWARE_UI_FAILURE_HIERARCHY \(variant.rawValue)\n\(app.debugDescription)")
        }
        if let interruptionMonitor { removeUIInterruptionMonitor(interruptionMonitor) }
        interruptionMonitor = nil
        app.terminate()
        app = nil
    }

    func testDefaultBuild26FirmwareAndLogs() throws {
        try run(variant: .default,
                contentSize: "UICTContentSizeCategoryL",
                expecting: "large",
                appearance: "Light",
                requestReduceMotion: false)
    }

    func testXXXLBuild26FirmwareAndLogs() throws {
        try run(variant: .xxxl,
                contentSize: "UICTContentSizeCategoryXXXL",
                expecting: "xxxLarge",
                appearance: "Light",
                requestReduceMotion: false)
    }

    func testAX3Build26FirmwareAndLogs() throws {
        // 启动参数只是「请求」系统换字号；App 侧探针把实际拿到的 dynamicTypeSize 读回来，
        // 与请求值逐字比对，请求没被系统应用时用例直接失败，而不是静默按小字号验收。
        try run(variant: .ax3,
                contentSize: "UICTContentSizeCategoryAccessibilityXL",
                expecting: "accessibility3",
                appearance: "Dark",
                requestReduceMotion: true)
    }

    /// 本机导入固件的删除入口：Documents 里放一个真实文件，走「选择固件 → 垃圾桶 → 取消/确认」全流程。
    /// 种子文件由 Debug 构建的 `-UITestSeedLocalFirmware` 启动参数写入，Release IPA 不含该代码。
    func testLocalFirmwareDeleteFlow() throws {
        variant = .default
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-UIUserInterfaceStyle", "Light",
            "-UITestSeedLocalFirmware"
        ]
        print("FIRMWARE_UI_VARIANT local-delete")
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        if permission.waitForExistence(timeout: 3) { _ = dismissBluetoothPermission(permission) }

        try verifyDynamicTypeSizeApplied("large", requested: "UICTContentSizeCategoryL")

        let firmwareEntry = app.buttons["home.open.firmware"]
        try require("Home exposes firmware entry for local-file flow", timeout: 30) {
            firmwareEntry.exists && firmwareEntry.isHittable
        }
        firmwareEntry.tap()
        try waitForFirmwareContent()

        let seeded = "ui-test-local.bin"
        try openFirmwarePopup("selection")
        let selectionPopup = popup("selection")
        let row = selectionPopup.buttons["firmware.local.\(seeded)"]
        let deleteButton = selectionPopup.buttons["firmware.local.delete.\(seeded)"]
        try reveal(row, in: selectionPopup.scrollViews.firstMatch)
        try require("Seeded local firmware appears in the real selection sheet", timeout: 20) {
            row.exists && deleteButton.exists && deleteButton.isHittable
        }
        XCTAssertGreaterThanOrEqual(deleteButton.frame.height, 44,
                                    "The delete control keeps a comfortable hit region")
        capture("local-delete-entry")

        // Cancel must be a no-op: the file and its row stay in place.
        deleteButton.tap()
        let confirm = deleteConfirmButton()
        try require("Deleting a local file asks for confirmation first", timeout: 10) {
            confirm.exists && confirm.isHittable
        }
        capture("local-delete-confirm")
        let cancel = deleteCancelButton()
        cancel.tap()
        try require("Cancelling closes the confirmation sheet", timeout: 10) {
            !self.deleteConfirmButton().exists
        }
        try require("Cancelling the confirmation keeps the local file") {
            row.exists && deleteButton.exists
        }
        capture("local-delete-cancelled")

        // Confirm removes the file, refreshes the list, and reports the outcome inline.
        deleteButton.tap()
        let destructive = deleteConfirmButton()
        try require("The confirmation reappears for the second attempt", timeout: 10) {
            destructive.exists && destructive.isHittable
        }
        destructive.tap()
        try require("The deleted local file disappears from the selection list", timeout: 20) {
            !row.exists && !deleteButton.exists
        }
        let result = selectionPopup.staticTexts["firmware.local.delete-result"]
        try require("Deletion reports its outcome inline") {
            result.exists && result.label.contains(seeded)
        }
        capture("local-delete-done")

        try closeFirmwarePopup("selection")
        // The firmware page must stay usable after the file is gone.
        try require("Firmware summary stays available after deleting a local file") {
            let trigger = self.app.buttons["firmware.trigger.selection"]
            return trigger.exists && trigger.isHittable
        }
        capture("local-delete-finished")
    }

    /// 确认按钮优先用 identifier，回落到系统 action sheet 的「删除」标题。
    private func deleteConfirmButton() -> XCUIElement {
        let byIdentifier = app.buttons["firmware.local.delete.confirm"]
        if byIdentifier.exists { return byIdentifier }
        let inSheet = app.sheets.buttons["删除"]
        if inSheet.exists { return inSheet }
        return app.buttons["删除"].firstMatch
    }

    /// 取消按钮同样优先限定在系统 action sheet 内，避免命中页面里的其它按钮。
    private func deleteCancelButton() -> XCUIElement {
        let inSheet = app.sheets.buttons["取消"]
        if inSheet.exists { return inSheet }
        return app.buttons["取消"].firstMatch
    }

    private func run(variant: Variant, contentSize: String,
                     expecting typeSizeName: String, appearance: String,
                     requestReduceMotion: Bool) throws {
        self.variant = variant
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
            "-UIPreferredContentSizeCategoryName", contentSize,
            "-UIUserInterfaceStyle", appearance
        ]
        if requestReduceMotion {
            app.launchArguments += ["-UIAccessibilityReduceMotionEnabled", "YES"]
            print("REDUCE_MOTION_LAUNCH_KEY_REQUESTED variant=\(variant.rawValue) key=-UIAccessibilityReduceMotionEnabled")
        }
        print("FIRMWARE_UI_VARIANT \(variant.rawValue) contentSize=\(contentSize) appearance=\(appearance)")
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        if permission.waitForExistence(timeout: 3) { _ = dismissBluetoothPermission(permission) }

        // 先证明「请求的字号真的生效」，再做界面断言：否则大字号的几何检查可能其实跑在默认字号下。
        try verifyDynamicTypeSizeApplied(typeSizeName, requested: contentSize)

        try verifyHomeAndCaptureAllPages()
        let firmwareEntry = app.buttons["home.open.firmware"]
        try require("Home firmware entry remains tappable") {
            firmwareEntry.exists && firmwareEntry.isHittable
        }
        firmwareEntry.tap()
        try waitForFirmwareContent()

        try verifyFirmwareGeometry()
        try exerciseFirmwareSelectionAndNotes()
        try exercisePersistentFlashOptions()
        try verifyRuntimeLogFlow()

        // Runtime-log verification ends on Diagnostics. Navigate back Home -> Firmware
        // before reopening its preflight sheet.
        let diagnosticsBack = app.buttons["diagnostics.back"]
        try require("Diagnostics returns to Settings") { diagnosticsBack.exists && diagnosticsBack.isHittable }
        diagnosticsBack.tap()
        let settingsBack = app.buttons["settings.back"]
        try require("Settings returns to Home") { settingsBack.exists && settingsBack.isHittable }
        settingsBack.tap()
        let firmwareEntryAgain = app.buttons["home.open.firmware"]
        try require("Firmware entry remains reachable after the Diagnostics log flow", timeout: 20) {
            firmwareEntryAgain.exists && firmwareEntryAgain.isHittable
        }
        firmwareEntryAgain.tap()
        try waitForFirmwareContent()

        // A closed log must never strand the real firmware controls or its sheets.
        try openFirmwarePopup("preflight")
        try closeFirmwarePopup("preflight")
        capture("firmware-final")
    }

    // MARK: Navigation and screenshots

    private func verifyHomeAndCaptureAllPages() throws {
        let home = app.descendants(matching: .any)
            .matching(identifier: "home.content").firstMatch
        try require("Home is the root page with connection entry", timeout: 30) {
            home.exists && home.isHittable
                && self.app.buttons["home.open.switches"].exists
                && self.app.buttons["home.open.firmware"].exists
                && self.app.buttons["home.open.settings"].exists
                && self.app.buttons["connection.search"].exists
        }
        capture("home")
        let switchesEntry = app.buttons["home.open.switches"]
        switchesEntry.tap()
        try require("Switches detail page opens from Home", timeout: 20) {
            self.app.scrollViews["switches.content"].exists
        }
        try verifySwitchesPage()
        let switchesBack = app.buttons["switches.back"]
        try require("Switches detail page exposes back navigation") {
            switchesBack.exists && switchesBack.isHittable
        }
        switchesBack.tap()
        let settingsEntry = app.buttons["home.open.settings"]
        try require("Home settings entry is reachable after returning") { settingsEntry.exists && settingsEntry.isHittable }
        settingsEntry.tap()
        try require("Settings detail page opens from Home with separate diagnostics and log rows", timeout: 20) {
            self.app.descendants(matching: .any).matching(identifier: "settings.content").firstMatch.exists
                && self.app.buttons["settings.open.diagnostics"].exists
                && self.app.buttons["settings.open.logs"].exists
        }
        capture("settings")
        let settingsBack = app.buttons["settings.back"]
        try require("Settings exposes back navigation") { settingsBack.exists && settingsBack.isHittable }
        settingsBack.tap()
        try require("Home is restored after Settings back") { home.exists }
    }

    private func verifySwitchesPage() throws {
        let header = app.descendants(matching: .any)
            .matching(identifier: "switches.header-card").firstMatch
        let badge = app.staticTexts["switch-state-badge"]
        let read = app.buttons["switch-state-refresh"]
        let allOff = app.buttons["switch-all-off"]
        let note = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "小特盒子原有功能不受影响")
        ).firstMatch
        try require("Switch screen matches the new mirror-style header") {
            header.exists && badge.exists && read.exists && allOff.exists && note.exists
        }
        XCTAssertEqual(read.label, "读取当前开关")
        XCTAssertEqual(allOff.label, "全部关闭")
        XCTAssertGreaterThanOrEqual(allOff.frame.width, 88,
                                    "All-off button keeps enough width for its label")
        XCTAssertEqual(badge.label, "未连接")
        XCTAssertFalse(allOff.isEnabled, "Bulk writes stay disabled while the box is disconnected")
        capture("switch-header-and-actions")

        let content = app.scrollViews["switches.content"]
        let local331 = app.descendants(matching: .any)
            .matching(identifier: "switch-card-TLSSC_331").firstMatch
        let localBlinker = app.descendants(matching: .any)
            .matching(identifier: "switch-card-AUTO_BLINKER").firstMatch
        let localSummon = app.descendants(matching: .any)
            .matching(identifier: "switch-card-SUMMON_R79").firstMatch
        let eap = app.descendants(matching: .any)
            .matching(identifier: "switch-card-EAP").firstMatch
        let summon = app.descendants(matching: .any)
            .matching(identifier: "switch-card-SUMMON").firstMatch
        let apAutoClose = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "开启时会自动关闭 EAP 界面层级注入")
        ).firstMatch
        let eapAutoClose = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "开启时会自动关闭 AP 自动变道")
        ).firstMatch

        // 离线未读取固件：保守回退，只显示基础五项，不自动暴露高级开关。
        let basicAP = app.descendants(matching: .any)
            .matching(identifier: "switch-card-AP_293").firstMatch
        try reveal(basicAP, in: content)
        try require("Basic switches stay visible without a detected firmware profile") {
            basicAP.exists
        }
        try require("Unknown firmware hides advanced switch cards until manually selected") {
            !local331.exists && !localBlinker.exists && !localSummon.exists && !eap.exists && !summon.exists
        }
        capture("switch-unknown-basic-only")

        let advancedEntry = app.buttons["switches.advanced.entry"]
        try reveal(advancedEntry, in: content)
        try require("Advanced switches entry is reachable from switches page") {
            advancedEntry.exists && advancedEntry.isHittable
        }
        advancedEntry.tap()
        let advancedContent = app.scrollViews["switches.advanced.content"]
        try require("Advanced switches page opens from switches page", timeout: 20) {
            advancedContent.exists && self.app.buttons["switches.advanced.back"].exists
        }
        let usesVerticalProfileOptions = variant == .ax3
        let profilePicker: XCUIElement = usesVerticalProfileOptions
            ? app.buttons["switch-profile-option-auto"]
            : app.segmentedControls["switch-profile-picker"]
        try reveal(profilePicker, in: advancedContent)
        try require("Switch profile picker is reachable") {
            profilePicker.exists && profilePicker.isHittable
        }
        let standardFirmwareOption = usesVerticalProfileOptions
            ? app.buttons["switch-profile-option-localClone"]
            : profilePicker.buttons["标准固件"]
        let v3Option = usesVerticalProfileOptions
            ? app.buttons["switch-profile-option-standard"]
            : profilePicker.buttons["V3固件"]
        let autoOption = usesVerticalProfileOptions
            ? app.buttons["switch-profile-option-auto"]
            : profilePicker.buttons["自动"]
        try require("Advanced profile options exist") {
            autoOption.exists && standardFirmwareOption.exists && v3Option.exists
        }
        try require("Profile hint keeps raw reserved details out of the switches UI") {
            self.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "reserved=")).firstMatch.exists == false
        }
        standardFirmwareOption.tap()
        try reveal(local331, in: advancedContent)
        try reveal(localBlinker, in: advancedContent)
        try reveal(localSummon, in: advancedContent)
        try require("Manual standard firmware profile shows advanced switch cards") {
            local331.exists && localBlinker.exists && localSummon.exists
        }
        try require("Standard firmware profile hides EAP and Summon cards") {
            !eap.exists && !summon.exists
        }
        capture("switch-standard-firmware")

        try reveal(v3Option, in: advancedContent)
        v3Option.tap()
        try reveal(eap, in: advancedContent)
        try reveal(summon, in: advancedContent)
        try require("V3 firmware profile shows EAP and Summon cards") {
            eap.exists && summon.exists
        }
        try require("V3 firmware profile hides standard firmware advanced cards") {
            !local331.exists && !localBlinker.exists && !localSummon.exists
        }
        try require("AP and EAP descriptions no longer claim automatic close") {
            !apAutoClose.exists && !eapAutoClose.exists
        }
        XCTAssertFalse(app.images.matching(identifier: "lightbulb.fill").firstMatch.exists,
                       "The feature notice no longer displays a lightbulb icon")
        capture("switch-added-eap-summon")

        try reveal(autoOption, in: advancedContent)
        autoOption.tap()
        try require("Returning to auto detection hides advanced cards while offline") {
            !local331.exists && !localBlinker.exists && !localSummon.exists && !eap.exists && !summon.exists
        }
        capture("switch-auto-restored")
        let advancedBack = app.buttons["switches.advanced.back"]
        try require("Advanced switches page exposes back navigation") {
            advancedBack.exists && advancedBack.isHittable
        }
        advancedBack.tap()
        try require("Switches page is restored after advanced page back", timeout: 20) {
            content.exists
        }
        try reveal(basicAP, in: content)
    }
    private func waitForFirmwareContent() throws {
        let content = firmwareContent()
        try require("Firmware content appears") { content.exists && content.frame.height > 0 }
    }

    private func verifyFirmwareGeometry() throws {
        let content = firmwareContent()
        let selection = app.buttons["firmware.trigger.selection"]
        let deviceVersion = app.descendants(matching: .any)
            .matching(identifier: "firmware.device-version").firstMatch
        let warning = app.descendants(matching: .any).matching(identifier: "firmware.warning").firstMatch
        let window = app.windows.firstMatch.frame
        try require("Firmware version banner, selection and warning are instantiated") {
            deviceVersion.exists && selection.exists && warning.exists && content.exists
                && window.width > 0 && window.height > 0
        }
        try reveal(selection, in: content)
        XCTAssertGreaterThanOrEqual(selection.frame.height, 44,
                                    "The summary trigger keeps a comfortable hit region")
        try reveal(warning, in: content)
        XCTAssertGreaterThan(warning.frame.height, 0)
        capture("firmware-geometry")
    }

    // MARK: Firmware sheets

    private func exerciseFirmwareSelectionAndNotes() throws {
        try openFirmwarePopup("selection")
        let selectionPopup = popup("selection")
        try require("Default firmware label reflects the bundled egg build") {
            let trigger = self.app.buttons["firmware.trigger.selection"]
            return trigger.exists && trigger.label.contains("mcu_1.1.49_dialcompat_egg.bin")
        }
        let defaultFirmwareID = "mcu_1.1.49_dialcompat_egg"
        let defaultChoice = selectionPopup.buttons["firmware.choice.\(defaultFirmwareID)"]
        try require("Default bundled firmware is selected in the real selection sheet") {
            defaultChoice.exists && defaultChoice.isSelected
        }
        let archiveEntry = selectionPopup.buttons["firmware.archive.entry"]
        try reveal(archiveEntry, in: selectionPopup)
        try require("Archived firmware section is available with all nine entries") {
            archiveEntry.exists && archiveEntry.isHittable
                && archiveEntry.label.contains("归档固件（9）")
        }
        let archivedChoice = selectionPopup.buttons["firmware.choice.archive_mcu_1.1.49_dialcompat"]
        XCTAssertFalse(archivedChoice.exists, "Archived firmware rows stay collapsed initially")
        archiveEntry.tap()
        try require("Expanding the archive section reveals archived firmware rows") {
            archivedChoice.exists
        }
        try reveal(archivedChoice, in: selectionPopup)
        capture("firmware-archive-expanded")
        try reveal(archiveEntry, in: selectionPopup)
        archiveEntry.tap()
        try require("Collapsing the archive section hides archived firmware rows") {
            !archivedChoice.exists
        }
        let choicePredicate = NSPredicate(format: "identifier BEGINSWITH %@", "firmware.choice.")
        let choices = selectionPopup.buttons.matching(choicePredicate)
        // 主列表里的稳定版保留完整长说明，覆盖预检说明全文与滚动可达性。
        let targetFirmwareID = "mcu_1.1.49_dialcompat"
        let targetChoice = selectionPopup.buttons["firmware.choice.\(targetFirmwareID)"]
        try require("Bundled firmware choices are present in the real selection sheet") {
            choices.count > 0 && targetChoice.exists
        }
        try reveal(targetChoice, in: selectionPopup)
        let choiceID = targetChoice.identifier
        XCTAssertFalse(choiceID.isEmpty)
        let firmwareID = choiceID.replacingOccurrences(of: "firmware.choice.", with: "")
        XCTAssertEqual(firmwareID, targetFirmwareID)
        targetChoice.tap()
        try require("Selecting a bundled firmware dismisses its system sheet") {
            !self.popup("selection").exists
        }
        let trigger = app.buttons["firmware.trigger.selection"]
        try require("Selection trigger reflects the selected firmware id") {
            trigger.exists && (trigger.label.contains(firmwareID) || trigger.label.contains("\(firmwareID).bin"))
        }
        // Keep the real selection event as runtime data; the new flow verifies it on the
        // Diagnostics summary card rather than expecting a firmware-page preview drawer.
        capture("firmware-selection-real-event")

        try openFirmwarePopup("preflight")
        let preflight = popup("preflight")
        let notes = preflight.descendants(matching: .any)
            .matching(identifier: "firmware.preflight.notes").firstMatch
        let notesScroll = preflight
        try require("Preflight exposes the complete static firmware explanation") {
            notes.exists && notes.label.trimmingCharacters(in: .whitespacesAndNewlines).count > 24
        }

        let completeLabel = notes.label
        let lines = completeLabel.split(separator: "\n", omittingEmptySubsequences: true)
        let firstLine = String(lines.first ?? Substring(completeLabel.prefix(16)))
        let lastLine = String(lines.last ?? Substring(completeLabel.suffix(16)))
        XCTAssertTrue(completeLabel.hasPrefix(firstLine))
        XCTAssertTrue(completeLabel.hasSuffix(lastLine))
        print("FIRMWARE_NOTES_LABEL variant=\(variant.rawValue) first=\(firstLine) last=\(lastLine) chars=\(completeLabel.count)")

        // A single accessibility Text may be taller than the sheet.  Read its complete label,
        // then inspect the head and tail by scrolling the real container; never require its
        // entire frame to fit in one viewport.
        let initialFrame = notes.frame
        let topFrame = try scrollNotesToHead(notes, in: notesScroll)
        capture("preflight-notes-head")
        let tailFrame = try scrollNotesToTail(notes, in: notesScroll)
        let viewport = try scrollViewport(in: notesScroll)
        XCTAssertGreaterThan(initialFrame.width, 0)
        XCTAssertTrue(topFrame.maxY > viewport.minY && topFrame.minY < viewport.maxY,
                      "The beginning of the full notes Text is reachable")
        XCTAssertGreaterThan(tailFrame.width, 0)
        XCTAssertTrue(tailFrame.maxY > viewport.minY && tailFrame.minY < viewport.maxY,
                      "The final part of the full notes Text is reachable in the real sheet ScrollView")
        XCTAssertLessThanOrEqual(tailFrame.maxY, viewport.maxY,
                                 "The end of firmware notes must be inside the real scroll viewport")
        XCTAssertEqual(notes.label, completeLabel,
                       "Scrolling must not replace the complete static Text accessibility label")
        print("FIRMWARE_NOTES_GEOMETRY variant=\(variant.rawValue) initial=\(initialFrame) top=\(topFrame) tail=\(tailFrame) viewport=\(viewport)")
        capture("preflight-complete-notes")
        try closeFirmwarePopup("preflight")
    }

    private func exercisePersistentFlashOptions() throws {
        try openFirmwarePopup("options")
        let options = popup("options")
        let retries = options.descendants(matching: .any)
            .matching(identifier: "firmware.retries").firstMatch
        let gap = options.descendants(matching: .any)
            .matching(identifier: "firmware.gap").firstMatch
        try require("Options expose both labelled native Steppers") {
            retries.exists && gap.exists
                && retries.label.contains("每包重试")
                && gap.label.contains("包间延时")
        }
        let initialRetries = try numericValue(of: retries)
        let initialGap = try numericValue(of: gap)
        XCTAssertGreaterThanOrEqual(initialRetries, 1)
        XCTAssertGreaterThanOrEqual(initialGap, 0)

        try tapStepper(retries, increment: true, in: options)
        try tapStepper(gap, increment: true, in: options)
        try require("Stepper values update through their real controls") {
            self.numericValueIfPresent(of: retries) == initialRetries + 1
                && self.numericValueIfPresent(of: gap) == initialGap + 1
        }
        let changedRetries = try numericValue(of: retries)
        let changedGap = try numericValue(of: gap)
        capture("options-changed")
        try closeFirmwarePopup("options")

        try openFirmwarePopup("options")
        let reopened = popup("options")
        let reopenedRetries = reopened.descendants(matching: .any)
            .matching(identifier: "firmware.retries").firstMatch
        let reopenedGap = reopened.descendants(matching: .any)
            .matching(identifier: "firmware.gap").firstMatch
        XCTAssertEqual(try numericValue(of: reopenedRetries), changedRetries,
                       "Retry parameter persists after closing the system sheet")
        XCTAssertEqual(try numericValue(of: reopenedGap), changedGap,
                       "Packet-delay parameter persists after closing the system sheet")
        try tapStepper(reopenedRetries, increment: false, in: reopened)
        try tapStepper(reopenedGap, increment: false, in: reopened)
        try require("Stepper decrements remain available") {
            self.numericValueIfPresent(of: reopenedRetries) == initialRetries
                && self.numericValueIfPresent(of: reopenedGap) == initialGap
        }
        capture("options-restored")
        try closeFirmwarePopup("options")
    }

    // MARK: Runtime log contract

    private func verifyRuntimeLogFlow() throws {
        let firmwareDisclosure = app.descendants(matching: .any)
            .matching(identifier: "log.disclosure")
        let runtimeLogPanels = app.descendants(matching: .any)
            .matching(identifier: "log.panel")
        let runtimeLogFollowControls = app.buttons.matching(identifier: "log.follow")
        let firmwareViewport = firmwareContent()
        let window = app.windows.firstMatch
        try require("Firmware has no visible, tappable runtime-log card or drawer entry") {
            firmwareViewport.exists && firmwareViewport.isHittable
                && firmwareViewport.frame.width > 0
                && firmwareViewport.frame.height > 0 && window.exists
                && !self.hasVisibleHittableElement(firmwareDisclosure, in: firmwareViewport)
                && !self.hasVisibleHittableElement(runtimeLogPanels, in: window)
                && !self.hasVisibleHittableElement(runtimeLogFollowControls, in: window)
        }
        capture("firmware-no-runtime-log-drawer")

        let firmwareBack = app.buttons["firmware.back"]
        try require("Firmware detail exposes back navigation") {
            firmwareBack.exists && firmwareBack.isHittable
        }
        firmwareBack.tap()
        let settingsEntry = app.buttons["home.open.settings"]
        try require("Settings entry is reachable from Home") {
            settingsEntry.exists && settingsEntry.isHittable
        }
        settingsEntry.tap()
        let diagnosticsEntry = app.buttons["settings.open.diagnostics"]
        try require("Settings exposes diagnostics entry") {
            diagnosticsEntry.exists && diagnosticsEntry.isHittable
        }
        diagnosticsEntry.tap()

        let diagnosticsList = app.descendants(matching: .any)
            .matching(identifier: "diagnostics.list").firstMatch
        let logEntry = app.descendants(matching: .any)
            .matching(identifier: "diagnostics.open.logs").firstMatch
        try reveal(logEntry, in: diagnosticsList)
        try require("Diagnostics exposes a compact runtime-log entry without an inline log card") {
            diagnosticsList.exists && logEntry.exists && logEntry.isHittable
                && logEntry.label.contains("运行日志")
                && !self.app.descendants(matching: .any)
                    .matching(identifier: "log.disclosure").firstMatch.exists
        }
        capture("diagnostics-log-entry")

        logEntry.tap()
        let panel = logPanel()
        let back = app.buttons["log.detail.back"]
        try require("The summary opens the independent runtime-log page", timeout: 20) {
            panel.exists && back.exists && back.isHittable
        }
        capture("log-detail-summary")

        let mode = app.descendants(matching: .any).matching(identifier: "log.mode").firstMatch
        let summary = app.descendants(matching: .any)
            .matching(identifier: "log.summary.list").firstMatch
        try require("The independent page starts with a readable summary timeline") {
            mode.exists && summary.exists && summary.frame.height >= 60
        }
        let concise = mode.buttons["简洁"]
        let detailed = mode.buttons["详细"]
        try require("Log mode control exposes concise and detailed choices") {
            concise.exists && detailed.exists
        }
        XCTAssertTrue(concise.isSelected || mode.label.contains("简洁"))

        detailed.tap()
        let detail = app.descendants(matching: .any)
            .matching(identifier: "log.detail.list").firstMatch
        try require("Detailed mode switches to the raw diagnostic timeline") {
            detail.exists && detail.frame.height >= 60
        }
        capture("log-detailed")
        concise.tap()
        try require("Concise mode restores the event-summary timeline") {
            summary.exists && summary.frame.height >= 60
        }
        capture("log-concise-restored")

        let follow = app.buttons["log.follow"]
        try require("Log page starts by following the latest event") {
            follow.exists && follow.isHittable
                && follow.label.contains("暂停跟随")
                && (follow.value as? String)?.contains("跟随最新") == true
        }
        follow.tap()
        let latest = app.buttons["log.latest"]
        if latest.exists {
            try require("Pausing follow exposes a reachable latest-event recovery action") {
                follow.label.contains("继续跟随")
                    && (follow.value as? String)?.contains("已暂停") == true
                    && latest.isHittable
            }
            latest.tap()
        } else {
            // At the largest accessibility sizes the action may be omitted from the panel.
            if variant == .ax3 {
                XCTFail("AX3 must expose log.latest while following is paused")
                throw UIContractError.failed("Missing AX3 log.latest")
            }
            try require("Paused follow state remains explicit when latest recovery is omitted") {
                follow.label.contains("继续跟随")
                    && (follow.value as? String)?.contains("已暂停") == true
            }
            follow.tap()
        }
        try require("Latest recovery resumes following") {
            (follow.value as? String)?.contains("跟随最新") == true
                && !self.app.buttons["log.latest"].exists
        }
        capture("log-follow-latest")

        try exerciseLogActions()
        capture("log-actions")

        try require("The detail page exposes its explicit back action") {
            back.exists && back.isHittable
        }
        back.tap()
        try require("log.detail.back returns to Diagnostics and restores its log entry", timeout: 20) {
            !self.logPanel().exists && !back.exists
                && diagnosticsList.exists
                && logEntry.exists && logEntry.isHittable
        }
        capture("diagnostics-log-entry-restored")
    }

    // MARK: Stable element helpers

    private func firmwareContent() -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "firmware.content").firstMatch
    }

    private func popup(_ key: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "firmware.popup.\(key)").firstMatch
    }

    private func openFirmwarePopup(_ key: String) throws {
        let trigger = app.buttons["firmware.trigger.\(key)"]
        try reveal(trigger, in: firmwareContent())
        try require("Firmware trigger \(key) is tappable") { trigger.exists && trigger.isHittable }
        trigger.tap()
        let sheet = popup(key)
        let close = app.buttons["firmware.popup.close.\(key)"]
        try require("Firmware system sheet \(key) and close control appear", timeout: 20) {
            sheet.exists && close.exists && close.isHittable
        }
        XCTAssertGreaterThan(sheet.frame.height, 0)
        capture("popup-\(key)")
    }

    private func closeFirmwarePopup(_ key: String) throws {
        let close = app.buttons["firmware.popup.close.\(key)"]
        try require("Firmware sheet \(key) has an explicit close action") {
            close.exists && close.isHittable
        }
        close.tap()
        try require("Firmware sheet \(key) closes") { !self.popup(key).exists }
    }

    private func logPanel() -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "log.panel").firstMatch
    }

    private func hasVisibleHittableElement(_ query: XCUIElementQuery,
                                           in container: XCUIElement) -> Bool {
        guard container.exists else { return false }
        let containerFrame = container.frame
        guard containerFrame.width > 0 && containerFrame.height > 0 else { return false }

        for index in 0..<query.count {
            let element = query.element(boundBy: index)
            guard element.exists && element.isHittable else { continue }
            let visibleFrame = element.frame.intersection(containerFrame)
            if !visibleFrame.isNull && visibleFrame.width > 0 && visibleFrame.height > 0 {
                return true
            }
        }
        return false
    }

    private func exerciseLogActions() throws {
        let directCopy = app.buttons["log.copy"]
        let directExport = app.buttons["log.export"]
        if directCopy.exists || directExport.exists {
            try require("At least one direct log action is reachable") {
                (directCopy.exists && directCopy.isHittable
                    && directCopy.label.contains("复制日志"))
                    || (directExport.exists && directExport.isHittable
                        && directExport.label.contains("导出诊断日志"))
            }
            if directCopy.exists && directCopy.isHittable {
                directCopy.tap()
                try require("Visible copy reports inline completion") {
                    (directCopy.value as? String) == "已复制" && !self.app.alerts.firstMatch.exists
                }
            }
            return
        }

        // At the largest accessibility sizes the actions move into the log.actions Menu.
        let actions = app.descendants(matching: .any)
            .matching(identifier: "log.actions").firstMatch
        try require("The log.actions menu is reachable") {
            actions.exists && actions.isHittable
        }
        actions.tap()
        let menuCopy = app.buttons["log.copy"]
        let menuExport = app.buttons["log.export"]
        try require("At least one log action is reachable from the menu") {
            (menuCopy.exists && menuCopy.isHittable
                && menuCopy.label.contains("复制日志"))
                || (menuExport.exists && menuExport.isHittable
                    && menuExport.label.contains("导出诊断日志"))
        }
        if menuCopy.exists && menuCopy.isHittable {
            menuCopy.tap()
            try require("Menu copy reports inline completion") {
                (menuCopy.value as? String) == "已复制" && !self.app.alerts.firstMatch.exists
            }
        }
        // Export is verified as reachable; invoking it would replace the log page with the
        // system share controller without adding evidence for this navigation contract.
    }

    private func tapStepper(_ stepper: XCUIElement, increment: Bool, in container: XCUIElement) throws {
        let controls = stepper.buttons.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
        try require("Native Stepper exposes two adjustment controls") { controls.count >= 2 }
        let button = increment ? controls.last! : controls.first!
        try reveal(button, in: container.scrollViews.firstMatch)
        button.tap()
    }

    private func numericValue(of element: XCUIElement) throws -> Int {
        guard let value = numericValueIfPresent(of: element) else {
            XCTFail("Expected numeric accessibility value for \(element.identifier)")
            throw UIContractError.missingValue(element.identifier)
        }
        return value
    }

    private func numericValueIfPresent(of element: XCUIElement) -> Int? {
        let value = (element.value as? String) ?? element.label
        let digits = value.compactMap { $0.isNumber ? $0 : nil }
        return Int(String(digits))
    }

    private func scrollNotesToHead(_ notes: XCUIElement, in scrollView: XCUIElement) throws -> CGRect {
        try require("Preflight notes ScrollView is available") {
            notes.exists && scrollView.exists && scrollView.isHittable
        }
        for _ in 0..<12 {
            let viewport = try scrollViewport(in: scrollView)
            let frame = notes.frame
            if frame.minY >= viewport.minY && frame.minY < viewport.maxY { return frame }
            scrollView.swipeUp(velocity: .slow)
        }
        let viewport = try scrollViewport(in: scrollView)
        try require("The beginning of firmware notes is visible after real scrolling") {
            let frame = notes.frame
            return frame.maxY > viewport.minY && frame.minY < viewport.maxY
        }
        return notes.frame
    }

    private func scrollNotesToTail(_ notes: XCUIElement, in scrollView: XCUIElement) throws -> CGRect {
        for _ in 0..<16 {
            let viewport = try scrollViewport(in: scrollView)
            let frame = notes.frame
            if frame.maxY <= viewport.maxY && frame.maxY > viewport.minY { return frame }
            scrollView.swipeUp(velocity: .slow)
        }
        let viewport = try scrollViewport(in: scrollView)
        try require("The end of firmware notes is visible after real scrolling") {
            let frame = notes.frame
            return frame.maxY > viewport.minY && frame.maxY <= viewport.maxY
        }
        return notes.frame
    }

    private func scrollViewport(in scrollView: XCUIElement) throws -> CGRect {
        let indicators = scrollView.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS[c] %@", "滚动条", "scroll bar"))
        try require("Preflight exposes its native vertical scroll indicator") {
            indicators.firstMatch.exists
        }
        let viewport = indicators.firstMatch.frame
        try require("Preflight scroll indicator reports a non-empty content viewport") {
            viewport.width > 0 && viewport.height > 0
        }
        return viewport
    }
    private func reveal(_ element: XCUIElement, in scrollView: XCUIElement) throws {
        if element.exists && element.isHittable { return }
        try require("A real ScrollView is available for adaptive content") {
            scrollView.exists && scrollView.isHittable
        }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            scrollView.swipeUp(velocity: .slow)
        }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            scrollView.swipeDown(velocity: .slow)
        }
        XCTFail("Element remains unreachable through real scrolling: \(element.identifier)")
        throw UIContractError.unreachable(element.identifier)
    }

    private func require(_ message: String, timeout: TimeInterval = 10,
                         _ condition: @escaping () -> Bool) throws {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: app
        )
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        guard result == .completed else {
            capture("assertion-failed")
            XCTFail("\(message) (\(variant.rawValue), result: \(result))")
            throw UIContractError.failed(message)
        }
    }

    /// 读回 App **实际**的 dynamicTypeSize。
    ///
    /// 探针是 App 在 DEBUG 构建里挂的无障碍元素（标识 `uiTest.dynamicTypeSize`），
    /// 内容是 SwiftUI environment 里真实取到的值，不是启动参数的回声。
    private func readDynamicTypeSize(timeout: TimeInterval = 15) -> String? {
        let probe = app.descendants(matching: .any)
            .matching(identifier: "uiTest.dynamicTypeSize")
            .firstMatch
        guard probe.waitForExistence(timeout: timeout) else { return nil }
        return probe.label
    }

    /// 断言启动参数请求的字号真的落到 App 上了。
    ///
    /// `-UIPreferredContentSizeCategoryName` 只是向系统提出请求，系统可能不采纳；
    /// 一旦不采纳，这个用例就该红——否则后续所有几何断言都在错误前提下通过。
    private func verifyDynamicTypeSizeApplied(_ expected: String,
                                              requested: String) throws {
        let actual = readDynamicTypeSize()
        print("DYNAMIC_TYPE_ACTUAL variant=\(variant.rawValue) requested=\(requested) "
              + "expected=\(expected) actual=\(actual ?? "<probe-missing>")")
        guard let actual else {
            XCTFail("App 侧字号探针不存在：uiTest.dynamicTypeSize 未出现在无障碍树中"
                    + "（variant \(variant.rawValue)）。探针只在 DEBUG 构建里编译，"
                    + "UI 测试必须跑 Debug 目标。")
            throw UIContractError.failed("dynamicTypeSize probe missing")
        }
        XCTAssertEqual(actual, expected,
                       "启动参数 \(requested) 没有真正生效：App 实际 dynamicTypeSize="
                       + "\(actual)，期望 \(expected)（variant \(variant.rawValue)）")
        if actual != expected {
            capture("dynamic-type-mismatch")
            throw UIContractError.failed("dynamicTypeSize \(actual) != \(expected)")
        }
    }

    private func dismissBluetoothPermission(_ alert: XCUIElement) -> Bool {
        let text = ([alert.label] + alert.staticTexts.allElementsBoundByIndex.map(\.label))
            .joined(separator: " ").lowercased()
        guard text.contains("bluetooth") || text.contains("蓝牙") else { return false }
        for title in ["允许", "好", "Allow", "OK"] {
            let button = alert.buttons[title]
            if button.exists && button.isHittable {
                button.tap()
                return true
            }
        }
        return false
    }

    private func capture(_ name: String) {
        guard app != nil else { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "firmware-\(variant.rawValue)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum UIContractError: Error {
        case failed(String)
        case missingValue(String)
        case unreachable(String)
    }
}
