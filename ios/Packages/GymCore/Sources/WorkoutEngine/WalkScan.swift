import Foundation

// Walk & film gym scan (#1171, design A + B): the member walks the gym filming; every few metres a frame goes to
// the scan AI, which says what it sees (and how many). Each sighting lands a couple of metres in front of the camera
// on the floor plane; repeat sightings of the same machine merge. At the end the machines are spread on the plan
// and every equipment category gets its zone block around its machines. On LiDAR iPhones the room scan gives the
// real walls and entrance; elsewhere the walk's start counts as the entrance.

extension GymLayout {
    /// One machine on the plan (#1171).
    public struct Machine: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var item: Equipment
        /// Unit square, same as zone blocks.
        public var at: Point

        public init(id: String = UUID().uuidString.lowercased(), item: Equipment, at: Point) {
            self.id = id
            self.item = item
            self.at = at
        }
    }
}

/// Sightings collected while walking; positions in metres on the floor plane (ARKit world x / z).
public struct WalkScan: Hashable, Sendable {
    public struct Spot: Hashable, Sendable {
        public var item: Equipment
        public var x: Double
        public var z: Double
        /// Times seen (weights the merged position).
        public var seen: Int
    }

    /// Room walls from a LiDAR scan (metres, same frame as the spots).
    public struct Room: Hashable, Sendable {
        public var minX: Double
        public var maxX: Double
        public var minZ: Double
        public var maxZ: Double
        /// Entrance in metres, if the scan found a door or opening.
        public var door: (x: Double, z: Double)?

        public init(minX: Double, maxX: Double, minZ: Double, maxZ: Double, door: (x: Double, z: Double)? = nil) {
            self.minX = minX
            self.maxX = maxX
            self.minZ = minZ
            self.maxZ = maxZ
            self.door = door
        }

        public static func == (a: Room, b: Room) -> Bool {
            a.minX == b.minX && a.maxX == b.maxX && a.minZ == b.minZ && a.maxZ == b.maxZ && a.door?.x == b.door?.x && a.door?.z == b.door?.z
        }

        public func hash(into h: inout Hasher) {
            h.combine(minX); h.combine(maxX); h.combine(minZ); h.combine(maxZ)
        }
    }

    /// How far in front of the camera a seen machine is put.
    public static let reach = 2.0
    /// Same item closer than this = the same machine seen again.
    public static let mergeRadius = 1.5
    /// Several of one item in a frame stand this far apart, side by side across the view.
    public static let spacing = 1.2
    /// Most of one item placed per frame (a row of 12 treadmills still reads as a row).
    public static let maxPerFrame = 8

    public private(set) var spots: [Spot] = []
    /// Where the walk started (taken as the entrance without a room scan).
    public private(set) var start: (x: Double, z: Double)?

    public init() {}

    public static func == (a: WalkScan, b: WalkScan) -> Bool { a.spots == b.spots }
    public func hash(into h: inout Hasher) { h.combine(spots) }

    /// Machines found so far (portable kit like mats and bands has no spot).
    public var count: Int { spots.count }

    public struct ZoneCount: Hashable, Sendable {
        public var zone: GymZone
        public var items: [Equipment]
        public var count: Int
    }

    /// Count per equipment category, for the live tiles.
    public var byZone: [ZoneCount] {
        GymZone.allCases.compactMap { z in
            let s = spots.filter { $0.item.zone == z }
            guard !s.isEmpty else { return nil }
            var items: [Equipment] = []
            for e in s.map(\.item) where !items.contains(e) { items.append(e) }
            return ZoneCount(zone: z, items: items, count: s.count)
        }
    }

    /// Marks where the walk began.
    public mutating func begin(x: Double, z: Double) {
        if start == nil { start = (x, z) }
    }

    /// A frame's findings. `x`/`z` camera position, `heading` its horizontal direction (radians, atan2(dz, dx)).
    public mutating func add(_ found: [(item: Equipment, count: Int)], x: Double, z: Double, heading: Double) {
        begin(x: x, z: z)
        let fx = cos(heading), fz = sin(heading)
        // Across the view, to the right.
        let rx = -fz, rz = fx
        let cx = x + fx * Self.reach, cz = z + fz * Self.reach
        for (item, n) in found where !GymLayout.portable.contains(item) {
            let k = max(1, min(n, Self.maxPerFrame))
            var used: Set<Int> = []
            for i in 0..<k {
                let off = (Double(i) - Double(k - 1) / 2) * Self.spacing
                let px = cx + rx * off, pz = cz + rz * off
                let near = spots.indices
                    .filter { spots[$0].item == item && !used.contains($0) }
                    .map { ($0, Self.dist(spots[$0].x, spots[$0].z, px, pz)) }
                    .filter { $0.1 <= Self.mergeRadius }
                    .min { $0.1 < $1.1 }
                if let (j, _) = near {
                    let s = spots[j], w = Double(s.seen)
                    spots[j].x = (s.x * w + px) / (w + 1)
                    spots[j].z = (s.z * w + pz) / (w + 1)
                    spots[j].seen += 1
                    used.insert(j)
                } else {
                    spots.append(Spot(item: item, x: px, z: pz, seen: 1))
                    used.insert(spots.count - 1)
                }
            }
        }
    }

