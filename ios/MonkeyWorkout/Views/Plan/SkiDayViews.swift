import MapKit
import SwiftUI
import WorkoutEngine

// Complete ski / snowboard day (#1141, design "A + C" from `ski-day-history/proposals.png`): a 3D flyover hero you can
// replay (#1143), bold day tiles (#1145), then the day as a timeline of runs, lifts and breaks with each run's piste,
// speed, heart rate, turns and jumps (#1142 #1144 #1146), then vitals, riding style, season (#1148), Coach (#1149) and
// a story card (#1150). Everything is worked out on this iPhone from Apple Health.

enum SkiPalette {
    static let runs: [[UInt32]] = [[0x3D5AFF, 0x8A4FFF], [0xFF5F8F, 0xFF9A5C], [0x1FC8A0, 0x3AA0F0], [0xFF3D6B, 0xFFB03D], [0xA43DFF, 0xFF4FD8]]
    static func run(_ i: Int) -> LinearGradient { gradient(runs[i % runs.count]) }
    static func gradient(_ hex: [UInt32]) -> LinearGradient {
        LinearGradient(colors: hex.map { Color(hex: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Speed bands on the 3D track: green cruising, amber, orange, red fast.
    static func speed(_ kmh: Double) -> Color {
        kmh < 20 ? Color(hex: 0x7DFFB0) : kmh < 40 ? Color(hex: 0xFFD23D) : kmh < 60 ? Color(hex: 0xFF8A3D) : Color(hex: 0xFF3D6B)
    }

    static let zones = [0x7DFFB0, 0xD8F55E, 0xFFD23D, 0xFF8A3D, 0xFF3D6B].map { Color(hex: $0) }

    static func piste(_ c: PisteMap.Colour) -> Color {
        switch c {
        case .blue: Color(hex: 0x3D7BFF)
        case .red: Color(hex: 0xFF3D3D)
        case .black: .black
        case .orange: Color(hex: 0xFF9A3D)
        case .yellow: Color(hex: 0xFFD23D)
        case .green: Color(hex: 0x2DCB70)
        case .unknown: .gray
        }
    }

    static func mins(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
    }

    static func clock(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Header

/// Resort · date · weather (#1147).
struct SkiDayHeader: View {
    let entry: SportEntry
    let resort: String?
    let celsius: Double?
    var weather: SkiWeather?
    @State private var attribution = WeatherAttributionStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text([entry.sport.short, resort].compactMap { $0 }.joined(separator: " · ")).font(Theme.display(26)).lineLimit(1)
                .minimumScaleFactor(0.6)
            let date = entry.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            let times = "\(entry.start.formatted(date: .omitted, time: .shortened))–\(entry.end.formatted(date: .omitted, time: .shortened))"
            Text([date, times, weather == nil ? celsius.map { "\(Int($0.rounded()))°C" } : nil].compactMap { $0 }.joined(separator: " · "))
                .font(Theme.label(13)).foregroundStyle(Theme.muted)
            if let weather {
                HStack(spacing: 6) {
                    Image(systemName: weather.symbol).symbolRenderingMode(.multicolor)
                    Text(weather.line).font(Theme.label(13))
                    Spacer(minLength: 4)
                    // Apple Weather's mark and legal link (WeatherKit terms).
                    if let legal = attribution.legal {
                        Link(destination: legal) {
                            AsyncImage(url: attribution.mark) { $0.resizable().scaledToFit() } placeholder: { Text(" Weather").font(Theme.label(10)) }
                                .frame(height: 12)
                        }
                        .accessibilityLabel("Apple Weather, data sources")
                    }
                }
                .padding(.top, 4)
                .task { await attribution.load() }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 3D flyover (#1143)

struct SkiFlyover: View {
    let track: SportTrack
    let day: SkiDay
    @Binding var selected: Int?
    var fullScreen = false
    @State private var position: MapCameraPosition = .automatic
    @State private var index = 0
    @State private var playing = false
    @State private var expanded = false
    @Environment(\.dismiss) private var dismiss

    private struct Piece: Identifiable {
        let id: Int
        let coords: [CLLocationCoordinate2D]
        let color: Color
        let lift: Bool
    }

    private var pts: [SportTrack.Point] { track.points }
    private func coord(_ i: Int) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: pts[i].lat, longitude: pts[i].lon) }

    /// Runs coloured by speed, everything else (lifts, flats) grey dashed; neighbours of one colour merged.
    private var pieces: [Piece] {
        var onRun = [Bool](repeating: false, count: pts.count)
        for r in day.runs { for i in r.run.from...r.run.to { onRun[i] = true } }
        var out: [Piece] = []
        var cur: [CLLocationCoordinate2D] = []
        var color: Color?
        var lift = false
        for i in pts.indices.dropLast() {
            let isLift = !(onRun[i] && onRun[i + 1])
            let c = isLift ? SportMapStyle.lift : SkiPalette.speed(pts[i].speed * 3.6)
            if c != color || isLift != lift {
                if cur.count > 1, let color { out.append(Piece(id: out.count, coords: cur, color: color, lift: lift)) }
                cur = cur.last.map { [$0] } ?? []
                color = c
                lift = isLift
            }
            if cur.isEmpty { cur.append(coord(i)) }
            cur.append(coord(i + 1))
        }
        if cur.count > 1, let color { out.append(Piece(id: out.count, coords: cur, color: color, lift: lift)) }
        return out
    }

    /// Heading from this point to one ~80 m on, so the camera looks down the run.
    private func heading(_ i: Int) -> Double {
        var j = i
        while j < pts.count - 1 && SportTrack.metres(pts[i], pts[j]) < 80 { j += 1 }
        guard j > i else { return 0 }
        let k = cos(pts[i].lat * .pi / 180)
        let h = atan2((pts[j].lon - pts[i].lon) * k, pts[j].lat - pts[i].lat) * 180 / .pi
        return h < 0 ? h + 360 : h
    }

    private func camera(_ i: Int) -> MapCameraPosition {
        .camera(MapCamera(centerCoordinate: coord(i), distance: fullScreen ? 700 : 900, heading: heading(i), pitch: 70))
    }

    /// Where playing stops: the end of the picked run, else the day's end.
    private var stop: Int { selected.flatMap { day.runs.indices.contains($0) ? day.runs[$0].run.to : nil } ?? pts.count - 1 }

    var body: some View {
        Map(position: $position) {
            ForEach(pieces) { p in
                MapPolyline(coordinates: p.coords)
                    .stroke(p.color, style: StrokeStyle(lineWidth: p.lift ? 2 : 4, lineCap: .round, lineJoin: .round, dash: p.lift ? [4, 4] : []))
            }
            if pts.indices.contains(index) {
                Annotation("", coordinate: coord(index)) {
                    Circle().fill(Theme.lime).frame(width: 14, height: 14).overlay(Circle().stroke(Theme.ink, lineWidth: 2))
                }
            }
        }
        .mapStyle(.hybrid(elevation: .realistic))
        .mapControls { if fullScreen { MapCompass(); MapPitchToggle() } }
        .frame(height: fullScreen ? nil : 240)
        .clipShape(RoundedRectangle(cornerRadius: fullScreen ? 0 : 22, style: .continuous))
        .overlay(alignment: .topLeading) {
            Text(playing ? "\(Int((pts[index].speed * 3.6).rounded())) km/h · \(Int(pts[index].alt.rounded())) m" : "3D replay")
                .font(Theme.label(11)).foregroundStyle(.white).monospacedDigit()
                .padding(.horizontal, 8).padding(.vertical, 5).background(Capsule().fill(.black.opacity(0.6))).padding(10)
        }
        .overlay(alignment: .topTrailing) {
            Button { if fullScreen { dismiss() } else { expanded = true } } label: {
                Image(systemName: fullScreen ? "xmark" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.55)))
            }
            .buttonStyle(.plain).padding(10)
            .accessibilityLabel(fullScreen ? "Close" : "Full screen 3D replay")
        }
        .overlay(alignment: .bottom) { controls.padding(10).padding(.bottom, fullScreen ? 24 : 0) }
        .onAppear { position = camera(selected.flatMap { day.runs.indices.contains($0) ? day.runs[$0].run.from : nil } ?? 0) }
        .onChange(of: selected) { _, s in
            guard let s, day.runs.indices.contains(s) else { return }
            index = day.runs[s].run.from
            withAnimation(.easeInOut(duration: 0.8)) { position = camera(index) }
            playing = true
        }
        .task(id: playing) {
            guard playing else { return }
            if index >= stop { index = selected.flatMap { day.runs.indices.contains($0) ? day.runs[$0].run.from : nil } ?? 0 }
            // About 25 s for a whole day, a run in a few seconds.
            let step = max(1, pts.count / 300)
            while playing && index < stop && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                index = min(stop, index + step)
                withAnimation(.linear(duration: 0.08)) { position = camera(index) }
            }
            playing = false
        }
        .sheet(isPresented: $expanded) {
            SkiFlyover(track: track, day: day, selected: $selected, fullScreen: true)
                .ignoresSafeArea(edges: .bottom)
                .presentationDragIndicator(.visible)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { playing.toggle() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .heavy)).foregroundStyle(Theme.ink)
                    .frame(width: 28, height: 28).background(Circle().fill(Theme.lime))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Pause replay" : "Play replay")
            Slider(value: Binding(get: { Double(index) }, set: { v in
                playing = false
                index = Int(v)
                position = camera(index)
            }), in: 0...Double(max(1, pts.count - 1)))
            .tint(Theme.lime)
            Text(pts[index].time.formatted(date: .omitted, time: .shortened)).font(Theme.label(11)).monospacedDigit().foregroundStyle(.white)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(.black.opacity(0.6)))
    }
}

/// 3D replay | Piste map: one slot, the 2D resort map (with its Pistes switch) one tap away.
struct SkiHero<Flat: View>: View {
    let track: SportTrack
    let day: SkiDay
    @Binding var selected: Int?
    @ViewBuilder var flat: () -> Flat
    @AppStorage("skiHero.flat") private var showFlat = false

    var body: some View {
        VStack(spacing: 8) {
            if showFlat { flat() } else { SkiFlyover(track: track, day: day, selected: $selected) }
            HStack(spacing: 6) {
                pill("3D replay", "view.3d", on: !showFlat) { showFlat = false }
                pill("Piste map", "map.fill", on: showFlat) { showFlat = true }
                Spacer()
            }
        }
    }

    private func pill(_ t: String, _ s: String, on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Label(t, systemImage: s).font(Theme.label(12)).foregroundStyle(on ? Theme.ink : .white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(on ? AnyShapeStyle(Theme.lime) : AnyShapeStyle(Color.white.opacity(0.14))))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Day tiles (#1145)

struct SkiDayTiles: View {
    let entry: SportEntry
    let day: SkiDay

    var body: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        VStack(spacing: 8) {
            LazyVGrid(columns: cols, spacing: 8) {
                tile("Vertical", day.vertical >= 1000 ? String(format: "%.1f", day.vertical / 1000) : "\(Int(day.vertical.rounded()))",
                     day.vertical >= 1000 ? "km" : "m", "mountain.2.fill", [0x3D5AFF, 0x8A4FFF])
                tile("Runs", "\(day.runs.count)", "", "figure.snowboarding", [0xFF5F8F, 0xFF9A5C])
                tile("Top", "\(Int(day.topKmh.rounded()))", "km/h", "bolt.fill", [0x1FC8A0, 0x3AA0F0])
                tile("Lifts", "\(day.lifts.count)", "", "cablecar.fill", [0xA43DFF, 0xFF4FD8])
                tile("Distance", SportStatTiles.km(entry.distanceKm ?? day.meters / 1000), "km", "point.topleft.down.to.point.bottomright.curvepath.fill", [0x0FB5D8, 0x5B6CFF])
                if let k = entry.kcal {
                    tile("Calories", k >= 1000 ? String(format: "%.1fk", k / 1000) : "\(Int(k.rounded()))", "", "flame.fill", [0xFF3D6B, 0xFFB03D])
                } else {
                    tile("Turns", "\(day.turns)", "", "arrow.triangle.swap", [0xFF3D6B, 0xFFB03D])
                }
            }
            split
        }
    }

    /// Riding · lifts · breaks bar.
    private var split: some View {
        let all = max(1, day.ride + day.liftTime + day.rest)
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    Rectangle().fill(Theme.lime).frame(width: max(2, g.size.width * day.ride / all))
                    Rectangle().fill(Color(hex: 0x3AA0F0)).frame(width: max(2, g.size.width * day.liftTime / all))
                    Rectangle().fill(.white.opacity(0.35))
                }
            }
            .frame(height: 10).clipShape(Capsule())
            HStack(spacing: 10) {
                legend("Riding \(SkiPalette.mins(day.ride))", Theme.lime)
                legend("Lifts \(SkiPalette.mins(day.liftTime))", Color(hex: 0x3AA0F0))
                if day.rest >= 60 { legend("Breaks \(SkiPalette.mins(day.rest))", .white.opacity(0.5)) }
            }
        }
        .card(padding: 12)
    }

    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8)
            Text(t).font(Theme.label(11)).foregroundStyle(.white)
        }
    }

    private func tile(_ label: String, _ value: String, _ unit: String, _ symbol: String, _ hex: [UInt32]) -> some View {
        ZStack(alignment: .topLeading) {
            Text(label.uppercased()).font(Theme.label(10)).tracking(1)
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    Image(systemName: symbol).font(.system(size: 12, weight: .heavy))
                        .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7).fill(.black.opacity(0.18)))
                    Spacer(minLength: 2)
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(value).font(Theme.display(24)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        if !unit.isEmpty { Text(unit).font(Theme.label(9)) }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(SkiPalette.gradient(hex)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Timeline (#1144)

struct SkiTimeline: View {
    let track: SportTrack
    let day: SkiDay
    /// The resort's pistes and lifts when the piste map is on (#1132): names and colours.
    let pistes: PisteMap?
    @Binding var selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your day · \(day.runs.count) runs · tap to replay").eyebrow()
            ForEach(Array(day.timeline.enumerated()), id: \.offset) { _, item in
                switch item {
                case .run(let i): run(i)
                case .lift(let i): lift(day.lifts[i])
                case .rest(let start, let seconds): rest(start, seconds)
                }
            }
        }
    }

    private func badges(_ i: Int) -> [String] {
        var b: [String] = []
        if day.fastest == i { b.append("🔥 fastest") }
        if day.longest == i, day.runs.count > 1 { b.append("📏 longest") }
        if day.hardest == i, day.runs.count > 1 { b.append("❤️ hardest") }
        return b
    }

    private func run(_ i: Int) -> some View {
        let r = day.runs[i]
        let piste = pistes?.piste(for: r.run, in: track)
        let on = selected == i
        var facts = [r.start.formatted(date: .omitted, time: .shortened), "\(Int(r.run.drop.rounded())) m ↓",
                     String(format: "%.1f km", r.run.meters / 1000), SkiPalette.clock(r.run.seconds)]
        if let s = r.steepestDeg { facts.append("\(Int(s.rounded()))° steepest") }
        var body2: [String] = []
        if let a = r.avgHR, let m = r.maxHR { body2.append("❤ \(Int(a.rounded())) / \(Int(m.rounded()))") }
        if r.turns > 0 { body2.append("🌀 \(r.turnsEstimated ? "~" : "")\(r.turns) turns") }
        if r.jumps > 0 { body2.append("🪂 \(r.jumps) \(r.jumps == 1 ? "jump" : "jumps")\(r.bestAir.map { String(format: " %.1f s", $0) } ?? "")") }
        if let s = r.smooth { body2.append("smooth \(s)") }
        return Button { selected = on ? nil : i } label: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(i + 1)").font(Theme.display(16)).frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.black.opacity(0.2)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if let piste {
                            RoundedRectangle(cornerRadius: 2).fill(SkiPalette.piste(piste.colour)).frame(width: 10, height: 10)
                                .overlay(RoundedRectangle(cornerRadius: 2).stroke(.white.opacity(0.6), lineWidth: 1))
                        }
                        Text(piste?.label ?? "Run \(i + 1)").font(Theme.label(15)).lineLimit(1)
                        ForEach(badges(i), id: \.self) { b in
                            Text(b).font(Theme.label(10)).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.black.opacity(0.22)))
                        }
                    }
                    Text(facts.joined(separator: " · ")).font(Theme.label(11)).opacity(0.9)
                    if !body2.isEmpty { Text(body2.joined(separator: " · ")).font(Theme.label(11)).opacity(0.9) }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(Int(r.run.topKmh.rounded()))").font(Theme.display(24)).monospacedDigit()
                    Text("km/h").font(Theme.label(9))
                }
            }
            .foregroundStyle(.white)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(SkiPalette.run(i)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(on ? Theme.lime : .clear, lineWidth: 3))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Replays this run in 3D")
    }

    private func lift(_ l: SkiDay.LiftInsight) -> some View {
        let name = pistes.flatMap { $0.lift(from: track.points[l.from], to: track.points[l.to])?.label }
        var t = [name ?? "Lift", SkiPalette.mins(l.seconds), "+\(Int(l.gain.rounded())) m"]
        if let a = l.hrStart, let b = l.hrLow, a > b { t.append("HR \(Int(a.rounded())) → \(Int(b.rounded()))") }
        return Label(t.joined(separator: " · "), systemImage: "cablecar.fill")
            .font(Theme.label(12)).foregroundStyle(Theme.muted)
            .padding(.leading, 12).padding(.vertical, 2)
    }

    private func rest(_ start: Date, _ seconds: TimeInterval) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cup.and.saucer.fill").frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text("Break").font(Theme.label(14))
                Text("\(start.formatted(date: .omitted, time: .shortened)) · \(SkiPalette.mins(seconds))").font(Theme.label(11)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.08)))
    }
}

