import APIClient
import MapKit
import SwiftUI
import WorkoutEngine

// Runs & lifts on the resort map (#1132, design C): Apple Maps under the ski day by default; a Pistes toggle adds the
// resort's pistes (by colour) and named lifts from OpenStreetMap, asked once. The request carries the area around the
// day, never the track, and goes through our server so OpenStreetMap never sees the member's address.

extension Sport {
    /// OpenStreetMap layer for this sport's map (#1132, #1133); nil where Apple Maps is enough (road, run) or indoors.
    var trailKind: String? {
        switch self {
        case .ski, .snowboard: "downhill"
        case .crossCountrySki: "nordic"
        case .hike, .trailRun, .mountaineering: "hike"
        case .mountainBike: "mtb"
        default: nil
        }
    }

    /// The switch's word: pistes on a ski day, trails otherwise.
    var trailWord: String { trailKind == "downhill" || trailKind == "nordic" ? "Pistes" : "Trails" }
}

/// Loads and keeps piste maps by area, for the session page and the live page.
@MainActor @Observable
final class PisteMaps {
    static let shared = PisteMaps()

    /// Said yes to downloading piste maps (asked once).
    static let consentKey = "pisteMapOK"

    private(set) var loading = false
    /// Why the last map didn't load, for the alert (#1181).
    private(set) var problem: String?
    private var cache: [String: PisteMap] = [:]

    private static func key(_ b: (s: Double, w: Double, n: Double, e: Double), _ kind: String) -> String {
        // 0.01° steps, so a re-open hits the cache.
        kind + ":" + [b.s, b.w, b.n, b.e].map { String(format: "%.2f", $0) }.joined(separator: ",")
    }

    /// The map around a track: one request for a resort, tile by tile for a long route. Parts that didn't load are left
    /// out and asked again next time.
    func load(_ track: SportTrack, kind: String, api: APIClient) async -> PisteMap? {
        problem = nil
        let boxes = PisteMap.boxes(track)
        guard !boxes.isEmpty else {
            problem = "This route is too long for the map layer."
            return nil
        }
        loading = true
        defer { loading = false }
        var parts: [PisteMap] = []
        for box in boxes {
            let key = Self.key(box, kind)
            if let hit = cache[key] { parts.append(hit); continue }
            guard let data = try? await api.pisteMap(south: box.s, west: box.w, north: box.n, east: box.e, kind: kind),
                  let map = try? PisteMap.decode(data) else { continue }
            cache[key] = map
            parts.append(map)
        }
        if parts.isEmpty { problem = "The map layer couldn't be loaded. Try again later." }
        return PisteMap.merged(parts)
    }
}

extension PisteMap.Line {
    var mapCoordinates: [CLLocationCoordinate2D] { coordinates.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }

    var tint: Color {
        switch colour {
        case .blue: Color(hex: 0x2F6BFF)
        case .red: Color(hex: 0xE5142B)
        case .black: Color(hex: 0x111111)
        case .orange: Color(hex: 0xFF8A00)
        case .yellow: Color(hex: 0xF2C200)
        case .green: Color(hex: 0x1FAA59)
        case .unknown: Color(hex: 0x8E9BB0)
        }
    }

    var middle: CLLocationCoordinate2D? {
        let c = mapCoordinates
        return c.isEmpty ? nil : c[c.count / 2]
    }
}

/// One map shape per piste, made once: a live map redraws every few seconds and a resort has hundreds (#1179).
@MainActor
enum PisteShapes {
    private static var made: [PisteMap.Line: MKPolyline] = [:]

    static func line(_ l: PisteMap.Line) -> MKPolyline {
        if let hit = made[l] { return hit }
        if made.count > 4000 { made = [:] }
        let c = l.mapCoordinates
        let shape = MKPolyline(coordinates: c, count: c.count)
        made[l] = shape
        return shape
    }
}

/// Pistes and lifts drawn under the day's track (inside a `Map`).
struct PisteLayer: MapContent {
    let map: PisteMap

    var body: some MapContent {
        ForEach(Array(map.pistes.enumerated()), id: \.offset) { _, p in
            MapPolyline(PisteShapes.line(p))
                .stroke(p.tint.opacity(0.75), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round,
                                                                 dash: p.colour == .orange || (p.difficulty?.hasPrefix("T") == true && p.difficulty != "T1") ? [4, 3] : []))
        }
        ForEach(Array(map.lifts.enumerated()), id: \.offset) { _, l in
            MapPolyline(PisteShapes.line(l)).stroke(Color(hex: 0x333A48), lineWidth: 2)
            if l.name != nil, let mid = l.middle {
                Annotation("", coordinate: mid) {
                    Text(l.label).font(Theme.label(9)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.7)))
                }
            }
        }
    }
}