    public static func dist(_ ax: Double, _ az: Double, _ bx: Double, _ bz: Double) -> Double {
        ((ax - bx) * (ax - bx) + (az - bz) * (az - bz)).squareRoot()
    }

    /// Floor area the plan covers: the scanned room, else the walk's extent with a margin (at least 6 × 6 m).
    func bounds(_ room: Room?) -> Room {
        if let room, room.maxX - room.minX > 1, room.maxZ - room.minZ > 1 { return room }
        var xs = spots.map(\.x), zs = spots.map(\.z)
        if let start { xs.append(start.x); zs.append(start.z) }
        guard let a = xs.min(), let b = xs.max(), let c = zs.min(), let d = zs.max() else {
            return Room(minX: -3, maxX: 3, minZ: -3, maxZ: 3)
        }
        let margin = 1.5, least = 6.0
        let padX = max(margin, (least - (b - a)) / 2), padZ = max(margin, (least - (d - c)) / 2)
        return Room(minX: a - padX, maxX: b + padX, minZ: c - padZ, maxZ: d + padZ)
    }

    /// The plan: machines spread on it, one zone block per equipment category around its machines (blocks never
    /// overlap), the entrance and the real size. Kit already in `base` keeps its zone when the walk didn't see it.
    public func layout(room: Room? = nil, base: GymLayout? = nil) -> GymLayout {
        let b = bounds(room)
        let w = b.maxX - b.minX, d = b.maxZ - b.minZ
        let unit = { (x: Double, z: Double) in
            GymLayout.Point(x: min(max((x - b.minX) / w, 0), 1), y: min(max((z - b.minZ) / d, 0), 1))
        }
        let machines = spots.map { GymLayout.Machine(item: $0.item, at: unit($0.x, $0.z)) }
        let doorM = room?.door ?? start
        let door = doorM.map { unit($0.x, $0.z).snappedToWall }

        let starter = GymLayout.starter
        var zones: [GymLayout.Zone] = []
        for (i, z) in GymZone.allCases.enumerated() {
            let ms = machines.filter { $0.item.zone == z }
            guard !ms.isEmpty else { continue }
            let pad = 0.05, least = 0.12
            var x0 = ms.map(\.at.x).min()! - pad, x1 = ms.map(\.at.x).max()! + pad
            var y0 = ms.map(\.at.y).min()! - pad, y1 = ms.map(\.at.y).max()! + pad
            if x1 - x0 < least { let m = (x0 + x1) / 2; x0 = m - least / 2; x1 = m + least / 2 }
            if y1 - y0 < least { let m = (y0 + y1) / 2; y0 = m - least / 2; y1 = m + least / 2 }
            let rw = min(x1 - x0, 1), rh = min(y1 - y0, 1)
            let rect = GymLayout.Rect(x: min(max(x0, 0), 1 - rw), y: min(max(y0, 0), 1 - rh), w: rw, h: rh)
            var items: [Equipment] = []
            for e in ms.map(\.item) where !items.contains(e) { items.append(e) }
            let id = z.rawValue
            let name = base?.zone(id: id)?.name ?? starter.zone(id: id)?.name ?? z.label
            zones.append(GymLayout.Zone(id: id, name: name, color: base?.zone(id: id)?.color ?? i, items: items, rect: rect))
        }
        // Kit the member had placed but the walk didn't see stays in the zone of its category (else its old zone).
        let seen = Set(machines.map(\.item))
        for old in base?.zones ?? [] {
            for e in old.items where !seen.contains(e) && !zones.contains(where: { $0.items.contains(e) }) {
                if let j = zones.firstIndex(where: { $0.id == e.zone.rawValue }) {
                    zones[j].items.append(e)
                } else if let j = zones.firstIndex(where: { $0.id == old.id }) {
                    zones[j].items.append(e)
                } else {
                    zones.append(GymLayout.Zone(id: old.id, name: old.name, color: old.color, items: [e]))
                }
            }
        }
        if zones.isEmpty { zones = (base ?? starter).zones }

        var out = GymLayout(zones: zones, door: door, sizeM: GymLayout.Point(x: w, y: d), machines: machines.isEmpty ? nil : machines)
        // Bigger blocks first claim their place; the rest move aside.
        for z in out.zones.sorted(by: { ($0.rect?.w ?? 0) * ($0.rect?.h ?? 0) < ($1.rect?.w ?? 0) * ($1.rect?.h ?? 0) }) where z.rect != nil {
            out.settle(z.id)
        }
        return out
    }
}

extension GymLayout.Point {
    /// Snapped onto the nearest outer wall, away from the corners.
    public var snappedToWall: GymLayout.Point {
        let c = { (v: Double) in min(max(v, 0.08), 0.92) }
        let d: [(Int, Double)] = [(0, y), (1, 1 - y), (2, x), (3, 1 - x)]
        switch d.min(by: { $0.1 < $1.1 })!.0 {
        case 0: return .init(x: c(x), y: 0)
        case 1: return .init(x: c(x), y: 1)
        case 2: return .init(x: 0, y: c(y))
        default: return .init(x: 1, y: c(y))
        }
    }
}
