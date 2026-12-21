import Foundation

// Complete ski / snowboard day (#1141): vitals per run and on each lift (#1142), per-run detail (#1144), day totals and
// badges (#1145), riding style (#1146), season bests and challenges (#1148), Coach notes on fatigue (#1149).

/// Riding style the Watch measured (#1146), read back from the workout's metadata.
public struct RideStyle: Equatable, Sendable {
    public struct Jump: Equatable, Sendable {
        public var start: Date
        public var seconds: Double
        public init(start: Date, seconds: Double) {
            self.start = start
            self.seconds = seconds
        }
    }

    public struct Smooth: Equatable, Sendable {
        public var at: Date
        public var score: Int
        public init(at: Date, score: Int) {
            self.at = at
            self.score = score
        }
    }

    public var turns: [Date]
    public var jumps: [Jump]
    public var smooth: [Smooth]

    public init(turns: [Date] = [], jumps: [Jump] = [], smooth: [Smooth] = []) {
        self.turns = turns
        self.jumps = jumps
        self.smooth = smooth
    }

    /// The Watch's texts (seconds from `start`): turns "12 15 …", jumps "120:0.6 …", smoothness "30:82 …". Nil when empty.
    public static func parse(start: Date, turns: String?, jumps: String?, smooth: String?) -> RideStyle? {
        func pairs(_ s: String?) -> [(Double, Double)] {
            (s ?? "").split(separator: " ").compactMap { item in
                let p = item.split(separator: ":")
                guard p.count == 2, let a = Double(p[0]), let b = Double(p[1]) else { return nil }
                return (a, b)
            }
        }
        let t = (turns ?? "").split(separator: " ").compactMap { Double($0) }.map { start.addingTimeInterval($0) }
        let j = pairs(jumps).map { Jump(start: start.addingTimeInterval($0.0), seconds: $0.1) }
        let s = pairs(smooth).map { Smooth(at: start.addingTimeInterval($0.0), score: Int($0.1)) }
        return t.isEmpty && j.isEmpty && s.isEmpty ? nil : RideStyle(turns: t, jumps: j, smooth: s)
    }
}

/// Everything the ski day page shows about one day.
public struct SkiDay: Equatable, Sendable {
    public struct RunInsight: Equatable, Sendable {
        public var run: SportTrack.Run
        public var start: Date
        public var end: Date
        public var avgHR: Double?
        public var maxHR: Double?
        /// Steepest stretch going down, degrees.
        public var steepestDeg: Double?
        /// From the Watch's motion, else estimated from the GPS track's zig-zag (`turnsEstimated`).
        public var turns: Int
        public var turnsEstimated: Bool
        public var jumps: Int
        public var bestAir: Double?
        /// 0–100, nil without the Watch's motion.
        public var smooth: Int?
    }

    public struct LiftInsight: Equatable, Sendable {
        public var from: Int
        public var to: Int
        public var start: Date
        public var seconds: TimeInterval
        /// Metres gained.
        public var gain: Double
        /// Heart rate at the bottom and lowest on the way up; recovery = drop.
        public var hrStart: Double?
        public var hrLow: Double?
        public var recovery: Double? {
            guard let a = hrStart, let b = hrLow, a > b else { return nil }
            return a - b
        }
    }

    public enum Item: Equatable, Sendable {
        case run(Int)
        case lift(Int)
        /// A break of 5 min or more.
        case rest(start: Date, seconds: TimeInterval)
    }

    public var runs: [RunInsight]
    public var lifts: [LiftInsight]
    public var timeline: [Item]
    /// Seconds in heart-rate zones 1–5 (under 60, 60–70, 70–80, 80–90, 90+ % of max).
    public var zones: [TimeInterval]
    public var vertical: Double
    public var meters: Double
    public var ride: TimeInterval
    public var liftTime: TimeInterval
    public var rest: TimeInterval
    public var avgHR: Double?
    public var peakHR: Double?

