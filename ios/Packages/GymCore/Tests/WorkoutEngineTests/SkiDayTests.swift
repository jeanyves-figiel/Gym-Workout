import Foundation
import Testing
@testable import WorkoutEngine

/// Complete ski day (#1141): vitals, lifts, timeline, style, season.
@Suite struct SkiDayTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Lift up then run down, `cycles` times; heart rate 165 riding, falling from 165 to 115 on the lift.
    /// `slower`: each later run is this much slower (m/s per run), to make tired legs.
    private func day(cycles: Int, slower: Double = 0) -> SportTrack {
        var pts: [SportTrack.Point] = []
        var t = t0
        var lon = 9.0
        for c in 0..<cycles {
            let up = stride(from: 0.0, through: 300, by: 20).map { $0 }
            for (k, a) in up.enumerated() {
                pts.append(.init(lat: 46, lon: lon, alt: a, speed: 4, time: t, hr: 165 - Double(k) * 50 / Double(up.count - 1)))
                lon += 0.0005
                t.addTimeInterval(10)
            }
            let down = stride(from: 280.0, through: 0, by: -20).map { $0 }
            for a in down {
                let v = max(2, 12 - slower * Double(c))
                pts.append(.init(lat: 46, lon: lon, alt: a, speed: v, time: t, hr: 165))
                lon += v * 10 / 77_000
                t.addTimeInterval(10)
            }
        }
        return SportTrack(points: pts)
    }

    @Test func runsLiftsAndVitals() {
        let d = SkiDay(track: day(cycles: 3), maxHR: 190)
        #expect(d.runs.count == 3)
        #expect(d.lifts.count >= 2)
        // Each run starts at the lift top (heart rate already down), so the average sits just under 165.
        #expect(d.runs.allSatisfy { ($0.avgHR ?? 0) > 160 && $0.maxHR == 165 })
        let r = d.lifts.compactMap(\.recovery)
        #expect(!r.isEmpty && r.allSatisfy { $0 >= 40 })
        #expect(d.peakHR == 165)
        // 165 / 190 = 87 % → zone 4 (index 3) holds the riding.
        #expect(d.zones[3] > d.zones[0])
        #expect(abs(d.zones.reduce(0, +) - day(cycles: 3).seconds) < 1)
        #expect(d.fastest != nil && d.longest != nil && d.biggestDrop != nil)
    }

    @Test func sameNumbersHoweverFewPoints() { // #1178
        // One fix a second: the 10 s fixes with the seconds between filled in.
        let coarse = day(cycles: 5, slower: 1).points
        var pts: [SportTrack.Point] = []
        for (a, b) in zip(coarse, coarse.dropFirst()) {
            for k in 0..<10 {
                let f = Double(k) / 10
                pts.append(.init(lat: a.lat, lon: a.lon + (b.lon - a.lon) * f, alt: a.alt + (b.alt - a.alt) * f, speed: a.speed,
                                 time: a.time.addingTimeInterval(Double(k)), hr: a.hr))
            }
        }
        let full = SportTrack(points: pts)
        let d = SkiDay(track: full, maxHR: 190)
        #expect(d.runs.count == 5)
        for max in [60, 300, 600] {
            let thin = full.thinned(max: max)
            #expect(thin.points.count == max)
            #expect(thin.topKmh == full.topKmh && thin.meters == full.meters && thin.vertical() == full.vertical())
            #expect(thin.runs().map(\.drop) == full.runs().map(\.drop))
            let m = d.moved(from: full.points.count, to: max)
            #expect(m.vertical == d.vertical && m.topKmh == d.topKmh && m.turns == d.turns)
            for r in m.runs {
                #expect(r.run.from <= r.run.to && r.run.to < max)
                #expect(abs(thin.points[r.run.from].time.timeIntervalSince(r.start)) <= full.seconds / Double(max))
            }
        }
    }

    @Test func standingStillAddsNoDistance() { // #1178
        let pts = (0..<600).map { i in
            SportTrack.Point(lat: 46 + (i % 2 == 0 ? 0.00001 : 0), lon: 9, alt: 1000, speed: 0, time: t0.addingTimeInterval(Double(i)))
        }
        #expect(SportTrack(points: pts).meters == 0)
    }

    @Test func timelineAlternates() {
        let d = SkiDay(track: day(cycles: 3))
        let kinds = d.timeline.map { item -> String in
            switch item {
            case .run: "r"
            case .lift: "l"
            case .rest: "b"
            }
        }
        #expect(kinds.first == "l")
        #expect(!kinds.joined().contains("rr"))
    }

    @Test func tiredLegs() {
        let fresh = SkiDay(track: day(cycles: 6))
        #expect(fresh.legsFaded == false)
        let tired = SkiDay(track: day(cycles: 6, slower: 1.2))
        #expect(tired.legsFaded)
        #expect((tired.fatigue?.speed ?? 0) < -8)
        #expect(tired.notes().contains { $0.hasPrefix("Legs faded") })
    }

    @Test func watchStyleSplitPerRun() {
        var t = day(cycles: 2)
        let runs = t.runs()
        let r0 = t.points[runs[0].from].time, r1 = t.points[runs[1].from].time
        let turns = (1...12).map { r0.addingTimeInterval(Double($0) * 5) } + (1...4).map { r1.addingTimeInterval(Double($0) * 5) }
        t.style = RideStyle(turns: turns, jumps: [.init(start: r1.addingTimeInterval(20), seconds: 0.9)],
                            smooth: [.init(at: r0.addingTimeInterval(30), score: 80), .init(at: r1.addingTimeInterval(30), score: 60)])
        let d = SkiDay(track: t)
        #expect(d.runs.map(\.turns) == [12, 4])
        #expect(d.runs.allSatisfy { !$0.turnsEstimated })
        #expect(d.runs[1].jumps == 1 && d.runs[1].bestAir == 0.9)
        #expect(d.runs.map(\.smooth) == [80, 60])
        #expect(d.turns == 16 && d.jumps == 1 && d.smooth == 70)
    }

    @Test func parseWatchText() {
        let s = RideStyle.parse(start: t0, turns: "5 9 14", jumps: "120:0.6 300:1.2", smooth: "30:82 60:77")
        #expect(s?.turns.count == 3)
        #expect(s?.jumps.last?.seconds == 1.2)
        #expect(s?.smooth.first?.score == 82)
        #expect(RideStyle.parse(start: t0, turns: nil, jumps: "", smooth: "bad") == nil)
    }

    @Test func gpsTurnsFromZigZag() {
        // Zig-zag down a slope: heading swings ±40° every 3 fixes, about 10 m apart.
        var pts: [SportTrack.Point] = []
        var lat = 46.0, lon = 9.0
        for i in 0..<60 {
            let left = (i / 3) % 2 == 0
            lat -= 0.00007
            lon += left ? 0.00008 : -0.00008
            pts.append(.init(lat: lat, lon: lon, alt: 500 - Double(i) * 3, speed: 8, time: t0.addingTimeInterval(Double(i) * 2)))
        }
        let t = SportTrack(points: pts)
        let n = t.estimatedTurns(SportTrack.Run(from: 0, to: 59, drop: 177, topKmh: 30))
        #expect((15...21).contains(n))
    }

    @Test func seasonTotalsRecordsAndChallenges() {
        let cal = Calendar(identifier: .gregorian)
        func summary(_ y: Int, _ m: Int, _ d: Int, vertical: Double, top: Double) -> SkiDaySummary {
            var s = SkiDaySummary(id: UUID(), date: cal.date(from: DateComponents(year: y, month: m, day: d))!,
                                  day: SkiDay(track: day(cycles: 2)), track: day(cycles: 2), pistes: ["Red 3"])
            s.vertical = vertical
            s.topKmh = top
            return s
        }
        let old = summary(2026, 3, 1, vertical: 9000, top: 90)
        let a = summary(2026, 12, 5, vertical: 4000, top: 60)
        let b = summary(2027, 1, 10, vertical: 6000, top: 70)
        let season = SkiSeason(all: [old, a, b], around: b.date, calendar: cal)
        #expect(season.days.count == 2)
        #expect(season.vertical == 10_000)
        #expect(season.records(for: b).contains("Top speed"))
        #expect(season.records(for: b).contains("Biggest day"))
        #expect(season.records(for: a).isEmpty)
        #expect(season.challenges.first { $0.id == "vertical" }?.progress == 0.2)
        #expect(season.pistes == ["Red 3"])
        #expect(b.line.count <= 240)
    }
}
