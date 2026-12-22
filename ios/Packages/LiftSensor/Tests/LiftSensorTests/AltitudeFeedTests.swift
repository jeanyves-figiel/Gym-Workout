import Foundation
import Testing
@testable import LiftSensor

/// How the Watch feeds lift vs run (#1140): barometer readings arriving late, in batches or sparse, GPS altitude with a
/// drifting error standing in, all in arrival order. Same simulated day as `SlopeDetectorTests` (3 laps, 438 m runs).
struct AltitudeFeedTests {
    /// - batch: barometer readings handed out every `batch` s (1 = live).
    /// - every: one reading kept every `every` s.
    /// - gpsEvery / gpsNoise: a fix every n s, error drifting up to about ± gpsNoise metres.
    private func day(batch: Int, every: Int, gpsEvery: Int, gpsNoise: Double, seed: UInt64 = 1,
                     laps: Int = 3) -> AltitudeFeed {
        var day = SlopeDetectorTests.Day(seed: seed, noiseMetres: 0.4)
        for _ in 0..<laps { day.lap() }
        var noise = SlopeDetectorTests.Noise(state: seed &+ 99)
        let feed = AltitudeFeed(downhill: true)
        feed.barometerOn(at: day.samples[0].0, allowed: true)
        let base = day.samples[0].1
        var queued: [(Date, Double)] = []
        var gpsError = 0.0
        for (i, (t, alt, kmh)) in day.samples.enumerated() {
            feed.detector.speed(kmh)
            if i % every == 0 { queued.append((t, alt - base)) }
            if batch <= 1 || i % batch == 0 {
                for (bt, rel) in queued { feed.barometer(rel, at: bt) }
                queued = []
            }
            gpsError = gpsError * 0.9 + noise.next() * gpsNoise * 0.45
            if i % gpsEvery == 0 { feed.gps(alt + 37 + gpsError, at: t) }
        }
        return feed
    }

    /// Every delivery pattern counts the 3 runs and 3 lifts: never stuck, never an extra run from mixing GPS and
    /// barometer levels.
    @Test(arguments: [1, 10, 30, 60, 120]) func batchedReadingsCountEveryRun(batch: Int) {
        for every in [1, 5, 15] {
            for gpsEvery in [2, 4] {
                for gpsNoise in [3.0, 8.0] {
                    for seed in [1, 2, 3] as [UInt64] {
                        let f = day(batch: batch, every: every, gpsEvery: gpsEvery, gpsNoise: gpsNoise, seed: seed)
                        let at = "batch \(batch) every \(every) gps \(gpsEvery) noise \(gpsNoise) seed \(seed)"
                        #expect(f.detector.runs == 3, "\(at)")
                        #expect(f.detector.lifts.count == 3, "\(at)")
                    }
                }
            }
        }
    }

    /// Barometer readings never come (wrist down from the start, #1179): GPS counts runs and vertical.
    @Test func noReadingsGPSCounts() {
        var d = SlopeDetectorTests.Day(seed: 2, noiseMetres: 0.4)
        for _ in 0..<3 { d.lap() }
        let feed = AltitudeFeed(downhill: true)
        feed.barometerOn(at: d.samples[0].0, allowed: true)
        for (i, (t, alt, kmh)) in d.samples.enumerated() where i % 2 == 0 {
            feed.detector.speed(kmh)
            feed.gps(alt + 12, at: t)
        }
        #expect(feed.detector.runs == 3)
        #expect(feed.down > 1200)
    }

    /// A late reading older than the GPS stand-in is left out; the next fresh one carries on from the GPS level.
    @Test func lateReadingDoesNotJump() {
        let feed = AltitudeFeed(downhill: true)
        let t0 = Date(timeIntervalSince1970: 0)
        feed.barometerOn(at: t0, allowed: true)
        feed.barometer(0, at: t0)
        feed.gps(1000, at: t0.addingTimeInterval(1))           // fresh: GPS is 1000 when the barometer says 0
        // Barometer quiet: GPS stands in after 25 s, reading 30 m high.
        for s in 8...40 { feed.gps(1000 + 30, at: t0.addingTimeInterval(Double(s))) }
        #expect(feed.barometer(0, at: t0.addingTimeInterval(20)).isEmpty)  // late: left out
        // Fresh again, true level 0: the trend goes on from 30, flat.
        for s in 41...80 { feed.barometer(0, at: t0.addingTimeInterval(Double(s))) }
        #expect(abs(feed.detector.verticalSpeed ?? 1) < 0.05)
        #expect(feed.detector.phase != .lift)
    }

    @Test func noBarometerCountsFromGPS() {
        let feed = AltitudeFeed(downhill: false)
        feed.noBarometer()
        let t0 = Date(timeIntervalSince1970: 0)
        for (i, alt) in [1000.0, 1002, 1005, 1010, 1004].enumerated() { feed.gps(alt, at: t0.addingTimeInterval(Double(i))) }
        #expect(feed.up == 10)
        #expect(feed.down == 6)
    }

    /// Pause / resume: the barometer restarts at 0, the level carries on.
    @Test func resumeCarriesTheLevel() {
        let feed = AltitudeFeed(downhill: false)
        let t0 = Date(timeIntervalSince1970: 0)
        feed.barometerOn(at: t0, allowed: true)
        feed.barometer(0, at: t0)
        feed.barometer(-50, at: t0.addingTimeInterval(60))
        feed.barometerOff()
        feed.barometerOn(at: t0.addingTimeInterval(600), allowed: true)
        feed.barometer(0, at: t0.addingTimeInterval(601))
        feed.barometer(-20, at: t0.addingTimeInterval(660))
        #expect(feed.down == 70)
        #expect(feed.up == 0)
    }
}
