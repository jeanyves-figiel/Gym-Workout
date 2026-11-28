import Foundation

// Ski / snowboard riding style (#1146): turns, jumps with airtime and smoothness from the Watch's device motion while
// riding. Pure maths, tested with `swift test`; the Watch feeds it batched device motion (downsampled to ~50 Hz) and
// says when a run is on (not on a lift, not stopped).
//
// - Turn: the wrist's rotation about gravity (yaw rate) swings one way then the other. Smoothed over ~0.4 s, a turn is
//   counted each time it crosses zero after peaking over `turnRate` rad/s on the other side.
// - Jump: total acceleration (gravity + user) under `freeFall` g held at least `minAir` s (free fall), ended by the
//   landing. Airtime capped at 3 s so a dropped Watch doesn't count as a cliff.
// - Smoothness: per 30 s of riding, 0–100 from how jerky the user acceleration is (100 = buttery).

public final class RideStyleDetector {
    public struct Jump: Equatable, Sendable {
        public var start: Date
        public var seconds: Double
        public init(start: Date, seconds: Double) {
            self.start = start
            self.seconds = seconds
        }
    }

    public private(set) var turns: [Date] = []
    public private(set) var jumps: [Jump] = []
    /// Smoothness score at the end of each 30 s of riding.
    public private(set) var smooth: [(at: Date, score: Int)] = []

    public var turnRate = 0.9
    public var freeFall = 0.35
    public var minAir = 0.25
    public static let bucket: TimeInterval = 30

    private var yaw = 0.0
    private var armed: Int = 0
    private var last: Date?
    private var airStart: Date?
    private var jerkSum = 0.0
    private var jerkN = 0
    private var bucketStart: Date?
    private var prevAcc: Vec3?

    public init() {}

    /// One device-motion reading. `riding`: on a run (the slope detector's ride phase).
    public func add(userAcceleration a: Vec3, gravity g: Vec3, rotation r: Vec3, at t: Date, riding: Bool) {
        defer { last = t }
        guard riding else {
            airStart = nil
            armed = 0
            yaw = 0
            prevAcc = nil
            return
        }
        let dt = last.map { min(0.2, max(0.001, t.timeIntervalSince($0))) } ?? 0.02

        // Yaw rate about gravity, low-passed (~0.4 s).
        let raw = r.dot(g.unit)
        let k = min(1, dt / 0.4)
        yaw += (raw - yaw) * k
        if yaw > turnRate { if armed == -1 { turns.append(t) }; armed = 1 }
        if yaw < -turnRate { if armed == 1 { turns.append(t) }; armed = -1 }

        // Free fall: total acceleration near zero.
        let total = Vec3(a.x + g.x, a.y + g.y, a.z + g.z).length
        if total < freeFall {
            if airStart == nil { airStart = t }
        } else if let s = airStart {
            let air = t.timeIntervalSince(s)
            if air >= minAir && air <= 3 { jumps.append(Jump(start: s, seconds: (air * 10).rounded() / 10)) }
            airStart = nil
        }

        // Jerk of user acceleration.
        if let p = prevAcc { jerkSum += (a - p).length / dt; jerkN += 1 }
        prevAcc = a
        if bucketStart == nil { bucketStart = t }
        if let b = bucketStart, t.timeIntervalSince(b) >= Self.bucket {
            if jerkN > 0 { smooth.append((t, Self.score(jerk: jerkSum / Double(jerkN)))) }
            jerkSum = 0
            jerkN = 0
            bucketStart = t
        }
    }

    /// Mean jerk (g/s) → 0–100. Carving on groomed snow sits near 5 g/s; chatter and bumps 20+.
    public static func score(jerk: Double) -> Int { max(0, min(100, Int((100 * exp(-jerk / 18)).rounded()))) }

    // MARK: - Saved to Health as workout metadata, seconds from the workout start

    /// "12 15 31 …" turn times.
    public func turnsText(from start: Date) -> String {
        turns.map { String(Int(max(0, $0.timeIntervalSince(start)).rounded())) }.joined(separator: " ")
    }

    /// "120:0.6 900:1.2 …" jump time:airtime.
    public func jumpsText(from start: Date) -> String {
        jumps.map { "\(Int(max(0, $0.start.timeIntervalSince(start)).rounded())):\($0.seconds)" }.joined(separator: " ")
    }

    /// "30:82 60:77 …" time:score.
    public func smoothText(from start: Date) -> String {
        smooth.map { "\(Int(max(0, $0.at.timeIntervalSince(start)).rounded())):\($0.score)" }.joined(separator: " ")
    }

    #if DEBUG
    public func demo(turns: [Date], jumps: [Jump], smooth: [(Date, Int)]) {
        self.turns = turns
        self.jumps = jumps
        self.smooth = smooth.map { (at: $0.0, score: $0.1) }
    }
    #endif
}