    public var fastest: Int? { runs.indices.max { runs[$0].run.topKmh < runs[$1].run.topKmh } }
    public var longest: Int? { runs.indices.max { runs[$0].run.meters < runs[$1].run.meters } }
    public var biggestDrop: Int? { runs.indices.max { runs[$0].run.drop < runs[$1].run.drop } }
    public var hardest: Int? { runs.indices.filter { runs[$0].maxHR != nil }.max { runs[$0].maxHR! < runs[$1].maxHR! } }
    public var topKmh: Double { runs.map(\.run.topKmh).max() ?? 0 }
    public var turns: Int { runs.map(\.turns).reduce(0, +) }
    public var jumps: Int { runs.map(\.jumps).reduce(0, +) }
    public var bestAir: Double? { runs.compactMap(\.bestAir).max() }
    public var smooth: Int? {
        let s = runs.compactMap(\.smooth)
        return s.isEmpty ? nil : s.reduce(0, +) / s.count
    }
    public var avgRecovery: Double? {
        let r = lifts.compactMap(\.recovery)
        return r.isEmpty ? nil : r.reduce(0, +) / Double(r.count)
    }

    /// Late runs vs early ones (needs 4+ runs): average speed change in % and heart rate change in bpm. Slower with a
    /// higher heart rate = tired legs.
    public var fatigue: (speed: Double, hr: Double?)? {
        guard runs.count >= 4 else { return nil }
        let third = max(1, runs.count / 3)
        let early = runs.prefix(third), late = runs.suffix(third)
        func avg(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count) }
        guard let a = avg(early.map(\.run.avgKmh)), let b = avg(late.map(\.run.avgKmh)), a > 0 else { return nil }
        let hr: Double? = {
            guard let x = avg(early.compactMap(\.avgHR)), let y = avg(late.compactMap(\.avgHR)) else { return nil }
            return y - x
        }()
        return ((b - a) / a * 100, hr)
    }

    /// Tired legs: late runs 8 % slower or more, or slower with heart rate 5+ bpm higher.
    public var legsFaded: Bool {
        guard let f = fatigue else { return false }
        return f.speed <= -8 || (f.speed < 0 && (f.hr ?? 0) >= 5)
    }

    public static func zone(_ hr: Double, max: Double) -> Int {
        let p = hr / max
        return p < 0.6 ? 0 : p < 0.7 ? 1 : p < 0.8 ? 2 : p < 0.9 ? 3 : 4
    }

    /// `maxHR`: the member's max heart rate (profile or age), else the day's highest.
    public init(track: SportTrack, maxHR: Double? = nil) {
        let pts = track.points
        let runList = track.runs()
        let grades = track.grades(window: 40)
        let peak = pts.compactMap(\.hr).max()
        let hrMax = maxHR ?? peak ?? 190
        let style = track.style

        let runInsights = runList.map { r -> RunInsight in
            let span = pts[r.from...r.to]
            let hrs = span.compactMap(\.hr)
            let start = pts[r.from].time, end = pts[r.to].time
            let steep = grades[r.from...r.to].min().flatMap { $0 < -3 ? atan(-$0 / 100) * 180 / .pi : nil }
            let inRun: (Date) -> Bool = { $0 >= start && $0 <= end }
            let jumps = style?.jumps.filter { inRun($0.start) } ?? []
            let smooth = style?.smooth.filter { inRun($0.at) }.map(\.score) ?? []
            let watchTurns = style.map { $0.turns.filter(inRun).count }
            return RunInsight(run: r, start: start, end: end,
                              avgHR: hrs.isEmpty ? nil : hrs.reduce(0, +) / Double(hrs.count), maxHR: hrs.max(),
                              steepestDeg: steep,
                              turns: watchTurns ?? track.estimatedTurns(r), turnsEstimated: watchTurns == nil,
                              jumps: jumps.count, bestAir: jumps.map(\.seconds).max(),
                              smooth: smooth.isEmpty ? nil : smooth.reduce(0, +) / smooth.count)
        }

        let parts = track.dayParts()
        let liftInsights = parts.filter { $0.kind == .lift }.compactMap { p -> LiftInsight? in
            let span = pts[p.from...p.to]
            let gain = (span.map(\.alt).max() ?? 0) - pts[p.from].alt
            guard p.seconds >= 60, gain >= 20 else { return nil }
            // Heart rate as the lift starts (the run's effort) and its lowest on the way up.
            let firstMinute = span.filter { $0.time.timeIntervalSince(pts[p.from].time) <= 45 }.compactMap(\.hr)
            return LiftInsight(from: p.from, to: p.to, start: pts[p.from].time, seconds: p.seconds, gain: gain,
                               hrStart: firstMinute.max(), hrLow: span.compactMap(\.hr).min())
        }

        var items: [(Date, Item)] = runInsights.enumerated().map { ($0.element.start, Item.run($0.offset)) }
        items += liftInsights.enumerated().map { ($0.element.start, Item.lift($0.offset)) }
        items += parts.filter { $0.kind == .rest && $0.seconds >= 300 }.map { (pts[$0.from].time, Item.rest(start: pts[$0.from].time, seconds: $0.seconds)) }
        runs = runInsights
        lifts = liftInsights
        timeline = items.sorted { $0.0 < $1.0 }.map { $0.1 }

        var z = [TimeInterval](repeating: 0, count: 5)
        if pts.count > 1 {
            for i in 0..<(pts.count - 1) {
                guard let hr = pts[i].hr else { continue }
                let dt = min(30, max(0, pts[i + 1].time.timeIntervalSince(pts[i].time)))
                z[Self.zone(hr, max: hrMax)] += dt
            }
        }
        zones = z
        vertical = track.vertical().down
        meters = track.meters
        let t = track.dayTotals()
        ride = t.ride
        liftTime = t.lift
        rest = t.rest
        let all = pts.compactMap(\.hr)
        avgHR = all.isEmpty ? nil : all.reduce(0, +) / Double(all.count)
        peakHR = peak
    }

    /// The day worked out on a whole track of `n` points, with its indexes moved onto that track thinned to `max` (#1178).
    public func moved(from n: Int, to max: Int) -> SkiDay {
        guard n > max else { return self }
        var d = self
        for i in d.runs.indices { d.runs[i].run = d.runs[i].run.moved(from: n, to: max) }
        for i in d.lifts.indices {
            d.lifts[i].from = SportTrack.thinIndex(d.lifts[i].from, from: n, to: max)
            d.lifts[i].to = SportTrack.thinIndex(d.lifts[i].to, from: n, to: max)
        }
        return d
    }

    /// Coach's short read of the day (#1149), most telling first.
    public func notes() -> [String] {
        var out: [String] = []
        if let i = fastest { out.append("Fastest on run \(i + 1): \(Int(runs[i].run.topKmh.rounded())) km/h.") }
        if let f = fatigue {
            if legsFaded {
                out.append("Legs faded late: last runs \(Int(abs(f.speed).rounded())) % slower" + ((f.hr ?? 0) >= 5 ? " with heart rate up \(Int(f.hr!.rounded())) bpm." : "."))
            } else if f.speed >= 3 {
                out.append("You got faster through the day (+\(Int(f.speed.rounded())) %). Warmed up well.")
            } else {
                out.append("Steady pace from first run to last.")
            }
        }
        if let r = avgRecovery { out.append("Heart rate dropped \(Int(r.rounded())) bpm on an average lift\(r >= 20 ? ": good recovery." : ".")") }
        if let s = smooth { out.append(s >= 75 ? "Smooth riding (\(s)/100)." : "Choppy riding (\(s)/100): softer knees on the next day.") }
        if vertical >= 4000 { out.append("Big day for the legs: \(String(format: "%.1f", vertical / 1000)) km down. Go easy on legs in the gym for a day.") }
        return out
    }
}

