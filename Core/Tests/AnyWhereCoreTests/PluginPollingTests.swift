import XCTest
@testable import AnyWhereCore

final class PluginPollingTests: XCTestCase {
    func testDailyAndOvernightWindows() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        var config = PluginPolling()
        func next(_ d: Date) -> Date? { config.next(at: d, calendar: calendar) }
        XCTAssertEqual(next(date(25, 23)), date(25, 23))
        config.limited = true
        config.weekdays = [2,3,4,5,6]
        XCTAssertEqual(next(date(25, 8, 59)), date(25, 9))
        XCTAssertEqual(next(date(25, 9)), date(25, 9))
        XCTAssertEqual(next(date(25, 18, 29)), date(25, 18, 29))
        XCTAssertEqual(next(date(25, 18, 30)), date(28, 9))
        config.start = 22 * 60
        config.end = 8 * 60
        config.weekdays = [6]
        XCTAssertEqual(next(date(26, 7)), date(26, 7))
        XCTAssertEqual(next(date(26, 8)), calendar.date(byAdding: .day, value: 7, to: date(25, 22)))
        XCTAssertEqual(next(date(25, 4)), date(25, 22))
        config.enabled = false
        XCTAssertNil(next(date(25, 23)))
    }

    func testLimitsAndPersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PluginServiceStore(directory: root)
        var config = try store.polling()
        XCTAssertEqual(config.interval, 30)
        for interval in [30, 31, 180] {
            config.interval = interval
            try store.setPolling(config)
            XCTAssertEqual(try store.polling(), config)
        }
        for interval in [29,181] {
            config.interval = interval
            XCTAssertThrowsError(try store.setPolling(config))
        }
        config.interval = 60
        config.limited = true
        config.end = config.start
        XCTAssertThrowsError(try store.setPolling(config))
        config.end = 1440
        XCTAssertThrowsError(try store.setPolling(config))
        config.end = 120
        config.weekdays = []
        XCTAssertThrowsError(try store.setPolling(config))
        XCTAssertEqual(try store.polling().interval, 180)
    }

    func testPollingCapabilityGuard() throws {
        let manifest = #"""
        {"schemaVersion":5,"uiApiVersion":1,"name":"Polling","actions":[{
          "id":"poll","title":"Poll","contextMenu":false,"launcher":{"keywords":["poll"]},
          "ui":{"entry":"index.html"},"capabilities":["polling"],
          "commands":{"entry":"worker.html","storageKeys":[],"poll":"check","operations":{
            "check":{"description":"Check","inputSchema":{"type":"object"},"readOnly":false}
          }}
        }]}
        """#
        var pack = try PackManifest.decode(Data(manifest.utf8))
        try pack.validate()
        pack.actions[0].capabilities.removeAll { $0 == .polling }
        XCTAssertThrowsError(try pack.validate())
        pack.actions[0].capabilities.append(.polling)
        pack.actions[0].commands?.poll = "missing"
        XCTAssertThrowsError(try pack.validate())
    }
}
