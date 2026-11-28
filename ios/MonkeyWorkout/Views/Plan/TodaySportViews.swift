import MapKit
import SwiftUI
import WorkoutEngine

// Sport done today on Train (#1138, design A "Sport takes the day"): a session the Watch or another app recorded
// today becomes today's card (route, stats, Map & runs), and the planned workout waits under it with Rest / Tomorrow /
// Train. Train keeps the workout and tucks the ride into a done row; Rest skips it; Tomorrow moves it.

extension AppModel {
    /// Sport sessions (Health and logged here) that started today, oldest first.
    func sportsToday(health: HealthManager, now: Date = Date()) -> [SportEntry] {
        let cal = planCalendar
        return Sports.merged(local: sportLogs, health: health.snapshot.recentSports)
            .filter { cal.isDate($0.start, inSameDayAs: now) && $0.minutes >= 1 }
            .sorted { $0.start < $1.start }
    }

    /// Today's biggest sport session (≥ 20 min) the member hasn't answered "Train" to: it takes today's card.
    func sportTakingToday(health: HealthManager, answered: String) -> SportEntry? {
        sportsToday(health: health).filter { $0.minutes >= 20 && !TodaySportAnswers.contains($0.id, in: answered) }
            .max { $0.minutes < $1.minutes }
    }
}

/// Sessions the member chose "Train" for (the workout stays the card), on this device.
enum TodaySportAnswers {
    static let key = "todaySportAnswered"

    static func contains(_ id: UUID, in raw: String) -> Bool { raw.split(separator: ",").contains { $0 == id.uuidString } }

    /// Keeps the last 30 ids.
    static func adding(_ id: UUID, to raw: String) -> String {
        (raw.split(separator: ",").map(String.init).suffix(29) + [id.uuidString]).joined(separator: ",")
    }
}

/// The ride as today's card: sport, time, three tiles, the route, Map & runs; DONE stamp.
struct TodaySportHero: View {
    let entry: SportEntry
    @Environment(HealthManager.self) private var health
    @State private var track: SportTrack?
    @State private var open: SportEntry?

    var body: some View {
        Button { open = entry } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Label("\(entry.sport.short) · \(entry.source)", systemImage: entry.sport.symbol)
                        .font(Theme.label(11)).tracking(1.2).textCase(.uppercase).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("DONE ✓").font(Theme.label(13)).padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white, lineWidth: 2.5))
                        .rotationEffect(.degrees(6))
                }
                Text(entry.durationText).font(Theme.display(50)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 8) { ForEach(tiles, id: \.0) { tile($0.0, $0.1) } }
                if let track, track.points.count >= 2 {
                    TodaySportMap(track: track, downhill: entry.sport.downhill).frame(height: 120)
                }
                HStack {
                    Spacer()
                    Text(entry.sport.downhill ? "Map & runs ›" : "Map & details ›").font(Theme.label(14))
                }
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: entry.sport.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the session")
        .task(id: entry.id) { if !entry.local { track = await health.track(for: entry.id)?.thinned(max: 300) } }
        .sheet(item: $open) { SportSessionSheet(entry: $0) }
    }

    /// Runs / vertical / top on a ski day, else distance / climb / time moving.
    private var tiles: [(String, String)] {
        if entry.sport.downhill, let track {
            let runs = track.runs()
            return [("RUNS", "\(runs.count)"),
                    ("VERTICAL", Self.metres(runs.reduce(0) { $0 + $1.drop })),
                    ("TOP", "\(Int((runs.map(\.topKmh).max() ?? track.topKmh ?? 0).rounded()))")]
        }
        var out: [(String, String)] = []
        if let d = entry.distanceKm, d >= 0.1 { out.append(("KM", String(format: "%.1f", d))) }
        if let e = entry.elevationM ?? track?.vertical().up, e >= 20 { out.append(("CLIMB", Self.metres(e))) }
        if let hr = entry.avgHR { out.append(("AVG ♥", "\(Int(hr.rounded()))")) }
        if out.isEmpty, let k = entry.kcal { out.append(("KCAL", "\(Int(k.rounded()))")) }
        return Array(out.prefix(3))
    }

    static func metres(_ m: Double) -> String { m >= 1000 ? String(format: "%.1fk", m / 1000) : "\(Int(m.rounded()))" }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(Theme.label(9)).tracking(1).opacity(0.9)
            Text(value).font(Theme.display(20)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.2)))
    }
}

