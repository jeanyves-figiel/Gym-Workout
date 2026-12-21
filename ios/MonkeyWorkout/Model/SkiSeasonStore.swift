import CoreLocation
import Foundation
import Observation
import WorkoutEngine

/// Ski / snowboard season (#1148): one small summary per day on snow, built once from Apple Health and kept on this
/// iPhone, so season totals, bests, challenges and the season map open instantly. Resort names come from Apple's
/// reverse geocoder (#1147), never a third party.
@MainActor @Observable
final class SkiSeasonStore {
    static let shared = SkiSeasonStore()

    private(set) var days: [SkiDaySummary] = []
    private(set) var loading = false

    /// Apple Weather per day (#1147), by workout id.
    private(set) var weatherByDay: [UUID: SkiWeather] = [:]

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ski-days.json")
    private let weatherFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ski-weather.json")

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([SkiDaySummary].self, from: data) {
            days = saved
        }
        if let data = try? Data(contentsOf: weatherFile), let saved = try? JSONDecoder().decode([UUID: SkiWeather].self, from: data) {
            weatherByDay = saved
        }
    }

    /// The day's weather, fetched once from Apple Weather at the base station.
    func weather(for id: UUID, date: Date, track: SportTrack) async -> SkiWeather? {
        if let w = weatherByDay[id] { return w }
        guard let low = track.points.min(by: { $0.alt < $1.alt }),
              let w = await SkiWeather.fetch(lat: low.lat, lon: low.lon, on: date) else { return nil }
        weatherByDay[id] = w
        if let data = try? JSONEncoder().encode(weatherByDay) { try? data.write(to: weatherFile, options: .atomic) }
        return w
    }

    func season(around date: Date) -> SkiSeason { SkiSeason(all: days, around: date) }

    func summary(_ id: UUID) -> SkiDaySummary? { days.first { $0.id == id } }

    /// Adds or replaces one day (the session page saves what it worked out, piste names included).
    func save(_ s: SkiDaySummary) {
        days.removeAll { $0.id == s.id }
        days.append(s)
        persist()
    }

    /// Days of this season Health has that aren't summarised yet; each route is read once.
    func refresh(health: HealthManager, maxHR: Double?) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        // Days summed up before the whole track was read (#1178) are worked out again, once.
        let known = Set(days.filter { $0.version == SkiDaySummary.current }.map(\.id))
        let mine = account
        for w in await health.downhillWorkouts(since: SkiSeason.start(of: Date())) where !known.contains(w.id) {
            guard var track = await health.track(for: w.id), track.points.count >= 2 else { continue }
            track.style = await health.skiExtras(for: w.id).style
            let full = track
            let day = await Task.detached(priority: .utility) { SkiDay(track: full, maxHR: maxHR) }.value
            let old = summary(w.id)
            var resort = old?.resort
            if resort == nil { resort = await Self.resort(full) }
            guard mine == account else { return }
            save(SkiDaySummary(id: w.id, date: w.start, resort: resort, day: day, track: full, pistes: old?.pistes ?? []))
        }
    }

    /// Resort or town at the day's lowest point (the base station): Apple's points of interest first, else the locality.
    static func resort(_ track: SportTrack) async -> String? {
        guard let low = track.points.min(by: { $0.alt < $1.alt }) else { return nil }
        let place = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: low.lat, longitude: low.lon)).first
        return place?.areasOfInterest?.first ?? place?.locality ?? place?.name
    }

    /// Bumped on sign-out, so a refresh still running doesn't write into the next account's season.
    @ObservationIgnored private var account = 0

    /// Ski days, resorts and their weather belong to the account that signs out (#1182).
    func signOut() {
        account += 1
        days = []
        weatherByDay = [:]
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: weatherFile)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(days) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
