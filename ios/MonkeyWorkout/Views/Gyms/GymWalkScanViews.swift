import APIClient
import SwiftUI
import WorkoutEngine
#if canImport(ARKit) && !targetEnvironment(simulator)
import ARKit
import CoreImage
#endif
#if canImport(RoomPlan) && !targetEnvironment(simulator)
import RoomPlan
#endif

// Walk & film (#1171, design A + B): start at the entrance and walk the gym filming. Every couple of metres a frame
// is kept with where the phone was and which way it pointed; batches of frames go to the scan AI, which says what's
// on each and how many. Machines pop on a live mini map at the spot they were filmed, sorted into category tiles.
// On LiDAR iPhones the same walk runs a RoomPlan room scan, so the plan gets the real walls and entrance.
// Stop → review the plan (zones per category around their machines) → Save.

/// Live state of one walk: frames waiting, sightings, camera pose for the mini map.
@MainActor @Observable
final class GymWalkRecorder {
    struct Frame {
        var jpeg: Data
        var x: Double
        var z: Double
        var heading: Double
    }

    var walk = WalkScan()
    /// Camera on the floor plane (metres) and heading, for the mini map arrow.
    var here: (x: Double, z: Double, heading: Double)?
    var started = Date()
    var notice: String?
    var reading = false
    /// Distinct items seen (for the gym's equipment list).
    var found: [Equipment] = []
    var stopped = false

    /// Frames that could not be read: the review says parts may be missing.
    private(set) var missed = 0

    private let walkId = UUID()
    private var failures = 0
    private var queue: [Frame] = []
    private var last: Frame?
    private var lastAt = Date.distantPast
    private let model: AppModel

    /// Frames sent per scan call.
    static let batch = 6
    /// Failed calls in a row before frames are given up.
    static let tries = 3
    /// Frames kept while the server can't be reached (about 20 MB).
    static let maxQueue = 90
    /// A new frame once the phone moved this far or turned this much.
    static let stepM = 1.5
    static let turn = 0.6

    init(model: AppModel) { self.model = model }

    /// A camera frame with its pose; kept when the phone moved or turned enough since the last one.
    func offer(x: Double, z: Double, heading: Double, jpeg: () -> Data?) {
        here = (x, z, heading)
        walk.begin(x: x, z: z)
        guard !stopped, Date().timeIntervalSince(lastAt) > 1 else { return }
        guard queue.count < Self.maxQueue else {
            notice = "No connection for a while. Stop here, or wait until it's back."
            return
        }
        if let l = last {
            let moved = WalkScan.dist(l.x, l.z, x, z)
            var turned = abs(heading - l.heading).truncatingRemainder(dividingBy: 2 * .pi)
            if turned > .pi { turned = 2 * .pi - turned }
            guard moved >= Self.stepM || turned >= Self.turn else { return }
        }
        guard let data = jpeg() else { return }
        let f = Frame(jpeg: data, x: x, z: z, heading: heading)
        last = f
        lastAt = Date()
        queue.append(f)
        if queue.count >= Self.batch { send() }
    }

    /// Sends what's queued (one call at a time). Frames leave the queue once they're read, so a failed call is tried
    /// again (#1180); after `tries` failures in a row they are given up only when the server can't read them or the
    /// walk is over, and `missed` says so.
    func send() {
        guard !reading, !queue.isEmpty else { return }
        let frames = Array(queue.prefix(Self.batch))
        reading = true
        Task {
            var wait = 0.0
            do {
                let seen = try await model.scanGymWalk(frames: frames.map(\.jpeg), walkId: walkId)
                for (f, items) in zip(frames, seen) {
                    walk.add(items, x: f.x, z: f.z, heading: f.heading)
                    for (e, _) in items where !found.contains(e) { found.append(e) }
                }
                queue.removeFirst(frames.count)
                failures = 0
                notice = nil
            } catch APIError.server(_, let code, let message) {
                notice = message
                if ["daily_limit", "pro_required", "verification_required"].contains(code) {
                    stopped = true
                    giveUp(queue.count)
                } else {
                    wait = failed(frames.count, drop: true)
                }
            } catch {
                notice = "Couldn't reach the server. Keep walking, we'll try again."
                wait = failed(queue.count, drop: stopped)
            }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            reading = false
            if queue.count >= Self.batch || (stopped && !queue.isEmpty) { send() }
        }
    }

