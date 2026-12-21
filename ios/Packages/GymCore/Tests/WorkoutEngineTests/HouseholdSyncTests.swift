import Foundation
import Testing
@testable import WorkoutEngine

/// Fuel with a partner (#1176): whose plan wins, and what waits while offline.
@Suite struct HouseholdSyncTests {
    @Test func inviterStartsWithTheirPlan() {
        var me = HouseholdSync()
        #expect(me.read(household: "h", rev: 0, hasPlan: false, byMe: false, mine: true) == .push)
        me.rev = 1
        me.planDirty = false
        var partner = HouseholdSync()
        #expect(partner.read(household: "h", rev: 1, hasPlan: true, byMe: false, mine: false) == .apply)
        #expect(me.read(household: "h", rev: 1, hasPlan: true, byMe: true, mine: true) == .none)
    }

    @Test func partnerNeverStartsThePlan() {
        var s = HouseholdSync()
        #expect(s.read(household: "h", rev: 0, hasPlan: false, byMe: false, mine: false) == .none)
        #expect(!s.planDirty)
    }

    @Test func offlineEditIsSentLater() throws {
        var s = HouseholdSync(household: "h")
        s.rev = 4
        s.planDirty = true
        s = try JSONDecoder().decode(HouseholdSync.self, from: JSONEncoder().encode(s))
        var stale = s
        #expect(s.read(household: "h", rev: 4, hasPlan: true, byMe: false, mine: false) == .push)
        // The partner wrote in between: theirs wins.
        #expect(stale.read(household: "h", rev: 5, hasPlan: true, byMe: false, mine: false) == .apply)
        #expect(!stale.planDirty && stale.rev == 5)
        // My own write whose answer got lost: mine is sent again on top.
        #expect(s.read(household: "h", rev: 5, hasPlan: true, byMe: true, mine: false) == .push)
        // An older answer arriving late changes nothing.
        #expect(s.read(household: "h", rev: 4, hasPlan: true, byMe: false, mine: false) == .none)
    }

    @Test func ticksWaitForTheServer() {
        var s = HouseholdSync(household: "h")
        s.tick(["rice"], off: ["milk"])
        #expect(s.bought(["milk", "egg"]) == ["rice", "egg"])
        let batch = s.ticks
        s.tick([], off: ["rice"])
        s.sent(batch)
        #expect(s.ticks == ["rice": false])
    }
}