// MARK: - Vitals (#1142)

struct SkiVitalsCard: View {
    let day: SkiDay
    let kcal: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Vitals").eyebrow()
            HStack(spacing: 8) {
                big("Avg HR", day.avgHR.map { "\(Int($0.rounded()))" } ?? "–", "bpm", [0xFF3D6B, 0xFFB03D])
                big("Peak", day.peakHR.map { "\(Int($0.rounded()))" } ?? "–", day.hardest.map { "run \($0 + 1)" } ?? "bpm", [0xFF5F8F, 0xFF9A5C])
                big("Lift recovery", day.avgRecovery.map { "−\(Int($0.rounded()))" } ?? "–", "bpm", [0x1FC8A0, 0x3AA0F0])
            }
            if day.zones.reduce(0, +) > 0 { zones }
            if let k = kcal {
                Label("\(Int(k.rounded()).formatted()) kcal burned · \(Int((k / max(1, day.ride / 3600 + day.liftTime / 3600)).rounded())) per hour on the hill",
                      systemImage: "flame.fill").font(Theme.label(12)).foregroundStyle(.white)
            }
            if day.runs.contains(where: { $0.avgHR != nil }) { perRun }
        }
        .card(padding: 14)
    }

    private var zones: some View {
        let all = max(1, day.zones.reduce(0, +))
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { z in
                        Rectangle().fill(SkiPalette.zones[z]).frame(width: max(0, g.size.width * day.zones[z] / all - 2))
                    }
                }
            }
            .frame(height: 10).clipShape(Capsule())
            HStack {
                ForEach(0..<5, id: \.self) { z in
                    Text("Z\(z + 1) \(SkiPalette.mins(day.zones[z]))").font(Theme.label(10)).foregroundStyle(Theme.muted)
                    if z < 4 { Spacer(minLength: 2) }
                }
            }
        }
    }

    /// Average heart rate per run as bars, the hardest one red.
    private var perRun: some View {
        let top = day.runs.compactMap(\.avgHR).max() ?? 1
        let low = (day.runs.compactMap(\.avgHR).min() ?? 0) * 0.85
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(day.runs.indices, id: \.self) { i in
                let hr = day.runs[i].avgHR ?? low
                RoundedRectangle(cornerRadius: 3)
                    .fill(i == day.hardest ? Color(hex: 0xFF3D6B) : Color(hex: 0xFF9A5C))
                    .frame(height: max(4, 54 * (hr - low) / max(1, top - low)))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 56)
        .accessibilityLabel("Heart rate per run")
    }

    private func big(_ label: String, _ value: String, _ unit: String, _ hex: [UInt32]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(Theme.label(9)).tracking(1).lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(Theme.display(22)).monospacedDigit()
            Text(unit).font(Theme.label(9)).opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(SkiPalette.gradient(hex)))
    }
}

