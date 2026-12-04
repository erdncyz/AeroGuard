import CoreFoundation
import Foundation

/// Turns a WebView air-quality message into the single App Group record the widget reads.
/// The source measurement time is preserved. Invalid, mixed, or future-dated payloads are dropped.
enum AirQualitySnapshot {
    static func record(from body: [String: Any], now: Date = Date()) -> [String: Any]? {
        guard JSONSerialization.isValidJSONObject(body) else { return nil }
        let aqi = finiteNumber(body["aqi"])
        let stationId = positiveInteger(body["stationId"])
        let latitude = finiteNumber(body["latitude"])
        let longitude = finiteNumber(body["longitude"])
        let location = (body["location"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let aqi, (0...10_000).contains(aqi),
              let stationId,
              let latitude, let longitude,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              !location.isEmpty,
              let observedAt = observationDate(from: body["observedAt"] as? String, now: now)
        else { return nil }

        return [
            "aqi": aqi,
            "stationId": stationId,
            "location": location,
            "observedAt": observedAt.timeIntervalSince1970,
            "latitude": latitude,
            "longitude": longitude,
        ]
    }

    private static func finiteNumber(_ raw: Any?) -> Double? {
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.range(
                of: #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"#,
                options: .regularExpression
            ) != nil, let number = Double(trimmed), number.isFinite else { return nil }
            return number
        }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue.isFinite ? number.doubleValue : nil
    }

    private static func positiveInteger(_ raw: Any?) -> Int? {
        guard let value = finiteNumber(raw), value > 0, value < Double(Int.max), value.rounded() == value else { return nil }
        return Int(value)
    }

    /// Accepts ISO-8601 instants with `Z` or a numeric offset, with or without fractional seconds.
    /// A station-local clock without an offset is rejected so it cannot be shifted into the device time zone.
    /// Impossible calendar dates are rejected too; some parsers roll 30 February into March.
    private static func observationDate(from timestamp: String?, now: Date) -> Date? {
        guard var timestamp = timestamp?.trimmingCharacters(in: .whitespacesAndNewlines), !timestamp.isEmpty else { return nil }
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: timestamp, range: NSRange(timestamp.startIndex..., in: timestamp)),
              match.range.length == timestamp.utf16.count
        else { return nil }
        func part(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: timestamp) else { return nil }
            return String(timestamp[range])
        }
        guard let year = part(1).flatMap(Int.init), let month = part(2).flatMap(Int.init),
              let day = part(3).flatMap(Int.init), let hour = part(4).flatMap(Int.init),
              let minute = part(5).flatMap(Int.init), let suffix = part(7)
        else { return nil }
        let second = part(6).flatMap(Int.init) ?? 0
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let expected = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let calendarDate = calendar.date(from: expected),
              calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: calendarDate) == expected
        else { return nil }

        if suffix.uppercased() != "Z" {
            let digits = suffix.dropFirst().replacingOccurrences(of: ":", with: "")
            guard digits.count == 4,
                  let offsetHours = Int(digits.prefix(2)), let offsetMinutes = Int(digits.suffix(2)),
                  offsetHours <= 14, offsetMinutes < 60, offsetHours < 14 || offsetMinutes == 0
            else { return nil }
            if !suffix.contains(":") {
                timestamp = String(timestamp.dropLast(suffix.count)) + String(suffix.prefix(1)) + digits.prefix(2) + ":" + digits.suffix(2)
            }
        }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: timestamp) ?? basic.date(from: timestamp),
              date.timeIntervalSince1970 > 0,
              date.timeIntervalSince(now) <= 5 * 60
        else { return nil }
        return date
    }
}