    /// Seconds to wait before the next try; gives `n` frames up after `tries` in a row when `drop`.
    private func failed(_ n: Int, drop: Bool) -> Double {
        failures += 1
        if failures >= Self.tries, drop {
            giveUp(n)
            return 0
        }
        return min(8, Double(failures) * 2)
    }

    private func giveUp(_ n: Int) {
        missed += n
        queue.removeFirst(min(n, queue.count))
        failures = 0
    }

    /// Done once every queued frame has been read.
    var settled: Bool { !reading && queue.isEmpty }

    func stop() {
        stopped = true
        send()
    }
}

/// Full-screen walk & film capture; hands back the new plan and the items it saw.
struct GymWalkScanView: View {
    let base: GymLayout?
    let onDone: (GymLayout, [Equipment]) -> Void
    let onCancel: () -> Void
    @Environment(AppModel.self) private var model
    @State private var recorder: GymWalkRecorder?
    @State private var finish = false
    @State private var room: WalkScan.Room?
    @State private var roomDone = false
    @State private var review: GymLayout?

    static var supported: Bool {
        #if canImport(ARKit) && !targetEnvironment(simulator)
        return ARWorldTrackingConfiguration.isSupported
        #else
        return false
        #endif
    }

    var body: some View {
        Group {
            if let review, let recorder {
                GymWalkReview(layout: review, found: recorder.found, missed: recorder.missed) { onDone(review, recorder.found) } onAgain: {
                    self.review = nil
                    self.recorder = GymWalkRecorder(model: model)
                    finish = false
                    room = nil
                    roomDone = false
                } onCancel: { onCancel() }
            } else if let recorder {
                capture(recorder)
            } else {
                Color.black.ignoresSafeArea().onAppear { recorder = GymWalkRecorder(model: model) }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func capture(_ r: GymWalkRecorder) -> some View {
        ZStack {
            #if canImport(ARKit) && !targetEnvironment(simulator)
            GymWalkCamera(recorder: r, finish: $finish) { scanned in
                room = scanned
                roomDone = true
            }
            .ignoresSafeArea()
            #else
            Color.black.ignoresSafeArea()
            #endif
            VStack(spacing: 10) {
                HStack {
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        let s: Int = Int(t.date.timeIntervalSince(r.started))
                        let clock: String = String(format: "REC %02d:%02d", s / 60, s % 60)
                        Label(clock, systemImage: "record.circle.fill")
                            .font(Theme.label(14)).monospacedDigit()
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0xFF2D55)))
                    }
                    Spacer()
                    Text("\(r.walk.count) \(r.walk.count == 1 ? "machine" : "machines")")
                        .font(Theme.label(14)).monospacedDigit()
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.55)))
                        .accessibilityIdentifier("walk.count")
                    Button { onCancel() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .heavy))
                            .frame(width: 34, height: 34).background(Circle().fill(.black.opacity(0.55)))
                    }
                    .accessibilityLabel("Close")
                }
                Text(r.walk.count == 0 ? "Start at the entrance. Walk slowly, phone up, and film every corner." : "Keep walking. Film each area once.")
                    .font(Theme.label(13)).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(.black.opacity(0.55)))
                Spacer()
                HStack(alignment: .bottom) {
                    if let notice = r.notice {
                        Label(notice, systemImage: "exclamationmark.circle.fill").font(.footnote.weight(.bold)).foregroundStyle(.yellow)
                            .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.6)))
                    }
                    Spacer()
                    GymWalkMiniMap(walk: r.walk, here: r.here).frame(width: 140, height: 110)
                }
                ForEach(r.walk.byZone.suffix(2), id: \.zone) { z in
                    GymWalkTile(zone: z.zone, items: z.items, count: z.count)
                }
                Button {
                    finish = true
                    r.stop()
                } label: {
                    Label(finish ? "Reading the last frames…" : "Stop & review map", systemImage: finish ? "hourglass" : "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(LimeButtonStyle())
                .disabled(finish)
                .accessibilityIdentifier("walk.stop")
            }
            .foregroundStyle(.white)
            .padding(16)
        }
        .onChange(of: finish && r.settled && (roomDone || !RoomScan.supported)) { _, ready in
            guard ready else { return }
            review = r.walk.layout(room: room, base: base)
        }
        // Filming without touching the screen: no auto-lock (#1180).
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // The room scan has 20 s to finish; then the plan goes on without its walls (#1180).
        .task(id: finish) {
            guard finish, RoomScan.supported else { return }
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            roomDone = true
        }
    }
}

