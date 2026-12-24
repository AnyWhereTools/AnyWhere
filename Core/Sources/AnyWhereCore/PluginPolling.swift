import Foundation

public struct PluginPolling: Codable, Equatable, Sendable {
    public var enabled = true
    public var interval = 30
    public var limited = false
    public var start = 9 * 60
    public var end = 18 * 60 + 30
    public var weekdays = Array(1...7)
    public var options: [String: JSONValue] = [:]

    public init() {}

    public func validate() throws {
        guard (30...180).contains(interval), (0..<1440).contains(start), (0..<1440).contains(end),
              !limited || start != end, !weekdays.isEmpty, Set(weekdays).count == weekdays.count,
              weekdays.allSatisfy({ (1...7).contains($0) }), try JSONEncoder().encode(options).count <= 8192 else {
            throw PluginError(.invalidArguments, "Invalid polling interval, time window, weekdays or options.")
        }
    }

    /// Weekdays belong to the start of a window, even when it ends on the following day.
    public func next(at date: Date, calendar: Calendar = .current) -> Date? {
        guard enabled else { return nil }
        guard limited else { return date }
        let today = calendar.startOfDay(for: date)
        for offset in -1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let last = calendar.date(byAdding: .day, value: end < start ? 1 : 0, to: day),
                  let from = calendar.date(bySettingHour: start / 60, minute: start % 60, second: 0, of: day),
                  let until = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: last),
                  date < until, from < until else { continue }
            return max(from, date)
        }
        return nil
    }
}