/// Small route map on the hero: runs red, lifts dashed (ski), the end as a lime dot. Not interactive.
private struct TodaySportMap: View {
    let track: SportTrack
    let downhill: Bool

    private var coords: [CLLocationCoordinate2D] { track.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }

    var body: some View {
        Map(initialPosition: .automatic, interactionModes: []) {
            if downhill {
                MapPolyline(coordinates: coords).stroke(Color(hex: 0x333A48), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                ForEach(Array(track.runs().enumerated()), id: \.offset) { _, r in
                    MapPolyline(coordinates: Array(coords[r.from...r.to]))
                        .stroke(Color(hex: 0xE5142B), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            } else {
                MapPolyline(coordinates: coords).stroke(Color(hex: 0xE5142B), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            if let last = coords.last {
                Annotation("", coordinate: last) {
                    Circle().fill(Theme.lime).frame(width: 12, height: 12).overlay(Circle().stroke(Color.black, lineWidth: 2))
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The planned workout under the ride: Rest (skip it, Undo bar), Tomorrow (move it, Undo bar) or Train (keep it).
struct TodaySportPlanned: View {
    let entry: SportEntry
    let session: Session
    let onTrain: () -> Void
    @Environment(AppModel.self) private var model

    private var tomorrow: Int? {
        let t = model.todayWeekday + 1
        return model.moveTargets(session.id).contains(t) ? t : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.displayTitle).font(Theme.label(15)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 6)
                Text("planned").font(Theme.label(12)).opacity(0.7)
            }
            Text(hint).font(Theme.label(12)).opacity(0.8).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                choice("Rest ✓", fill: AnyShapeStyle(Theme.lime), ink: Theme.ink) {
                    _ = skipDay(model, session, in: nil, title: "Rested after \(entry.sport.short.lowercased())")
                }
                if let t = tomorrow {
                    choice("Tomorrow", fill: AnyShapeStyle(Color.white.opacity(0.14))) { moveTomorrow(t) }
                }
                choice("Train", fill: AnyShapeStyle(Color.white.opacity(0.14)), action: onTrain)
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black.opacity(0.35)))
    }

    /// "Your legs rode 4 h. Rest them?" when the sport clashes with the workout, else a plain line.
    private var hint: String {
        let hours = entry.minutes >= 90 ? "\(Int((Double(entry.minutes) / 60).rounded())) h" : "\(entry.minutes) min"
        if Sports.swap(for: session.focus, after: entry.sport) != nil {
            return "You did \(hours) of \(entry.sport.short.lowercased()). Coach says: rest what it loaded."
        }
        return "\(entry.sport.short) counts for today. Train too if you feel fresh."
    }

    private func moveTomorrow(_ t: Int) {
        let today = model.todayWeekday
        withAnimation(.snappy) { model.moveSession(session.id, to: t) }
        UndoCloseCenter.shared.deleted("\(session.displayTitle) moved", detail: "To tomorrow", symbol: "arrow.right") { [model, session] in
            withAnimation(.snappy) { model.moveSession(session.id, to: today) }
        }
    }

    private func choice(_ title: String, fill: AnyShapeStyle, ink: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.label(15)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(fill))
        }
        .buttonStyle(.plain)
    }
}

/// "DONE · SNOWBOARD  3h59 · 12 km  SEE ›": a sport done today once the workout kept the card (Train).
struct TodaySportDoneRow: View {
    let entry: SportEntry
    @State private var open: SportEntry?

    var body: some View {
        Button { open = entry } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.sport.symbol).font(.system(size: 15, weight: .heavy))
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("DONE · \(entry.sport.short.uppercased())").font(Theme.label(10)).opacity(0.9)
                    Text(detail).font(Theme.display(18)).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 4)
                Text("SEE ›").font(Theme.label(12))
            }
            .foregroundStyle(.white)
            .padding(10)
            .background(LinearGradient(colors: entry.sport.colors, startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(entry.sport.short) done today, \(detail)")
        .accessibilityHint("Opens the session")
        .sheet(item: $open) { SportSessionSheet(entry: $0) }
    }

    private var detail: String {
        var parts = [entry.durationText]
        if let d = entry.distanceKm, d >= 0.5 { parts.append(String(format: "%.1f km", d)) }
        return parts.joined(separator: " · ")
    }
}
