import CoreLocation
import Foundation
import WeatherKit

/// The day's weather at the resort (#1147) from Apple Weather (WeatherKit, history from August 2021): temperatures,
/// conditions, fresh snow and wind. Fetched once per ski day and kept with the season (`SkiSeasonStore`).
struct SkiWeather: Codable, Equatable {
    var high: Double
    var low: Double
    /// SF Symbol for the day's conditions.
    var symbol: String
    var condition: String
    /// Snow that fell that day, cm.
    var snowCm: Double
    var windKmh: Double

    /// Weather on `date` at the day's base (lowest point); nil without the entitlement, network or data.
    static func fetch(lat: Double, lon: Double, on date: Date) async -> SkiWeather? {
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        guard let end = cal.date(byAdding: .day, value: 1, to: start),
              let days = try? await WeatherService.shared.weather(for: CLLocation(latitude: lat, longitude: lon),
                                                                    including: .daily(startDate: start, endDate: end)),
              let d = days.first else { return nil }
        return SkiWeather(high: d.highTemperature.converted(to: .celsius).value, low: d.lowTemperature.converted(to: .celsius).value,
                          symbol: d.symbolName, condition: d.condition.description,
                          snowCm: d.snowfallAmount.converted(to: .centimeters).value,
                          windKmh: d.wind.speed.converted(to: .kilometersPerHour).value)
    }

    /// "−6° / −1° · 18 cm fresh · wind 12 km/h"
    var line: String {
        var parts = ["\(Int(low.rounded()))° / \(Int(high.rounded()))°"]
        if snowCm >= 1 { parts.append("\(Int(snowCm.rounded())) cm fresh") }
        if windKmh >= 15 { parts.append("wind \(Int(windKmh.rounded())) km/h") }
        return parts.joined(separator: " · ")
    }
}

/// Apple Weather's mark and legal link, required wherever WeatherKit data shows.
@MainActor @Observable
final class WeatherAttributionStore {
    static let shared = WeatherAttributionStore()
    private(set) var mark: URL?
    private(set) var legal: URL?

    func load() async {
        guard mark == nil, let a = try? await WeatherService.shared.attribution else { return }
        mark = a.combinedMarkDarkURL
        legal = a.legalPageURL
    }
}
