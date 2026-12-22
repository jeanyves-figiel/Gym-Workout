import Foundation

// Altitude for ski / snowboard lift vs run and for metres up / down (#1129, #1140, #1179). The barometer gives ~1 m
// readings, GPS altitude wobbles 10–20 m. With the wrist down (or the phone in hand) the Watch hands barometer readings
// out late, in batches or every 10–20 s: GPS altitude then stands in on the barometer's curve. This type decides which
// one feeds `SlopeDetector`, in the order readings arrive, so the Watch's feeding is tested with `swift test`.
//
// TF 114 (#1140, "stuck on run 1"): readings were dated when they arrived and GPS never stood in, so a batch looked
// like a vertical line and the trend never formed. Now readings carry their own time, GPS stands in when they stop,
// and when they come back the curve carries on from the GPS level (no jump, so no false lift).

public final class AltitudeFeed {
    /// Lift vs run, fed only for downhill sports.
    public let detector = SlopeDetector()
    public let downhill: Bool
    /// Metres up and down, in 3 m steps.
    public private(set) var up = 0.0
    public private(set) var down = 0.0
    /// The Watch has a barometer (Motion access may still be refused).
    public private(set) var hasBarometer = false

    /// When the barometer was switched on; without a reading 15 s later GPS counts.
    private var baroFrom: Date?
    private var baroLast: Double?
    /// Time the last reading was taken.
    private var baroAt: Date?
    /// Keeps the barometer's level continuous across pause / resume (each start counts from 0).
    private var baroOffset = 0.0
    /// Barometer level minus GPS altitude while both come, so a GPS stand-in continues the same curve.
    private var gpsToBaro: Double?
    /// Level while GPS stands in for a barometer that gave nothing yet.
    private var gpsLevel: Double?
    /// Last level counted for up / down.
    private var levelRef: Double?
    /// No barometer: last GPS altitude counted for up / down.
    private var altRef: Double?
    /// GPS stands in for a quiet barometer: the trend's last level and time.
    private var standIn: (level: Double, at: Date)?
    /// Added to the barometer's level for the trend, so it carries on from a stand-in without a jump.
    private var shift = 0.0

    /// Seconds without a barometer reading before GPS stands in. Sparse readings beat GPS's 10–20 m wobble.
    public static let standInAfter: TimeInterval = 25

    public init(downhill: Bool) {
        self.downhill = downhill
    }

    /// Barometer switched on (start / resume). `allowed` false: Motion access refused, GPS counts from the first fix.
    public func barometerOn(at t: Date, allowed: Bool) {
        hasBarometer = true
        baroFrom = allowed ? t : .distantPast
    }

    /// No barometer on this Watch: GPS altitude does everything.
    public func noBarometer() {
        hasBarometer = false
    }

    /// The barometer stopped with an error: GPS altitude takes over from the last level.
    public func barometerFailed() {
        baroOffset += baroLast ?? 0
        baroLast = nil
        gpsToBaro = nil
        baroFrom = .distantPast
    }

    /// Pause: the next start counts from 0 again, continue from the last level.
    public func barometerOff() {
        guard hasBarometer else { return }
        baroOffset = gpsLevel ?? baroOffset + (baroLast ?? 0)
        baroLast = nil
        gpsLevel = nil
        gpsToBaro = nil
    }

    /// One barometer reading (relative altitude, metres) taken at `t`.
    @discardableResult
    public func barometer(_ rel: Double, at t: Date) -> [SlopeDetector.Event] {
        // GPS stood in from the start: go on from its level.
        if let level = gpsLevel {
            baroOffset = level - rel
            gpsLevel = nil
        }
        baroLast = rel
        baroAt = t
        let level = rel + baroOffset
        climbed(to: level)
        guard downhill else { return [] }
        if let s = standIn {
            // Taken before what GPS already gave: the trend has moved on.
            guard t > s.at else { return [] }
            shift = s.level - level
            standIn = nil
        }
        return detector.add(level + shift, at: t)
    }

    /// One GPS fix's altitude, metres above sea level, taken at `t`.
    @discardableResult
    public func gps(_ alt: Double, at t: Date) -> [SlopeDetector.Event] {
        guard hasBarometer else {
            if let ref = altRef {
                let d = alt - ref
                if abs(d) >= 3 {
                    if d > 0 { up += d } else { down -= d }
                    altRef = alt
                }
            } else {
                altRef = alt
            }
            return downhill ? detector.add(alt, at: t) : []
        }
        guard let last = baroLast else {
            // No reading at all 15 s in (#1179): GPS altitude counts, starting from the level reached so far.
            guard let from = baroFrom, t.timeIntervalSince(from) > 15 else { return [] }
            let k = gpsToBaro ?? (baroOffset - alt)
            gpsToBaro = k
            gpsLevel = alt + k
            climbed(to: alt + k)
            return downhill ? standingIn(alt + k + shift, at: t) : []
        }
        guard downhill, let at = baroAt else { return [] }
        // Readings fresh: keep the offset to GPS. A reading every 10–20 s is enough for the trend; none for
        // `standInAfter` s: GPS on the barometer's curve feeds it (#1140).
        if t.timeIntervalSince(at) < 5 {
            gpsToBaro = (last + baroOffset) - alt
            return []
        }
        guard t.timeIntervalSince(at) > Self.standInAfter, let k = gpsToBaro else { return [] }
        return standingIn(alt + k + shift, at: t)
    }

    private func standingIn(_ level: Double, at t: Date) -> [SlopeDetector.Event] {
        if let s = standIn, t <= s.at { return [] }
        standIn = (level, t)
        return detector.add(level, at: t)
    }

    private func climbed(to level: Double) {
        guard let ref = levelRef else { levelRef = level; return }
        let d = level - ref
        guard abs(d) >= 3 else { return }
        if d > 0 { up += d } else { down -= d }
        levelRef = level
    }
}