extension SportTrack {
    /// Turns estimated from the track's zig-zag when the Watch has no motion data (#1146): the heading swinging one way
    /// then the other by 20° or more counts one turn. Low-rate GPS misses short turns, so this is a floor.
    public func estimatedTurns(_ run: Run) -> Int {
        guard run.to > run.from + 2 else { return 0 }
        var headings: [Double] = []
        var last = points[run.from]
        for i in (run.from + 1)...run.to {
            let p = points[i]
            guard Self.metres(last, p) >= 6 else { continue }
            let k = cos(last.lat * .pi / 180)
            headings.append(atan2((p.lon - last.lon) * k, p.lat - last.lat) * 180 / .pi)
            last = p
        }
        guard headings.count > 2 else { return 0 }
        var turns = 0, dir = 0, swing = 0.0
        for i in 1..<headings.count {
            var d = headings[i] - headings[i - 1]
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            let s = d > 0 ? 1 : d < 0 ? -1 : 0
            guard s != 0 else { continue }
            if s == dir || dir == 0 {
                swing += abs(d)
                dir = s
            } else {
                if swing >= 20 { turns += 1 }
                dir = s
                swing = abs(d)
            }
        }
        if swing >= 20 { turns += 1 }
        return turns
    }
}

// MARK: - Season (#1148)

