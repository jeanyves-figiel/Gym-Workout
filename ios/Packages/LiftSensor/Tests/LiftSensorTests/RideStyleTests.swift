import Foundation
import Testing
@testable import LiftSensor

/// Riding style (#1146): turns from yaw swings, jumps from free fall, smoothness per 30 s, only while riding.
struct RideStyleTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let down = Vec3(0, 0, -1)

    /// `seconds` at 50 Hz with yaw rate `yaw(t)` and total acceleration magnitude `g(t)` (along gravity).
    func feed(_ d: RideStyleDetector, from: Double, seconds: Double, riding: Bool = true,
              yaw: (Double) -> Double = { _ in 0 }, g: (Double) -> Double = { _ in 1 }, shake: Double = 0) {
        var i = 0
        while Double(i) / 50 < seconds {
            let s = from + Double(i) / 50
            // User acceleration = total − gravity, all along the gravity axis; shake alternates sign each sample.
            let user = (g(s) - 1) + (i % 2 == 0 ? shake : -shake)
            d.add(userAcceleration: Vec3(0, 0, -user), gravity: down, rotation: Vec3(0, 0, -yaw(s)),
                  at: t0.addingTimeInterval(s), riding: riding)
            i += 1
        }
    }

    @Test func countsTurnsFromYawSwings() {
        let d = RideStyleDetector()
        // 2 s per turn: a sine with period 4 s → 2 zero crossings per period, 20 s → about 10 turns.
        feed(d, from: 0, seconds: 20, yaw: { 2 * sin($0 * .pi / 2) })
        #expect((8...11).contains(d.turns.count))
    }

    @Test func gentleWobbleIsNoTurn() {
        let d = RideStyleDetector()
        feed(d, from: 0, seconds: 20, yaw: { 0.4 * sin($0 * .pi / 2) })
        #expect(d.turns.isEmpty)
    }

    @Test func jumpWithAirtime() {
        let d = RideStyleDetector()
        feed(d, from: 0, seconds: 5, g: { ($0 >= 2 && $0 < 2.8) ? 0.1 : 1 })
        #expect(d.jumps.count == 1)
        #expect(abs((d.jumps.first?.seconds ?? 0) - 0.8) < 0.11)
    }

    @Test func shortDipIsNoJump() {
        let d = RideStyleDetector()
        feed(d, from: 0, seconds: 5, g: { ($0 >= 2 && $0 < 2.1) ? 0.1 : 1 })
        #expect(d.jumps.isEmpty)
    }

    @Test func nothingCountedOnLift() {
        let d = RideStyleDetector()
        feed(d, from: 0, seconds: 20, riding: false, yaw: { 2 * sin($0 * .pi / 2) }, g: { ($0 >= 2 && $0 < 2.8) ? 0.1 : 1 })
        #expect(d.turns.isEmpty)
        #expect(d.jumps.isEmpty)
        #expect(d.smooth.isEmpty)
    }

    @Test func smootherWhenLessJerky() {
        let calm = RideStyleDetector(), rough = RideStyleDetector()
        feed(calm, from: 0, seconds: 61, shake: 0.002)
        feed(rough, from: 0, seconds: 61, shake: 0.05)
        #expect(calm.smooth.count == 2)
        #expect(calm.smooth[0].score > rough.smooth[0].score)
    }

    @Test func savedText() {
        let d = RideStyleDetector()
        feed(d, from: 0, seconds: 5, g: { ($0 >= 2 && $0 < 2.6) ? 0.1 : 1 })
        #expect(d.jumpsText(from: t0).hasPrefix("2:0."))
    }
}