/// Category tile: icon left, name + items, big count right (Explore card look).
struct GymWalkTile: View {
    let zone: GymZone
    let items: [Equipment]
    let count: Int

    var body: some View {
        let z: GymLayout.Zone? = GymLayout.starter.zone(id: zone.rawValue)
        let names: [String] = items.prefix(3).map(\.label)
        let more: String = items.count > 3 ? "…" : ""
        let line: String = names.joined(separator: ", ") + more
        let fill: LinearGradient = z?.gradient ?? GymLayout.Zone.starterGradient
        HStack(spacing: 12) {
            Image(systemName: items.first?.symbol ?? "dumbbell.fill")
                .font(.system(size: 20, weight: .bold))
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.22)))
            VStack(alignment: .leading, spacing: 2) {
                Text(z?.name ?? zone.label).font(.system(size: 16, weight: .heavy, design: .rounded))
                Text(line)
                    .font(.caption.weight(.semibold)).opacity(0.88).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text("\(count)").font(Theme.display(30)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(fill))
    }
}

/// Live mini map: machines found so far (category colours) and the phone as a lime arrow.
struct GymWalkMiniMap: View {
    let walk: WalkScan
    let here: (x: Double, z: Double, heading: Double)?

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(GymFloor.floorColor))
            var xs = walk.spots.map(\.x), zs = walk.spots.map(\.z)
            if let here { xs.append(here.x); zs.append(here.z) }
            guard let a = xs.min(), let b = xs.max(), let c = zs.min(), let d = zs.max() else { return }
            let span: Double = max(b - a, d - c, 4) + 2
            let s: CGFloat = min(size.width, size.height) / CGFloat(span)
            let midX = CGFloat((a + b) / 2), midZ = CGFloat((c + d) / 2)
            let ox: CGFloat = size.width / 2 - midX * s
            let oy: CGFloat = size.height / 2 - midZ * s
            let pt = { (x: Double, z: Double) -> CGPoint in CGPoint(x: ox + CGFloat(x) * s, y: oy + CGFloat(z) * s) }
            for spot in walk.spots {
                let p = pt(spot.x, spot.z)
                let colors: [Color] = GymLayout.starter.zone(id: spot.item.zone.rawValue)?.colors ?? [.white]
                let box = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                ctx.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(colors[0]))
            }
            if let here {
                let p = pt(here.x, here.z)
                var tri = Path()
                tri.move(to: CGPoint(x: 9, y: 0)); tri.addLine(to: CGPoint(x: -6, y: -6)); tri.addLine(to: CGPoint(x: -6, y: 6)); tri.closeSubpath()
                let turn = CGAffineTransform(rotationAngle: CGFloat(here.heading))
                let move = CGAffineTransform(translationX: p.x, y: p.y)
                ctx.fill(tri.applying(turn.concatenating(move)), with: .color(Theme.lime))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 2))
        .accessibilityLabel("\(walk.count) machines on the map so far")
    }
}