/// One ski / snowboard day, kept small so a season's worth loads instantly.
public struct SkiDaySummary: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var resort: String?
    public var vertical: Double
    public var meters: Double
    public var runs: Int
    public var topKmh: Double
    public var longestRun: Double
    public var turns: Int
    public var jumps: Int
    public var bestAir: Double?
    /// Piste labels ridden (when the piste map was on).
    public var pistes: [String]
    /// Track, thinned to ~120 points as lat, lon, … for the season map.
    public var line: [Double]
    /// How the numbers were worked out: 2 = from the whole track (#1178). Nil on older saves.
    public var version: Int?
    public static let current = 2

    public init(id: UUID, date: Date, resort: String? = nil, day: SkiDay, track: SportTrack, pistes: [String] = []) {
        self.id = id
        self.date = date
        self.resort = resort
        vertical = day.vertical
        meters = day.meters
        runs = day.runs.count
        topKmh = day.topKmh
        longestRun = day.runs.map(\.run.meters).max() ?? 0
        turns = day.turns
        jumps = day.jumps
        bestAir = day.bestAir
        self.pistes = pistes
        version = Self.current
        line = track.thinned(max: 120).points.flatMap { [($0.lat * 1e5).rounded() / 1e5, ($0.lon * 1e5).rounded() / 1e5] }
    }
}

public struct SkiSeason: Equatable, Sendable {
    public struct Challenge: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var symbol: String
        public var value: Double
        public var goal: Double
        public var done: Bool { value >= goal }
        public var progress: Double { goal > 0 ? min(1, value / goal) : 0 }
    }

    public var days: [SkiDaySummary]

    /// Days in the season that holds `date` (1 July to 30 June: southern and northern winters both fit one season).
    public init(all: [SkiDaySummary], around date: Date, calendar: Calendar = .current) {
        let start = Self.start(of: date, calendar: calendar)
        let end = calendar.date(byAdding: .year, value: 1, to: start) ?? date
        days = all.filter { $0.date >= start && $0.date < end }.sorted { $0.date < $1.date }
    }

    public static func start(of date: Date, calendar: Calendar = .current) -> Date {
        let y = calendar.component(.year, from: date), m = calendar.component(.month, from: date)
        return calendar.date(from: DateComponents(year: m >= 7 ? y : y - 1, month: 7, day: 1)) ?? date
    }

    public var vertical: Double { days.map(\.vertical).reduce(0, +) }
    public var meters: Double { days.map(\.meters).reduce(0, +) }
    public var runs: Int { days.map(\.runs).reduce(0, +) }
    public var topKmh: Double { days.map(\.topKmh).max() ?? 0 }
    public var longestRun: Double { days.map(\.longestRun).max() ?? 0 }
    public var biggestDay: SkiDaySummary? { days.max { $0.vertical < $1.vertical } }
    public var pistes: Set<String> { Set(days.flatMap(\.pistes)) }
    public var resorts: Set<String> { Set(days.compactMap(\.resort)) }

    /// Which season bests `day` set (compared with the days before it).
    public func records(for day: SkiDaySummary) -> [String] {
        let before = days.filter { $0.date < day.date }
        guard !before.isEmpty else { return [] }
        var out: [String] = []
        if day.topKmh > (before.map(\.topKmh).max() ?? 0) { out.append("Top speed") }
        if day.vertical > (before.map(\.vertical).max() ?? 0) { out.append("Biggest day") }
        if day.longestRun > (before.map(\.longestRun).max() ?? 0) { out.append("Longest run") }
        if let a = day.bestAir, a > (before.compactMap(\.bestAir).max() ?? 0) { out.append("Biggest air") }
        return out
    }

    public var challenges: [Challenge] {
        [
            Challenge(id: "vertical", title: "50 km down", symbol: "mountain.2.fill", value: vertical / 1000, goal: 50),
            Challenge(id: "days", title: "10 days on snow", symbol: "calendar", value: Double(days.count), goal: 10),
            Challenge(id: "speed", title: "80 km/h", symbol: "bolt.fill", value: topKmh, goal: 80),
            Challenge(id: "pistes", title: "30 pistes", symbol: "map.fill", value: Double(pistes.count), goal: 30),
            Challenge(id: "resorts", title: "3 resorts", symbol: "flag.fill", value: Double(resorts.count), goal: 3),
            Challenge(id: "air", title: "50 jumps", symbol: "figure.snowboarding", value: Double(days.map(\.jumps).reduce(0, +)), goal: 50),
        ]
    }
}
