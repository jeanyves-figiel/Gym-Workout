import Foundation
import Testing
@testable import WorkoutEngine

@Suite struct WalkScanTests {
    @Test func sameMachineSeenTwiceMerges() {
        var w = WalkScan()
        w.add([(.legPress, 1)], x: 0, z: 0, heading: 0)
        w.add([(.legPress, 1)], x: 0.5, z: 0.3, heading: 0)
        #expect(w.count == 1)
        #expect(w.spots[0].seen == 2)
    }

    @Test func farApartIsTwoMachines() {
        var w = WalkScan()
        w.add([(.legPress, 1)], x: 0, z: 0, heading: 0)
        w.add([(.legPress, 1)], x: 6, z: 0, heading: 0)
        #expect(w.count == 2)
    }

    @Test func rowOfTreadmillsSpreadsAcross() {
        var w = WalkScan()
        w.add([(.treadmill, 4)], x: 0, z: 0, heading: 0)
        #expect(w.count == 4)
        // Facing +x: the row runs along z, all at reach in front.
        for s in w.spots { #expect(abs(s.x - WalkScan.reach) < 0.001) }
        #expect(Set(w.spots.map { ($0.z * 10).rounded() }).count == 4)
        // Same row filmed again: no new machines.
        w.add([(.treadmill, 4)], x: 0.2, z: 0, heading: 0)
        #expect(w.count == 4)
    }

    @Test func portableKitHasNoSpot() {
        var w = WalkScan()
        w.add([(.mat, 3), (.bands, 1)], x: 0, z: 0, heading: 0)
        #expect(w.count == 0)
    }

    @Test func layoutZonesPerCategoryWithoutOverlap() {
        var w = WalkScan()
        w.add([(.legPress, 1), (.chestPress, 1)], x: 0, z: 0, heading: 0)
        w.add([(.treadmill, 3)], x: 0, z: 8, heading: 0)
        w.add([(.rack, 1), (.bench, 2)], x: 8, z: 4, heading: .pi / 2)
        let l = w.layout()
        #expect(Set(l.zones.map(\.id)) == ["machines", "cardio", "freeWeights"])
        #expect(l.machines?.count == 2 + 3 + 3)
        for m in l.machines ?? [] {
            #expect((0...1).contains(m.at.x) && (0...1).contains(m.at.y))
        }
        let rects = l.zones.compactMap(\.rect)
        #expect(rects.count == 3)
        for i in rects.indices { for j in rects.indices where i < j { #expect(!rects[i].overlaps(rects[j])) } }
        #expect(l.zone(of: .treadmill)?.id == "cardio")
        #expect(l.zone(of: .legPress)?.id == "machines")
        // Start of the walk = entrance, on a wall.
        let d = l.door!
        #expect(d.x == 0 || d.x == 1 || d.y == 0 || d.y == 1)
        #expect(l.sizeM != nil)
    }

    @Test func roomScanSetsSizeAndDoor() {
        var w = WalkScan()
        w.add([(.rower, 1)], x: 2, z: 2, heading: 0)
        let room = WalkScan.Room(minX: -5, maxX: 15, minZ: -5, maxZ: 7, door: (x: 5, z: 7))
        let l = w.layout(room: room)
        #expect(l.sizeM == GymLayout.Point(x: 20, y: 12))
        #expect(l.door?.y == 1)
        #expect(abs((l.door?.x ?? 0) - 0.5) < 0.001)
        let m = l.machines![0].at
        #expect(abs(m.x - 0.45) < 0.001 && abs(m.y - 7.0 / 12) < 0.001)
    }

    @Test func unseenKitKeepsAZone() {
        var w = WalkScan()
        w.add([(.legPress, 1)], x: 0, z: 0, heading: 0)
        let l = w.layout(base: .starter)
        #expect(l.zone(of: .kettlebells) != nil)
        #expect(l.zone(of: .dumbbells) != nil)
        #expect(l.zone(of: .legPress)?.rect != nil)
    }

    @Test func layoutRoundTripsWithMachines() throws {
        var w = WalkScan()
        w.add([(.cable, 1)], x: 0, z: 0, heading: 0)
        let l = w.layout()
        let back = try JSONDecoder().decode(GymLayout.self, from: JSONEncoder().encode(l))
        #expect(back == l)
        // Older layouts without machines still decode.
        let old = try JSONDecoder().decode(GymLayout.self, from: Data(#"{"zones":[{"id":"a","name":"A","color":0,"items":[]}]}"#.utf8))
        #expect(old.machines == nil)
    }
}