/// "Map | Pistes" switch over the map, and the once-only question before the first download.
struct PisteToggle: View {
    @Binding var on: Bool
    let loading: Bool
    var word = "Pistes"
    /// Shown under the switch while the layer is on.
    var attribution: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 2) {
                seg("Map", !on) { on = false }
                seg(loading ? "\(word)…" : word, on) { on = true }
            }
            .padding(3)
            .background(Capsule().fill(.black.opacity(0.55)))
            if on, let attribution {
                Text(attribution).font(Theme.label(8)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3).background(Capsule().fill(.black.opacity(0.55)))
            }
        }
    }

    private func seg(_ title: String, _ selected: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Text(title).font(Theme.label(11)).foregroundStyle(selected ? Theme.ink : .white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(selected ? AnyShapeStyle(Theme.lime) : AnyShapeStyle(Color.clear)))
        }
        .buttonStyle(.plain)
    }
}

/// Owns the Pistes switch for one screen: asks once, loads the area around `track`, falls back to Map on failure.
struct PisteSwitch: ViewModifier {
    let track: SportTrack?
    let kind: String?
    @Binding var on: Bool
    @Binding var map: PisteMap?
    @Environment(AppModel.self) private var model
    @AppStorage(PisteMaps.consentKey) private var consent = false
    @State private var asking = false
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: on) { _, wanted in
                guard wanted else { return }
                if consent { load() } else { asking = true }
            }
            .confirmationDialog("Show pistes and trails on the map?", isPresented: $asking, titleVisibility: .visible) {
                Button("Download the map layer") { consent = true; load() }
                Button("Not now", role: .cancel) { on = false }
            } message: {
                Text("MonkeyWorkout asks OpenStreetMap for the pistes, lifts or trails around this day. Only the area is sent, never your track or your address.")
            }
            .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK", role: .cancel) {}
            }
    }

    private func load() {
        guard let track, let kind, !track.points.isEmpty else { on = false; return }
        Task {
            map = await PisteMaps.shared.load(track, kind: kind, api: model.api)
            if map == nil {
                on = false
                problem = PisteMaps.shared.problem
            }
        }
    }
}

extension View {
    func pisteSwitch(track: SportTrack?, kind: String?, on: Binding<Bool>, map: Binding<PisteMap?>) -> some View {
        modifier(PisteSwitch(track: track, kind: kind, on: on, map: map))
    }
}

/// Lifts the day took, by name and count, from the Watch's lift rides (#1129) and the piste map.
func liftsTaken(_ track: SportTrack, _ map: PisteMap) -> String? {
    var counts: [String: Int] = [:]
    var order: [String] = []
    for l in track.lifts {
        guard let a = track.index(near: l.start), let b = track.index(near: l.end),
              let lift = map.lift(from: track.points[a], to: track.points[b]) else { continue }
        if counts[lift.label] == nil { order.append(lift.label) }
        counts[lift.label, default: 0] += 1
    }
    guard !order.isEmpty else { return nil }
    return order.map { counts[$0]! > 1 ? "\($0) ×\(counts[$0]!)" : $0 }.joined(separator: " · ")
}

/// Trails a hike, ride or XC ski day used (#1133): the longest four with their km, hardest grade first when graded.
struct TrailsUsedCard: View {
    let used: [(line: PisteMap.Line, meters: Double)]

    var body: some View {
        if !used.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Trails · \(used.count)").eyebrow()
                ForEach(Array(used.prefix(4).enumerated()), id: \.offset) { i, u in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(u.line.tint).frame(width: 12, height: 5)
                        Text(u.line.label).font(Theme.label(14)).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f km", u.meters / 1000) + (i == hardest ? " · hardest" : ""))
                            .font(Theme.label(13)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .card(padding: 14)
        }
    }

    /// Index of the hardest graded trail in the top four (T6 / S6 highest), when grades differ.
    private var hardest: Int? {
        let grades = used.prefix(4).map { $0.line.difficulty.flatMap { Int($0.dropFirst()) } }
        guard let top = grades.compactMap({ $0 }).max(), Set(grades.compactMap { $0 }).count > 1 else { return nil }
        return grades.firstIndex(of: top)
    }
}