// MARK: - Riding style (#1146)

struct SkiStyleCard: View {
    let day: SkiDay

    var body: some View {
        let estimated = day.runs.contains { $0.turnsEstimated }
        VStack(alignment: .leading, spacing: 8) {
            Text("Riding style").eyebrow()
            HStack(spacing: 8) {
                tile("Turns", "\(estimated ? "~" : "")\(day.turns)", "arrow.triangle.swap", [0x3D5AFF, 0x8A4FFF])
                tile("Jumps", "\(day.jumps)", "figure.snowboarding", [0xA43DFF, 0xFF4FD8])
                tile("Best air", day.bestAir.map { String(format: "%.1f s", $0) } ?? "–", "arrow.up.forward", [0x0FB5D8, 0x5B6CFF])
                tile("Smooth", day.smooth.map { "\($0)" } ?? "–", "water.waves", [0x1FC8A0, 0x7BE07B])
            }
            if estimated {
                Text("Turns estimated from the route. Record with MonkeyWorkout on Apple Watch to count every turn, jump and how smooth you ride.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private func tile(_ label: String, _ value: String, _ symbol: String, _ hex: [UInt32]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.system(size: 12, weight: .heavy))
            Text(value).font(Theme.display(19)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label.uppercased()).font(Theme.label(9)).tracking(0.8).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white)
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(SkiPalette.gradient(hex)))
    }
}

// MARK: - Season (#1148)

struct SkiSeasonCard: View {
    let id: UUID
    let date: Date
    @State private var store = SkiSeasonStore.shared
    @State private var open = false