/// After the walk: the plan with every machine, size and counts; Save keeps it.
struct GymWalkReview: View {
    let layout: GymLayout
    let found: [Equipment]
    var missed = 0
    let onSave: () -> Void
    let onAgain: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    GymMiniMap(layout: layout, labels: true)
                        .frame(maxWidth: 420)
                    if missed > 0 {
                        Label("Part of the walk couldn't be read. Some machines may be missing.", systemImage: "exclamationmark.circle.fill")
                            .font(.footnote.weight(.bold)).foregroundStyle(.yellow)
                    }
                    if let m = layout.sizeM {
                        tile("Room", "Walls and entrance", "\(Int(m.x.rounded()))×\(Int(m.y.rounded())) m", "ruler.fill",
                             [Color(hex: 0x00C6FF), Color(hex: 0x0072FF)])
                    }
                    tile("Placed", "Drag zones on Gym map to fine-tune", "\(layout.machines?.count ?? 0)", "mappin.and.ellipse",
                         [Color(hex: 0xFF5F6D), Color(hex: 0xFFC371)])
                    ForEach(layout.zones.filter { $0.rect != nil }) { z in
                        let n = layout.machines?.filter { $0.item.zone.rawValue == z.id }.count ?? 0
                        if n > 0, let zone = GymZone(rawValue: z.id) {
                            GymWalkTile(zone: zone, items: z.items, count: n)
                        }
                    }
                    Button("Film again", systemImage: "arrow.counterclockwise", action: onAgain).font(.footnote.bold()).padding(.top, 4)
                }
                .padding(16)
            }
            .readableWidth()
            .safeAreaInset(edge: .bottom) {
                Button(action: onSave) { Text("Save gym map").frame(maxWidth: .infinity) }
                    .buttonStyle(LimeButtonStyle())
                    .disabled(layout.machines == nil)
                    .padding(16)
                    .accessibilityIdentifier("walk.save")
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Your gym, scanned")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { onCancel() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
        }
    }

    private func tile(_ title: String, _ sub: String, _ big: String, _ icon: String, _ colors: [Color]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 20, weight: .bold))
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.22)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .heavy, design: .rounded))
                Text(sub).font(.caption.weight(.semibold)).opacity(0.88)
            }
            Spacer(minLength: 0)
            Text(big).font(Theme.display(28)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
    }
}

#if canImport(ARKit) && !targetEnvironment(simulator)
/// Camera with world tracking. LiDAR iPhones: a RoomPlan capture view (its ARSession gives the frames) that also
/// measures the room; others: a plain AR view. Frames are polled twice a second.
private struct GymWalkCamera: UIViewRepresentable {
    let recorder: GymWalkRecorder
    @Binding var finish: Bool
    let onRoom: (WalkScan.Room?) -> Void

    func makeUIView(context: Context) -> UIView {
        let c = context.coordinator
        #if canImport(RoomPlan)
        if RoomScan.supported {
            let v = RoomCaptureView(frame: .zero)
            v.delegate = c
            v.captureSession.run(configuration: RoomCaptureSession.Configuration())
            c.session = v.captureSession.arSession
            c.room = v
            c.startPolling()
            return v
        }
        #endif
        let v = ARSCNView(frame: .zero)
        v.automaticallyUpdatesLighting = false
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        v.session.run(config)
        c.session = v.session
        c.startPolling()
        return v
    }

    func updateUIView(_: UIView, context: Context) {
        let c = context.coordinator
        guard finish, !c.stopped else { return }
        c.stopped = true
        c.timer?.invalidate()
        #if canImport(RoomPlan)
        if let room = c.room as? RoomCaptureView {
            room.captureSession.stop()
            return
        }
        #endif
        c.session?.pause()
    }

