// Links production BLE without creating CBCentralManager or requiring hardware.
import Foundation

@main
struct BLEReplyRegression {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw XTBLEError.unexpected(message) }
    }
    static func main() async throws {
        let queue = XTWriteQueue()
        var sent: [(Data,String,Int)] = []
        var completed: [String] = []
        queue.onNeedSend = { data,route,token in
            let name: String
            switch route { case .data: name="data"; case .ota: name="ota" }
            sent.append((data,name,token))
        }
        queue.enqueue(Data([1]),route:.data) { result in
            if case .success = result { completed.append("first") }
        }
        queue.enqueue(Data([2]),route:.ota) { result in
            if case .success = result { completed.append("second") }
        }
        try check(sent.count == 1 && queue.pendingCount == 2 && queue.busy,"queue did not serialize")
        let first = sent[0].2
        queue.didFinishCurrent(token:first+100,result:.success(()))
        try check(sent.count == 1 && completed.isEmpty,"unknown token completed current write")
        queue.didFinishCurrent(token:first,result:.success(()))
        try check(sent.count == 2 && sent[0].1 == "data" && sent[1].1 == "ota","queue changed routing")
        try check(sent[0].0 == Data([1]) && sent[1].0 == Data([2]),"queue changed frame bytes")
        let second = sent[1].2
        queue.didFinishCurrent(token:first,result:.success(()))
        try check(queue.pendingCount == 1 && completed == ["first"],"stale callback consumed new write")
        queue.didFinishCurrent(token:second,result:.success(()))
        try check(completed == ["first","second"] && !queue.busy && queue.pendingCount == 0,"queue completion mismatch")
        var failures = 0
        for value: UInt8 in [3,4] {
            queue.enqueue(Data([value])) { result in
                if case .failure = result { failures += 1 }
            }
        }
        let stale = sent.last!.2
        queue.reset(error:XTBLEError.disconnected)
        try check(failures == 2 && queue.pendingCount == 0 && !queue.busy,"disconnect did not fail all queued writes")
        queue.enqueue(Data([5]),route:.data) { _ in completed.append("new-session") }
        let fresh = sent.last!.2
        queue.didFinishCurrent(token:stale,result:.success(()))
        try check(queue.pendingCount == 1,"old session callback consumed new request")
        queue.didFinishCurrent(token:fresh,result:.success(()))
        try check(completed.last == "new-session" && !queue.busy,"new session queue did not recover")
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            let once = XTCont(continuation)
            once.resume(.success(42))
            once.resume(.failure(XTBLEError.timeout))
            once.resume(.success(99))
        }
        try check(value == 42,"success continuation resumed more than once")
        do {
            let _: Int = try await withCheckedThrowingContinuation { continuation in
                let once = XTCont(continuation)
                once.resume(.failure(XTBLEError.timeout))
                once.resume(.success(99))
                once.resume(.failure(XTBLEError.disconnected))
            }
            throw XTBLEError.unexpected("failed continuation reported success")
        } catch XTBLEError.timeout {}
        print("BLE_REPLY_REGRESSION_OK routing serialization disconnect stale_tokens exact_once")
        try logSummaryRegression()
    }

    // Exercise the production store directly: no BLE peer, UI, Engine or duplicate log model.
    // Counts describe checks actually executed; the success marker is emitted only after all pass.
    static func logSummaryRegression() throws {
        var cases = 0
        var assertions = 0
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            assertions += 1
            try check(condition(), "log summary: \(message)")
        }
        func run(_ name: String, _ body: () throws -> Void) throws {
            do {
                try body()
                cases += 1
            } catch {
                throw XTBLEError.unexpected("log summary case '\(name)': \(error)")
            }
        }
        func instant(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
        func wireLine(_ direction: String, _ index: Int) -> String {
            let frame = XTFrame.build(0x72, direction == "RX" ? 0x04 : 0x03,
                                      [UInt8(truncatingIfNeeded: index >> 8), UInt8(truncatingIfNeeded: index)])
            return direction + " " + frame.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
        func originalBytes(_ line: String, equal original: String) -> Bool {
            guard let separator = line.range(of: "] ") else { return false }
            return Array(line[separator.upperBound...].utf8) == Array(original.utf8)
        }
        func recordedDate(_ line: String) -> Date? {
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: String(line[line.index(after: line.startIndex)..<end]))
        }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HH:mm:ss"

        try run("empty store and read-only export") {
            let store = XTLogStore()
            try expect(XTLogStore.diagnosticLimit == 8000, "diagnostic capacity changed")
            try expect(XTLogStore.summaryLimit == 200, "summary capacity changed")
            try expect(store.entries.isEmpty && store.diagnosticLines.isEmpty, "new store has records")
            try expect(store.sentFrames == 0 && store.receivedFrames == 0 && store.hiddenRoutineCount == 0,
                       "new store has frame or hidden counters")
            try expect(store.droppedDiagnosticLines == 0 && store.droppedSummaryEntries == 0,
                       "new store reports drops")
            let exported = store.exportText
            try expect(exported.contains("暂无关键事件"), "empty export omits placeholder")
            try expect(exported.contains("===== 中文关键事件 =====") &&
                       exported.contains("===== 原始诊断数据（保留原文）====="), "export sections missing")
            try expect(exported.contains("收到 0 帧，发出 0 帧"), "empty export has wrong counters")
            try expect(store.summaryRevision == 0 && store.diagnosticLines.isEmpty, "export mutates store")
        }

        try run("RX TX flood keeps critical events and exact ring counters") {
            var store = XTLogStore()
            for (index, event) in ["用户发起固件更新", "❌ 更新失败：校验未确认", "连接失败：测试原因"].enumerated() {
                store.append(event, at: instant(TimeInterval(index)))
            }
            let ids = store.entries.map(\.id)
            let messages = store.entries.map(\.message)
            let revision = store.summaryRevision
            // Each direction exceeds 8000; the combined stream rolls the ring repeatedly.
            let pairs = 8205
            for index in 0..<pairs {
                store.append(wireLine("RX", index), at: instant(TimeInterval(3 + index * 2)))
                store.append(wireLine("TX", index), at: instant(TimeInterval(4 + index * 2)))
            }
            try expect(store.entries.map(\.id) == ids && store.entries.map(\.message) == messages,
                       "routine traffic evicted or changed critical events")
            try expect(store.entries.map(\.repetitions) == [1, 1, 1], "frames changed event repetitions")
            try expect(store.summaryRevision == revision, "raw frame flood changed summary revision")
            try expect(store.receivedFrames == pairs && store.sentFrames == pairs, "frame totals lost on rollover")
            try expect(store.hiddenRoutineCount == pairs * 2, "hidden count differs from RX + TX")
            try expect(store.diagnosticLines.count == 8000, "diagnostic ring exceeded or undershot capacity")
            try expect(store.droppedDiagnosticLines == 3 + pairs * 2 - 8000, "wrong diagnostic discard count")
            try expect(store.droppedSummaryEntries == 0, "diagnostic rollover discarded summary")
            try expect(store.diagnosticLines.first.map { originalBytes($0, equal: wireLine("RX", 4205)) } == true,
                       "diagnostic ring kept wrong oldest frame")
            try expect(store.diagnosticLines.last.map { originalBytes($0, equal: wireLine("TX", 8204)) } == true,
                       "diagnostic ring lost newest frame")
            try expect(store.diagnosticLines.first.flatMap(recordedDate) == instant(8413),
                       "oldest retained frame timestamp changed")
            try expect(store.diagnosticLines.last.flatMap(recordedDate) == instant(16412),
                       "newest retained frame timestamp changed")
            let exported = store.exportText
            try expect(exported.contains("已折叠详细记录 16410 条（收到 8205 帧，发出 8205 帧）"),
                       "export counters do not include evicted raw frames")
            try expect(exported.contains("更早 8413 条已移出") && exported.contains(messages[1]),
                       "export lost discard statistics or a critical event")
        }

        try run("200 summary cap stable unique increasing IDs") {
            var store = XTLogStore()
            for index in 0..<200 { store.append("关键事件 #\(index)", at: instant(TimeInterval(index))) }
            let before = store.entries.map(\.id)
            try expect(store.entries.count == 200 && store.droppedSummaryEntries == 0, "summary limit off by one")
            try expect(Set(before).count == 200, "summary IDs collide before rollover")
            for index in 200..<217 { store.append("关键事件 #\(index)", at: instant(TimeInterval(index))) }
            let after = store.entries.map(\.id)
            try expect(store.entries.count == 200 && store.droppedSummaryEntries == 17, "wrong summary rollover")
            try expect(Array(after.prefix(183)) == Array(before.dropFirst(17)), "surviving summary IDs changed")
            try expect(Set(after).count == 200 && zip(after, after.dropFirst()).allSatisfy { $0.0 < $0.1 },
                       "IDs reused or reordered during rollover")
            try expect(store.entries.first?.message == "关键事件 #17" && store.entries.last?.message == "关键事件 #216",
                       "summary eviction order changed")
            try expect(store.summaryRevision == 217 && store.diagnosticLines.count == 217,
                       "summary cap altered revision or independent diagnostics")
            try expect(store.droppedDiagnosticLines == 0 && store.hiddenRoutineCount == 0,
                       "summary eviction affected diagnostic counters")
            let id = store.entries.last?.id
            store.append("关键事件 #216", at: instant(218))
            try expect(store.entries.count == 200 && store.entries.last?.id == id && store.entries.last?.repetitions == 2,
                       "merge at capacity consumed a slot or replaced ID")
            try expect(store.droppedSummaryEntries == 17 && store.summaryRevision == 218,
                       "merge at capacity counted as eviction or missed revision")
            let exported = store.exportText
            try expect(exported.contains("关键事件最多保留 200 项，更早 17 项已移出"), "export omits summary retention")
            try expect(exported.contains("原始记录最多保留 8000 条，更早 0 条已移出"), "export omits diagnostic retention")
        }

        try run("merge includes ten seconds and slides from lastDate") {
            var store = XTLogStore()
            store.append("相同事件", at: instant(0))
            let id = store.entries.first?.id
            store.append("相同事件", at: instant(10))
            store.append("相同事件", at: instant(20))
            try expect(store.entries.count == 1 && store.entries.first?.repetitions == 3, "10 second sliding merge failed")
            try expect(store.entries.first?.id == id && store.entries.first?.date == instant(0),
                       "merge replaced ID or first occurrence date")
            try expect(store.entries.first?.lastDate == instant(20) && store.summaryRevision == 3,
                       "merge missed last date or revision")
            try expect(store.diagnosticLines.count == 3 && store.hiddenRoutineCount == 0, "merge removed raw occurrences")
            let line = store.entries[0].exportLine
            let interval = "\(clock.string(from: instant(0)))–\(clock.string(from: instant(20)))"
            try expect(line.contains(interval) && line.contains("（重复 3 次）"), "merged export omits interval or count")
            try expect(store.entries[0].timeText == clock.string(from: instant(20)), "display time is not last occurrence")
        }

        try run("outside merge window and backwards clock create new entries") {
            var store = XTLogStore()
            store.append("相同事件", at: instant(0))
            store.append("相同事件", at: instant(10.001))
            store.append("相同事件", at: instant(9))
            try expect(store.entries.count == 3 && store.entries.map(\.repetitions) == [1, 1, 1],
                       "out of window or negative elapsed time merged")
            try expect(Set(store.entries.map(\.id)).count == 3, "new occurrences reused ID")
            try expect(store.entries.map(\.lastDate) == [instant(0), instant(10.001), instant(9)],
                       "event occurrence times changed")
        }

        try run("only consecutive summary events merge") {
            var store = XTLogStore()
            for (index, event) in ["事件 A", "事件 B", "事件 A"].enumerated() {
                store.append(event, at: instant(TimeInterval(index)))
            }
            try expect(store.entries.map(\.message) == ["事件 A", "事件 B", "事件 A"], "nonconsecutive events merged")
            try expect(store.entries.map(\.repetitions) == [1, 1, 1], "nonconsecutive counts changed")
            store.append(wireLine("RX", 0), at: instant(3))
            store.append("事件 A", at: instant(4))
            try expect(store.entries.count == 3 && store.entries.last?.repetitions == 2,
                       "hidden frames interrupted consecutive visible event merge")
            try expect(store.summaryRevision == 4 && store.hiddenRoutineCount == 1,
                       "visible merge or hidden frame revision incorrect")
        }

        try run("equivalent translated events merge but all raw variants survive") {
            var store = XTLogStore()
            let originals = ["144/0 读取成功，flags=0x01", "0x82/2 读取成功，flags=0x02"]
            for (index, original) in originals.enumerated() { store.append(original, at: instant(TimeInterval(index))) }
            try expect(store.entries.count == 1 && store.entries[0].repetitions == 2, "same translated event did not merge")
            try expect(store.entries[0].message == "开关状态已同步，可以查看当前设置" && store.entries[0].level == .success,
                       "merged event lost Chinese meaning or level")
            try expect(zip(store.diagnosticLines, originals).allSatisfy { originalBytes($0.0, equal: $0.1) },
                       "merge lost distinct original flag values")
        }

        try run("raw frames update counters without summary revision") {
            var store = XTLogStore()
            store.append("关键事件", at: instant(0))
            let revision = store.summaryRevision
            let originals = ["  \(wireLine("RX", 10).replacingOccurrences(of: "0A", with: "0a"))\t",
                             "\t\(wireLine("TX", 11).replacingOccurrences(of: "0B", with: "0b"))  \r\n"]
            for (index, original) in originals.enumerated() { store.append(original, at: instant(TimeInterval(index + 1))) }
            try expect(store.receivedFrames == 1 && store.sentFrames == 1 && store.hiddenRoutineCount == 2,
                       "trimmed frame classification changed")
            try expect(store.summaryRevision == revision && store.entries.count == 1, "raw frame invalidates summary")
            try expect(zip(store.diagnosticLines.dropFirst(), originals).allSatisfy { originalBytes($0.0, equal: $0.1) },
                       "frame classification modified original whitespace or case")
        }

        try run("empty CRC details and unrelated scan noise are diagnostic only") {
            var store = XTLogStore()
            let originals = [
                "", " \t\r\n", "跳过 Headphones（RSSI -55），不是小特盒子",
                "已扫到的设备：Headphones、Watch", "发现设备 XiaoteBox（RSSI -40）",
                "  CRC 12ABCDEF · md5t 0123456789abcdef",
                "  4096 字节 · CRC 12ABCDEF · md5t 0123456789abcdef（可在固件页换）",
                "已同步基础开关状态；扩展诊断页不参与开关判定"
            ]
            for (index, original) in originals.enumerated() { store.append(original, at: instant(TimeInterval(index))) }
            try expect(store.entries.isEmpty && store.summaryRevision == 0, "routine detail leaked into summary")
            try expect(store.hiddenRoutineCount == originals.count && store.diagnosticLines.count == originals.count,
                       "routine details missing from hidden count or diagnostics")
            try expect(store.sentFrames == 0 && store.receivedFrames == 0, "scan or CRC details counted as frames")
            try expect(zip(store.diagnosticLines, originals).allSatisfy { originalBytes($0.0, equal: $0.1) },
                       "empty or noise originals changed")
        }

        try run("unknown text and near matches remain visible") {
            var store = XTLogStore()
            let originals = ["厂商扩展 opaque=0xEF / e\u{301}", "RX 55 AB 00", "TX 55", "CRC32 12345678",
                             "跳过未知步骤，原因待核对", "自定义 opaque=0xE7",
                             "RX 55 AA 72 04 00 00", "TX 55 AA 72 03 00 01 ZZ 74",
                             "RX 55 AA 72 04 00 01 123 75", "RX 55 AA 72 04 00 00 75 extra"]
            for (index, original) in originals.enumerated() { store.append(original, at: instant(TimeInterval(index))) }
            try expect(store.entries.map(\.message) == originals, "unknown or near-match text discarded or rewritten")
            try expect(store.entries.allSatisfy { $0.level == .info }, "unknown messages received invented severity")
            try expect(store.hiddenRoutineCount == 0 && store.summaryRevision == originals.count,
                       "unknown text treated as hidden routine")
            try expect(store.sentFrames == 0 && store.receivedFrames == 0, "near-match frame headers affected totals")
        }

        try run("export retains raw UTF8 bytes full timestamps and summary interval") {
            var store = XTLogStore()
            let originals = ["  \(wireLine("RX", 10).replacingOccurrences(of: "0A", with: "0a"))\t\r\n",
                             "\t未知事件：原文\r\n第二行 e\u{301}\u{0} 🧪  ", "重复导出事件", "重复导出事件"]
            let seconds: [TimeInterval] = [0.125, 1.25, 2.5, 9.75]
            for index in originals.indices { store.append(originals[index], at: instant(seconds[index])) }
            let revision = store.summaryRevision
            let exported = store.exportText
            let marker = "===== 原始诊断数据（保留原文）=====\n"
            let raw = exported.components(separatedBy: marker)
            try expect(raw.count == 2, "raw export section missing or duplicated")
            if raw.count == 2 {
                try expect(Array(raw[1].utf8) == Array((store.diagnosticLines.joined(separator: "\n") + "\n").utf8),
                           "export changed original diagnostic bytes, delimiters or order")
            }
            for index in originals.indices {
                try expect(originalBytes(store.diagnosticLines[index], equal: originals[index]),
                           "raw original \(index) lost whitespace, CRLF, NUL, Unicode or hex case")
                try expect(store.diagnosticLines[index].hasPrefix("["), "raw line lacks timestamp")
                if let date = recordedDate(store.diagnosticLines[index]) {
                    try expect(abs(date.timeIntervalSince(instant(seconds[index]))) < 0.001,
                               "raw original \(index) timestamp changed")
                } else {
                    try expect(false, "raw original \(index) lacks full ISO8601 date and offset")
                }
            }
            let expectedInterval = "\(clock.string(from: instant(2.5)))–\(clock.string(from: instant(9.75)))"
            try expect(exported.contains(expectedInterval) && exported.contains("重复导出事件（重复 2 次）"),
                       "export omits merged summary time range")
            try expect(exported.contains("关键事件最多保留 200 项") && exported.contains("原始记录最多保留 8000 条"),
                       "export omits buffer limits")
            try expect(exported.contains("已折叠详细记录 1 条（收到 1 帧，发出 0 帧）"), "export omits hidden/frame totals")
            try expect(store.summaryRevision == revision && store.entries.count == 2 && store.entries.last?.repetitions == 2,
                       "reading export changes events or revision")
        }

        // Expected user-facing semantics, including intentionally non-success OTA completion.
        let translations: [(String, String, XTLogLevel)] = [
            ("开始搜索 XiaoteBox…（全设备扫描，按名字过滤）", "正在搜索小特盒子…", .info),
            ("已连接，正在发现服务…", "蓝牙已连上，正在准备通信…", .info),
            ("服务与通知就绪，单次写入上限 185 字节", "盒子已连接，通信已就绪", .success),
            ("bootloader 已确认", "盒子已进入升级模式，开始发送固件", .info),
            ("144/0 读取成功，flags=0x77", "开关状态已同步，可以查看当前设置", .success),
            ("0x82/2 读取成功，flags=0x33", "开关状态已同步，可以查看当前设置", .success),
            ("回读一致 ✓ flags=0x77", "设置已保存，并已核对盒子实际状态", .success),
            ("回读 0x01 ≠ 期望 0x02（该固件可能不支持这一位）", "保存后的状态与预期不同，当前固件可能未支持此项；请刷新后核对", .warning),
            ("144/0 查询失败：timeout", "开关状态暂未读到：timeout", .warning),
            ("0x82/2 查询失败：设备已断开", "开关状态暂未读到：设备已断开", .warning),
            ("用户发起固件更新", "开始刷写所选固件，正在请求升级模式…", .info),
            ("数据包已发完", "固件数据已发完，正在等待盒子校验", .info),
            ("✅ 固件更新完成，盒子将自动重启", "固件发送流程已完成，等待盒子重启并重新连接", .info),
            ("末包已明确确认，校验连接结束，按盒子正在重启处理：disconnected", "末包已确认，校验连接已结束；暂按盒子重启处理，等待重新连接", .warning),
            ("危险帧守卫拦下 TX 144/0", "已拦截一条不符合要求的保存指令，本次设置未发送", .warning)
        ]
        for (original, message, level) in translations {
            try run("Chinese meaning: \(original)") {
                var store = XTLogStore()
                store.append(original, at: origin)
                try expect(store.entries.count == 1, "known technical state missing")
                try expect(store.entries.first?.message == message && store.entries.first?.level == level,
                           "known state meaning or level changed")
                try expect(store.entries.first?.date == origin && store.entries.first?.lastDate == origin &&
                           store.entries.first?.repetitions == 1, "known event metadata wrong")
                try expect(store.diagnosticLines.first.map { originalBytes($0, equal: original) } == true,
                           "translation overwrote technical original")
                try expect(store.summaryRevision == 1 && store.hiddenRoutineCount == 0, "known event not counted as visible")
            }
        }

        let severities: [(String, XTLogLevel)] = [
            ("❌ 自定义底层故障 opaque=0xE1", .error),
            ("更新失败：盒子回报 status=0x02", .error), ("校验未确认：opaque=0x03", .error),
            ("连接失败：peer closed", .error), ("服务发现失败：timeout", .error),
            ("特征发现失败：missing", .error), ("通知订阅失败 UUID：denied", .error),
            ("未获得蓝牙权限", .error), ("蓝牙未开启", .error), ("所选文件是空的（0 字节）", .error),
            ("test.bin 是空文件", .error), ("固件过大", .error), ("固件 CRC32 不符，已中止", .error),
            ("页帧被拒：checksum", .error), ("日志导出失败：disk full", .error), ("数据通知已停止，请重新连接", .error),
            ("⚠️ 自定义警告 opaque=0xE2", .warning), ("保存应答超时，正在回读盒子实际状态确认结果", .warning),
            ("连接已断开：peer reset", .warning), ("包 #1 被拒（第 2 次）：status=0x03", .warning),
            ("进入升级模式未确认（第 1 次）：status=0x01", .warning),
            ("bootloader 第 2 次重试：timeout", .error),
            ("重连超时，请重新连接；本次刷写已结束，本地占用已释放", .warning),
            ("固件更新完成，状态未同步，请重新连接或刷新", .warning),
            ("读取完成", .success), ("小特盒子已重新连接，状态已刷新", .success),
            ("全部关闭完成（保留模式位）", .success)
        ]
        for (original, level) in severities {
            try run("severity and reason preservation: \(original)") {
                var store = XTLogStore()
                store.append(original, at: origin)
                try expect(store.entries.count == 1 && store.entries.first?.level == level, "severity or visibility lost")
                let message = store.entries.first?.message ?? ""
                try expect(!message.isEmpty, "visible event has empty reason")
                try expect(store.diagnosticLines.first.map { originalBytes($0, equal: original) } == true,
                           "error/success original lost")
                try expect(store.hiddenRoutineCount == 0 && store.summaryRevision == 1,
                           "error/success treated as routine detail")
                if original.contains("status=") {
                    try expect(message.contains("盒子应答码=") && !message.contains("status="), "technical status label not explained")
                    try expect(message.contains(original.components(separatedBy: "status=").last!), "status code value lost")
                }
                if original.contains("bootloader") {
                    try expect(message.contains("升级程序") && !message.contains("bootloader"), "bootloader label not explained")
                }
            }
        }

        // Swift 字符串按扩展字素匹配；三种警告符号都应保留级别，且不被明细前缀隐藏。
        let warningSymbols = ["\u{26A0}", "\u{26A0}\u{FE0E}", "\u{26A0}\u{FE0F}"]
        for symbol in warningSymbols {
            for prefix in ["", "CRC ", "已扫到的设备："] {
                let original = "\(prefix)\(symbol) 自定义提醒 opaque=0xE2"
                try run("warning symbol variants survive prefixes: \(original)") {
                    var store = XTLogStore()
                    store.append(original, at: origin)
                    try expect(store.entries.count == 1 && store.entries.first?.level == .warning,
                               "warning symbol variant was hidden or misclassified")
                    try expect(store.entries.first?.message == "\(prefix)自定义提醒 opaque=0xE2",
                               "warning symbol cleanup changed the reason")
                    try expect(store.diagnosticLines.first.map { originalBytes($0, equal: original) } == true,
                               "warning symbol variant original was changed")
                    try expect(store.hiddenRoutineCount == 0 && store.summaryRevision == 1 &&
                               store.receivedFrames == 0 && store.sentFrames == 0,
                               "warning symbol variant counted as hidden or wire data")
                }
            }
        }

        // Fail visibly if a detail/noise prefix swallows a warning/error before severity detection.
        // These are preservation requirements, not a copy of the classifier implementation.
        let prefixedErrors: [(String, String, XTLogLevel)] = [
            ("CRC 校验失败：expected=12345678 actual=87654321", "expected=12345678 actual=87654321", .error),
            ("4096 字节 · CRC 12345678 · md5t abcdef 不符，已中止", "md5t abcdef 不符，已中止", .error),
            ("发现设备 XiaoteBox：连接失败 opaque=0xE9", "连接失败 opaque=0xE9", .error),
            ("已扫到的设备：扫描失败 opaque=0xEA", "扫描失败 opaque=0xEA", .warning),
            ("跳过 XiaoteBox，不是小特盒子：❌ 自定义错误 opaque=0xEB", "自定义错误 opaque=0xEB", .error),
            ("RX 55 AA 72 04 00 00 75 错误：opaque=0xEC", "错误：opaque=0xEC", .error),
            ("TX 55 AA 72 03 00 00 74 发送失败：opaque=0xED", "发送失败：opaque=0xED", .warning),
            ("开始搜索 XiaoteBox 超时：opaque=0xEE", "超时：opaque=0xEE", .warning),
            ("服务与通知就绪，但通知订阅失败：opaque=0xEF", "通知订阅失败：opaque=0xEF", .error),
            ("144/0 读取成功，flags=0x77；页帧被拒：opaque=0xF0", "页帧被拒：opaque=0xF0", .error),
            ("回读一致 ✓ flags=0x77；扩展状态未同步：opaque=0xF1", "未同步：opaque=0xF1", .warning),
            ("✅ 固件更新完成，但校验未确认：opaque=0xF2", "校验未确认：opaque=0xF2", .error),
            ("CRC ERROR expected=1234 actual=5678", "ERROR expected=1234 actual=5678", .error),
            ("已扫到的设备：scan failed opaque=0xF3", "scan failed opaque=0xF3", .error),
            ("发现设备 XiaoteBox：transport Failure opaque=0xF4", "transport Failure opaque=0xF4", .error),
            ("跳过 XiaoteBox，不是小特盒子：Timeout opaque=0xF5", "Timeout opaque=0xF5", .error)
        ]
        for (original, reason, level) in prefixedErrors {
            try run("errors survive detail prefixes: \(original)") {
                var store = XTLogStore()
                store.append(original, at: origin)
                try expect(store.entries.count == 1, "detail prefix swallowed warning/error: \(original)")
                try expect(store.entries.first?.level == level, "detail-prefixed failure lost severity")
                try expect(store.entries.first?.message.contains(reason) == true, "detail-prefixed failure lost original reason")
                try expect(store.hiddenRoutineCount == 0 && store.summaryRevision == 1, "visible failure counted as hidden")
                try expect(store.receivedFrames == 0 && store.sentFrames == 0, "failure text counted as a wire frame")
                try expect(store.diagnosticLines.first.map { originalBytes($0, equal: original) } == true,
                           "detail-prefixed error original missing")
            }
        }
        try run("Chinese severity labels") {
            try expect(XTLogLevel.info.rawValue == "提示" && XTLogLevel.success.rawValue == "完成" &&
                       XTLogLevel.warning.rawValue == "注意" && XTLogLevel.error.rawValue == "失败",
                       "severity labels are not user-facing Chinese")
        }
        print("LOG_SUMMARY_REGRESSION_OK cases=\(cases) assertions=\(assertions)")
    }
}