    var body: some View {
        let season = store.season(around: date)
        let records = store.summary(id).map { season.records(for: $0) } ?? []
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "trophy.fill").font(.system(size: 15, weight: .heavy)).frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.2)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Season · \(season.days.count) \(season.days.count == 1 ? "day" : "days")").font(Theme.label(16))
                        Text("\(String(format: "%.1f", season.vertical / 1000)) km down · \(season.runs) runs · top \(Int(season.topKmh.rounded())) km/h")
                            .font(Theme.label(11)).opacity(0.9)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(season.challenges.filter(\.done).count)/\(season.challenges.count)").font(Theme.display(22))
                        Text("challenges").font(Theme.label(9))
                    }
                }
                if !records.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(records, id: \.self) { r in
                            Text("🏆 New best: \(r)").font(Theme.label(10)).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(.black.opacity(0.22)))
                        }
                    }
                }
            }
            .gradientCard(SkiPalette.gradient([0xA43DFF, 0xFF4FD8]), padding: 12)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) { SkiSeasonSheet(date: date) }
        .accessibilityHint("Opens your season")
    }
}

struct SkiSeasonSheet: View {
    let date: Date
    @State private var store = SkiSeasonStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let season = store.season(around: date)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    map(season)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                        best("Days", "\(season.days.count)", "", [0x3D5AFF, 0x8A4FFF])
                        best("Vertical", String(format: "%.1f", season.vertical / 1000), "km", [0xFF5F8F, 0xFF9A5C])
                        best("Top speed", "\(Int(season.topKmh.rounded()))", "km/h", [0x1FC8A0, 0x3AA0F0])
                        best("Longest run", String(format: "%.1f", season.longestRun / 1000), "km", [0xFF3D6B, 0xFFB03D])
                        best("Biggest day", season.biggestDay.map { String(format: "%.1f", $0.vertical / 1000) } ?? "–", "km ↓", [0xA43DFF, 0xFF4FD8])
                        best("Pistes", "\(season.pistes.count)", "", [0x0FB5D8, 0x5B6CFF])
                    }
                    Text("Challenges").eyebrow()
                    ForEach(season.challenges) { c in challenge(c) }
                    if !season.days.isEmpty {
                        Text("Days").eyebrow()
                        ForEach(season.days.reversed()) { d in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(d.resort ?? "Ski day").font(Theme.label(14))
                                    Text(d.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(Theme.label(11)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                if let w = store.weatherByDay[d.id] {
                                    Image(systemName: w.symbol).symbolRenderingMode(.multicolor)
                                    if w.snowCm >= 1 { Text("\(Int(w.snowCm.rounded())) cm").font(Theme.label(11)).foregroundStyle(Theme.muted) }
                                }
                                Text("\(Int(d.vertical.rounded()).formatted()) m ↓ · \(Int(d.topKmh.rounded())) km/h").font(Theme.label(12))
                            }
                            .foregroundStyle(.white)
                            .card(padding: 12)
                        }
                    }
                    if !season.pistes.isEmpty {
                        Text("Pistes ridden").eyebrow()
                        Text(season.pistes.sorted().joined(separator: " · ")).font(Theme.label(12)).foregroundStyle(.white)
                    }
                }
                .padding(16)
            }
            .readableWidth()
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Season")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseToolbarItem { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }

    /// Every day of the season on one map, each in its own colour.
    private func map(_ season: SkiSeason) -> some View {
        Map {
            ForEach(Array(season.days.enumerated()), id: \.offset) { i, d in
                let c = stride(from: 0, to: d.line.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: d.line[$0], longitude: d.line[$0 + 1]) }
                MapPolyline(coordinates: c).stroke(SportMapStyle.runColor(i), lineWidth: 3)
            }
        }
        .mapStyle(.hybrid(elevation: .realistic))
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func best(_ label: String, _ value: String, _ unit: String, _ hex: [UInt32]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(Theme.label(10)).tracking(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(Theme.display(26)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(Theme.label(10)) }
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(SkiPalette.gradient(hex)))
    }

    private func challenge(_ c: SkiSeason.Challenge) -> some View {
        HStack(spacing: 10) {
            Image(systemName: c.done ? "checkmark.seal.fill" : c.symbol).font(.system(size: 15, weight: .heavy))
                .foregroundStyle(c.done ? Theme.ink : .white)
                .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 10).fill(c.done ? AnyShapeStyle(Theme.lime) : AnyShapeStyle(Color.white.opacity(0.14))))
            VStack(alignment: .leading, spacing: 4) {
                Text(c.title).font(Theme.label(14))
                ProgressView(value: c.progress).tint(Theme.lime)
            }
            Text("\(Int(min(c.value, c.goal).rounded()))/\(Int(c.goal))").font(Theme.label(12)).monospacedDigit().foregroundStyle(Theme.muted)
        }
        .foregroundStyle(.white)
        .card(padding: 12)
    }
}