    static func dismantleUIView(_: UIView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
        guard !coordinator.stopped else { return }
        #if canImport(RoomPlan)
        if let room = coordinator.room as? RoomCaptureView { room.captureSession.stop(); return }
        #endif
        coordinator.session?.pause()
    }

    func makeCoordinator() -> Coordinator { Coordinator(recorder: recorder, onRoom: onRoom) }

    @objc(MWGymWalkCoordinator)
    final class Coordinator: NSObject {
        let recorder: GymWalkRecorder
        let onRoom: (WalkScan.Room?) -> Void
        var session: ARSession?
        var room: UIView?
        var timer: Timer?
        var stopped = false
        private let ci = CIContext()
        private var lastFrame: TimeInterval = 0
        private var lastGood = Date()

        init(recorder: GymWalkRecorder, onRoom: @escaping (WalkScan.Room?) -> Void) {
            self.recorder = recorder
            self.onRoom = onRoom
        }

        required init?(coder _: NSCoder) { nil }
        func encode(with _: NSCoder) {}

        @MainActor func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        }

        @MainActor private func poll() {
            guard let frame = session?.currentFrame, frame.timestamp != lastFrame, case .normal = frame.camera.trackingState else {
                // The room scan can end by itself in a big gym, or the camera gets covered: say so (#1180).
                if Date().timeIntervalSince(lastGood) > 6 { recorder.notice = "The camera isn't following. Move slowly, or stop and review." }
                return
            }
            lastFrame = frame.timestamp
            lastGood = Date()
            let t = frame.camera.transform
            let pos = t.columns.3, fwd = -t.columns.2
            let heading = Double(atan2(fwd.z, fwd.x))
            recorder.offer(x: Double(pos.x), z: Double(pos.z), heading: heading) { self.jpeg(frame.capturedImage) }
        }

        /// Camera image upright (portrait), longest side 960 px, JPEG under 400 KB.
        private func jpeg(_ buffer: CVPixelBuffer) -> Data? {
            var img = CIImage(cvPixelBuffer: buffer).oriented(.right)
            let scale = 960 / max(img.extent.width, img.extent.height)
            img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cg = ci.createCGImage(img, from: img.extent) else { return nil }
            let ui = UIImage(cgImage: cg)
            for q in [0.6, 0.45, 0.3] as [CGFloat] {
                if let d = ui.jpegData(compressionQuality: q), d.count < 390_000 { return d }
            }
            return nil
        }
    }
}

#if canImport(RoomPlan)
extension GymWalkCamera.Coordinator: RoomCaptureViewDelegate {
    func captureView(shouldPresent _: CapturedRoomData, error _: Error?) -> Bool { true }

    func captureView(didPresent room: CapturedRoom, error: Error?) {
        onRoom(error == nil ? Self.bounds(room) : nil)
    }

    /// Walls' extent and the first door (or opening) in world metres, same frame as the walk.
    static func bounds(_ room: CapturedRoom) -> WalkScan.Room? {
        var xs: [Double] = [], zs: [Double] = []
        for w in room.walls {
            let c = w.transform.columns.3, d = w.transform.columns.0
            let half = w.dimensions.x / 2
            xs += [Double(c.x - d.x * half), Double(c.x + d.x * half)]
            zs += [Double(c.z - d.z * half), Double(c.z + d.z * half)]
        }
        guard let a = xs.min(), let b = xs.max(), let c = zs.min(), let d = zs.max(), b - a > 1, d - c > 1 else { return nil }
        let door = (room.doors.first ?? room.openings.first).map { s in
            (x: Double(s.transform.columns.3.x), z: Double(s.transform.columns.3.z))
        }
        return WalkScan.Room(minX: a, maxX: b, minZ: c, maxZ: d, door: door)
    }
}
#endif
#endif
