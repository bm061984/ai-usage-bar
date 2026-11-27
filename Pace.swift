import Foundation

enum Pace: Int {
    case unknown, safe, close, risk

    static func estimate(used: Double, reset: TimeInterval?, duration: TimeInterval?, now: TimeInterval) -> Pace {
        guard (0...100).contains(used), let reset, let duration, duration > 0 else { return .unknown }
        let left = reset - now
        guard left > 0, left <= duration + 60 else { return .unknown }
        if used >= 100 { return .risk }
        let elapsed = max(0, duration - left)
        if used == 0 { return .safe }
        guard elapsed > 0 else { return .unknown }
        let runway = elapsed * (100 - used) / used
        if runway < left { return .risk }
        if runway <= left * 1.2 { return .close }
        return .safe
    }

    var description: String {
        switch self {
        case .unknown: return "нет прогноза"
        case .safe: return "по текущему темпу хватит"
        case .close: return "по текущему темпу впритык"
        case .risk: return "по текущему темпу может не хватить"
        }
    }
}

func grokReset(_ text: String, measuredAt: TimeInterval, zone: TimeZone = .current) -> TimeInterval? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let year = calendar.component(.year, from: Date(timeIntervalSince1970: measuredAt))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.calendar = calendar
    formatter.dateFormat = text.hasSuffix("AM") || text.hasSuffix("PM") ? "yyyy MMMM d, h:mm a" : "yyyy MMMM d, HH:mm"
    for candidate in [year, year + 1] {
        guard let timestamp = formatter.date(from: "\(candidate) \(text)")?.timeIntervalSince1970 else { continue }
        if timestamp > measuredAt, timestamp - measuredAt <= 7 * 86_400 + 60 { return timestamp }
    }
    return nil
}