// MARK: - Coach (#1149)

struct SkiCoachCard: View {
    let entry: SportEntry
    let day: SkiDay
    @State private var asking: AskCoachRequest?

    var body: some View {
        let notes = day.notes()
        VStack(alignment: .leading, spacing: 8) {
            Label("Coach", systemImage: "sparkles").font(Theme.label(12)).foregroundStyle(Theme.lime)
            ForEach(notes, id: \.self) { n in
                Text(n).font(.subheadline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                asking = AskCoachRequest(focus: CoachFocus(
                    screen: "sport", title: "\(entry.sport.short) day",
                    detail: summary(notes),
                    starters: ["How was my day?", "What should I train tomorrow?", "How do I get faster on steep runs?"]))
            } label: {
                Label("Ask Coach about this day", systemImage: "bubble.left.and.text.bubble.right.fill")
            }
            .buttonStyle(LimeButtonStyle())
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(hex: 0x1D1D29)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .sheet(item: $asking) { r in CoachChatView(ask: r) }
    }

    /// Numbers Coach gets (kept short: the focus text is capped).
    private func summary(_ notes: [String]) -> String {
        var s = ["\(day.runs.count) runs", "\(Int(day.vertical.rounded())) m down", "top \(Int(day.topKmh.rounded())) km/h",
                 "riding \(SkiPalette.mins(day.ride))"]
        if let hr = day.avgHR { s.append("avg HR \(Int(hr.rounded()))") }
        if let f = day.fatigue { s.append("late runs \(Int(f.speed.rounded()))% speed") }
        if day.legsFaded { s.append("legs faded") }
        return s.joined(separator: ", ")
    }
}

// MARK: - Share (#1150)

/// Story card: the day's track on a satellite snapshot behind the big vertical number, runs listed on the Detail look.
struct SkiShareButton: View {
    let entry: SportEntry
    let track: SportTrack
    let day: SkiDay
    let resort: String?
    @State private var poster: StoryPoster?

    var body: some View {
        Group {
            if let poster {
                StoryShareButton(poster: poster, title: "Share story card")
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 50)
            }
        }
        .task(id: track.points.count) { poster = await make() }
    }

    private func make() async -> StoryPoster {
        let photo = await Self.snapshot(track)
        var details = ["\(String(format: "%.1f", day.vertical / 1000)) km down", "\(day.runs.count) runs · \(day.lifts.count) lifts",
                       "Top \(Int(day.topKmh.rounded())) km/h"]
        if let hr = day.peakHR { details.append("Peak HR \(Int(hr.rounded()))") }
        if day.jumps > 0 { details.append("\(day.jumps) jumps" + (day.bestAir.map { String(format: " · best %.1f s", $0) } ?? "")) }
        if day.turns > 0 { details.append("\(day.turns) turns") }
        return StoryPoster(eyebrow: entry.start.formatted(.dateTime.weekday(.wide).day().month(.wide)),
                           title: [entry.sport.short, resort].compactMap { $0 }.joined(separator: " · "),
                           big: day.vertical >= 1000 ? String(format: "%.1f", day.vertical / 1000) : "\(Int(day.vertical.rounded()))",
                           unit: day.vertical >= 1000 ? "km down" : "m down",
                           line: "\(day.runs.count) runs · top \(Int(day.topKmh.rounded())) km/h",
                           colors: [Color(hex: 0x3D5AFF), Color(hex: 0x8A4FFF), Color(hex: 0xFF4FD8)], details: details, photo: photo)
    }

    /// Satellite picture of the day's area with the track drawn on it, portrait for a story.
    static func snapshot(_ track: SportTrack) async -> UIImage? {
        guard let box = PisteMap.box(track) else { return nil }
        let o = MKMapSnapshotter.Options()
        o.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (box.s + box.n) / 2, longitude: (box.w + box.e) / 2),
                                      span: MKCoordinateSpan(latitudeDelta: (box.n - box.s) * 1.1, longitudeDelta: (box.e - box.w) * 1.1))
        o.size = CGSize(width: 360, height: 640)
        o.scale = 3
        o.mapType = .hybrid
        guard let shot = try? await MKMapSnapshotter(options: o).start() else { return nil }
        let pts = track.thinned(max: 400).points
        return UIGraphicsImageRenderer(size: o.size).image { ctx in
            shot.image.draw(at: .zero)
            let path = UIBezierPath()
            for (i, p) in pts.enumerated() {
                let xy = shot.point(for: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
                if i == 0 { path.move(to: xy) } else { path.addLine(to: xy) }
            }
            path.lineWidth = 3
            path.lineJoinStyle = .round
            UIColor(red: 0.85, green: 0.96, blue: 0.37, alpha: 1).setStroke()
            path.stroke()
            _ = ctx
        }
    }
}
