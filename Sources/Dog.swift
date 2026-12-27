import SwiftUI

/// The little guy: the fluffy purple dog from the app icon, drawn flat so it stays clear at notch size. He acts out
/// what the busiest chat is doing, with one small prop beside him. Everything he does is a short move followed by a
/// still pose, so an idle Buddy draws nothing. With Reduce Motion on, only the still poses change.
struct Guy: View {
    let mood: Mood
    var work = Work.thinking
    /// His height; with the space for the prop he is half as wide again.
    let size: CGFloat
    /// Goes up when a chat needs you: he taps the notch.
    var nudge = 0
    var celebration = Store.Celebration()
    /// You are looking at the list, so he wakes up.
    var watched = false

    /// Idle for this long and he dozes off.
    static let sleepAfter: TimeInterval = 60

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pose: Work
    @State private var poseChanged = Date.distantPast
    @State private var dozing: Bool
    @State private var blink = false
    /// -1...1: what a pose moves with (eyes over a page, one paw and then the other, the magnifying glass).
    @State private var beat: CGFloat = 0
    @State private var lift: CGFloat = 0
    @State private var tap = false
    @State private var perk = false
    @State private var burst: CGFloat = 1

    init(mood: Mood, work: Work = .thinking, size: CGFloat, nudge: Int = 0,
         celebration: Store.Celebration = .init(), watched: Bool = false, asleep: Bool = false) {
        self.mood = mood
        self.work = work
        self.size = size
        self.nudge = nudge
        self.celebration = celebration
        self.watched = watched
        _pose = State(initialValue: work)
        _dozing = State(initialValue: asleep)
    }

    private let fur = Color(red: 0.64, green: 0.50, blue: 0.90)
    private let furShade = Color(red: 0.50, green: 0.36, blue: 0.80)
    private let light = Color(red: 0.88, green: 0.81, blue: 0.98)
    private let ink = Color(red: 0.13, green: 0.09, blue: 0.20)
    private let paper = Color(red: 0.96, green: 0.93, blue: 1)

    /// What he shows: a chat that just finished gets a moment even while others work, but never over one that needs you.
    private var face: Mood { cheering && mood != .attention ? .done : mood }
    @State private var cheering = false
    static let cheer: TimeInterval = 2.4

    private var asleep: Bool { mood == .idle && dozing && !watched }
    private var u: CGFloat { size / 100 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            head
                .rotationEffect(.degrees(asleep ? -6 : face == .attention ? -4 : 0), anchor: .bottom)
                .scaleEffect(x: asleep ? 1.04 : 1, y: asleep ? 0.8 : 1, anchor: .bottom)
                .offset(y: -lift * size * 0.12)
            prop
        }
        .frame(width: size * 1.5, height: size, alignment: .topLeading)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: pose)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: face)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: asleep)
        .task(id: work) { await takeUp(work) }
        .task(id: mood) { await doze() }
        .task(id: "\(mood.rawValue)-\(pose)-\(reduceMotion)") { await act() }
        .task(id: nudge) { await tapNotch() }
        .task(id: celebration) { await celebrate() }
    }

    // MARK: Drawing

    private var head: some View {
        let s = size
        let look = lookOffset
        return ZStack {
            ear
            ear.scaleEffect(x: -1)
            Coat().fill(LinearGradient(colors: [fur, furShade], startPoint: .top, endPoint: .bottom))
            brow.position(x: s * 0.31, y: s * 0.41)
            brow.scaleEffect(x: -1).position(x: s * 0.69, y: s * 0.41)
            Muzzle().fill(light)
            if face == .done { Tongue().fill(Color(red: 0.98, green: 0.47, blue: 0.58)) }
            Smile().stroke(ink, style: StrokeStyle(lineWidth: s * 0.03, lineCap: .round))
            Ellipse().fill(ink)
                .frame(width: s * 0.18, height: s * 0.124)
                .position(x: s * 0.5, y: s * 0.69)
            eye.position(x: s * (0.32 + look.x), y: s * (0.53 + look.y))
            eye.position(x: s * (0.68 + look.x), y: s * (0.53 + look.y))
        }
        .frame(width: s, height: s)
    }

    /// Toward whatever he is busy with, moving with the beat.
    private var lookOffset: (x: CGFloat, y: CGFloat) {
        switch face {
        case .working:
            switch pose {
            case .thinking: return (beat * 0.03, 0)
            case .reading: return (0.03 + beat * 0.025, 0.035)
            case .typing: return (0.02, 0.045)
            case .searching: return (0.035 + beat * 0.02, 0)
            case .running: return (0.045, 0)
            case .helpers: return (0.045, 0.02)
            }
        case .paused: return (0, 0.03)
        case .idle, .done, .attention: return (0, 0)
        }
    }

    /// The left ear, with a darker inside. Down when he is stuck or asleep, up when something happens.
    private var ear: some View {
        ZStack {
            Ear().fill(fur)
            EarInside().fill(furShade)
        }
        .rotationEffect(.degrees(asleep || face == .paused ? -34 : 0), anchor: UnitPoint(x: 0.27, y: 0.36))
        .scaleEffect(y: perk ? 1.12 : 1, anchor: UnitPoint(x: 0.5, y: 0.4))
    }

    private var brow: some View {
        Ellipse().fill(light.opacity(0.75))
            .frame(width: size * 0.17, height: size * 0.092)
            .rotationEffect(.degrees(-16))
    }

    @ViewBuilder private var eye: some View {
        if face == .done {
            HappyEye().stroke(ink, style: StrokeStyle(lineWidth: size * 0.06, lineCap: .round))
                .frame(width: size * 0.15, height: size * 0.08)
        } else if asleep {
            HappyEye().stroke(ink, style: StrokeStyle(lineWidth: size * 0.06, lineCap: .round))
                .frame(width: size * 0.15, height: size * 0.07)
                .scaleEffect(y: -1)
        } else {
            let d = size * (face == .attention ? 0.16 : 0.13)
            Circle().fill(ink)
                .frame(width: d, height: d)
                .overlay(Circle().fill(.white).frame(width: d * 0.36, height: d * 0.36)
                    .offset(x: -d * 0.18, y: -d * 0.18))
                .scaleEffect(y: blink ? 0.12 : 1)
        }
    }

    /// One prop per pose, in the space right of his head.
    @ViewBuilder private var prop: some View {
        switch face {
        case .working:
            switch pose {
            case .thinking: EmptyView()
            case .reading: book.transition(.prop)
            case .typing: keyboard.transition(.prop)
            case .searching: glass.offset(x: beat * 5 * u, y: abs(beat) * -4 * u).transition(.prop)
            case .running: terminal.transition(.prop)
            case .helpers: helper.transition(.prop)
            }
        case .attention: arm.transition(.prop)
        case .done: sparkles.transition(.prop)
        case .paused: hourglass.transition(.prop)
        case .idle: if asleep { snore.transition(.opacity) }
        }
    }

    private func line(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width * u, lineCap: .round, lineJoin: .round) }

    private var book: some View {
        ZStack {
            Plan { p in
                p.move(to: .init(x: 94, y: 50))
                p.addQuadCurve(to: .init(x: 121, y: 50), control: .init(x: 108, y: 41))
                p.addQuadCurve(to: .init(x: 148, y: 50), control: .init(x: 134, y: 41))
                p.addLine(to: .init(x: 148, y: 88))
                p.addQuadCurve(to: .init(x: 121, y: 88), control: .init(x: 134, y: 79))
                p.addQuadCurve(to: .init(x: 94, y: 88), control: .init(x: 108, y: 79))
                p.closeSubpath()
            }.fill(paper)
            Plan { p in
                p.move(to: .init(x: 121, y: 50)); p.addLine(to: .init(x: 121, y: 88))
                for y in [58, 69] as [CGFloat] {
                    p.move(to: .init(x: 101, y: y)); p.addLine(to: .init(x: 113, y: y))
                    p.move(to: .init(x: 129, y: y)); p.addLine(to: .init(x: 141, y: y))
                }
            }.stroke(furShade, style: line(4))
        }
    }

    private var keyboard: some View {
        ZStack {
            Plan { $0.addRoundedRect(in: .init(x: 70, y: 82, width: 78, height: 17), cornerSize: .init(width: 6, height: 6)) }.fill(paper)
            Plan { p in p.move(to: .init(x: 90, y: 93)); p.addLine(to: .init(x: 128, y: 93)) }.stroke(furShade, style: line(4))
            paw.offset(x: 85 * u, y: (66 - max(0, beat) * 13) * u)
            paw.offset(x: 113 * u, y: (66 - max(0, -beat) * 13) * u)
        }
    }

    /// 20 by 22, from its own top left corner.
    private var paw: some View {
        ZStack {
            Plan { $0.addRoundedRect(in: .init(x: 0, y: 0, width: 20, height: 22), cornerSize: .init(width: 9, height: 9)) }.fill(fur)
            Plan { $0.addRoundedRect(in: .init(x: 0, y: 0, width: 20, height: 22), cornerSize: .init(width: 9, height: 9)) }.stroke(.black, lineWidth: 3 * u)
        }
    }

    private var glass: some View {
        ZStack {
            Plan { p in p.move(to: .init(x: 129, y: 66)); p.addLine(to: .init(x: 142, y: 82)) }.stroke(paper, style: line(11))
            Plan { $0.addEllipse(in: .init(x: 92, y: 26, width: 44, height: 44)) }.fill(Color(red: 0.10, green: 0.17, blue: 0.29))
            Plan { $0.addEllipse(in: .init(x: 92, y: 26, width: 44, height: 44)) }.stroke(paper, style: line(8))
        }
    }

    private var terminal: some View {
        ZStack {
            Plan { $0.addRoundedRect(in: .init(x: 95, y: 32, width: 52, height: 46), cornerSize: .init(width: 9, height: 9)) }.fill(Color(red: 0.06, green: 0.09, blue: 0.13))
            Plan { $0.addRoundedRect(in: .init(x: 95, y: 32, width: 52, height: 46), cornerSize: .init(width: 9, height: 9)) }.stroke(paper, style: line(5))
            Plan { p in p.move(to: .init(x: 105, y: 46)); p.addLine(to: .init(x: 114, y: 54)); p.addLine(to: .init(x: 105, y: 62)) }.stroke(.green, style: line(6))
            Plan { p in p.move(to: .init(x: 122, y: 63)); p.addLine(to: .init(x: 136, y: 63)) }.stroke(.green, style: line(6)).opacity(beat < 0 ? 0 : 1)
        }
    }

    private var helper: some View {
        head.scaleEffect(0.5, anchor: .topLeading)
            .offset(x: 98 * u, y: (48 - max(0, beat) * 10) * u)
            .brightness(-0.12)
    }

    /// His paw, raised to tap the edge of the notch, and orange marks where it lands.
    private var arm: some View {
        ZStack {
            ZStack {
                Plan { p in p.move(to: .init(x: 91, y: 84)); p.addLine(to: .init(x: 109, y: 62)) }.stroke(.black, style: line(24))
                Plan { $0.addEllipse(in: .init(x: 94, y: 33, width: 33, height: 33)) }.stroke(.black, style: line(6))
                Plan { p in p.move(to: .init(x: 91, y: 84)); p.addLine(to: .init(x: 109, y: 62)) }.stroke(furShade, style: line(18))
                Plan { $0.addEllipse(in: .init(x: 94, y: 33, width: 33, height: 33)) }.fill(fur)
                Plan { p in
                    p.move(to: .init(x: 106, y: 37)); p.addLine(to: .init(x: 106, y: 45))
                    p.move(to: .init(x: 116, y: 37)); p.addLine(to: .init(x: 116, y: 45))
                }.stroke(ink, style: line(4))
            }
            .offset(y: (tap ? -9 : 0) * u)
            Plan { p in
                p.move(to: .init(x: 111, y: 18)); p.addLine(to: .init(x: 111, y: 5))
                p.move(to: .init(x: 131, y: 25)); p.addLine(to: .init(x: 140, y: 15))
                p.move(to: .init(x: 138, y: 46)); p.addLine(to: .init(x: 147, y: 46))
            }.stroke(.orange, style: line(8))
        }
    }

    private var sparkles: some View {
        let gold = Color(red: 1, green: 0.88, blue: 0.53)
        return ZStack {
            star(121, 28, 17).fill(gold)
            star(139, 62, 11).fill(.green)
            star(112, 74, 8).fill(gold)
            if celebration.big, burst < 1 {
                star(104, 10, 8).fill(.green)
                star(146, 38, 8).fill(gold)
                star(130, 90, 7).fill(gold)
            }
        }
        .scaleEffect(burst, anchor: UnitPoint(x: 0.6, y: 0.6))
        .opacity(Double(min(1, burst * 1.6)))
    }

    private func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Plan {
        Plan { p in
            let c = CGPoint(x: x, y: y)
            p.move(to: .init(x: x, y: y - r))
            p.addQuadCurve(to: .init(x: x + r, y: y), control: c)
            p.addQuadCurve(to: .init(x: x, y: y + r), control: c)
            p.addQuadCurve(to: .init(x: x - r, y: y), control: c)
            p.addQuadCurve(to: .init(x: x, y: y - r), control: c)
        }
    }

    private var hourglass: some View {
        Plan { p in
            p.move(to: .init(x: 106, y: 28)); p.addLine(to: .init(x: 142, y: 28))
            p.move(to: .init(x: 106, y: 82)); p.addLine(to: .init(x: 142, y: 82))
            p.move(to: .init(x: 111, y: 28)); p.addCurve(to: .init(x: 111, y: 82), control1: .init(x: 111, y: 56), control2: .init(x: 154, y: 54))
            p.move(to: .init(x: 137, y: 28)); p.addCurve(to: .init(x: 137, y: 82), control1: .init(x: 137, y: 56), control2: .init(x: 94, y: 54))
        }.stroke(Color(red: 0.88, green: 0.35, blue: 0.96), style: line(7))
    }

    private var snore: some View {
        Plan { p in
            for (x, y, w) in [(104, 44, 15), (128, 18, 12)] as [(CGFloat, CGFloat, CGFloat)] {
                p.move(to: .init(x: x, y: y)); p.addLine(to: .init(x: x + w, y: y))
                p.addLine(to: .init(x: x, y: y + w * 1.1)); p.addLine(to: .init(x: x + w, y: y + w * 1.1))
            }
        }.stroke(light, style: line(6.5))
    }

    // MARK: Moving

    private func takeUp(_ new: Work) async {
        guard new != pose else { return }
        await pause(Work.wait(sinceLastChange: Date().timeIntervalSince(poseChanged)))
        guard !Task.isCancelled else { return }
        pose = new
        poseChanged = Date()
    }

    private func doze() async {
        guard mood == .idle else { dozing = false; return }
        guard !dozing else { return }
        await pause(Self.sleepAfter)
        if !Task.isCancelled { dozing = true }
    }

    /// The pose's own small move when he takes it up, then again now and then while the work goes on.
    private func act() async {
        beat = 0
        blink = false
        guard !reduceMotion, mood == .working else { return }
        await pause(0.35)
        while !Task.isCancelled {
            switch pose {
            case .thinking:
                await move(to: [-1, 1, 0], each: 0.45)
                await doBlink()
            case .reading: await move(to: [-1, 1, -1, 1, 0], each: 0.32)
            case .typing: await move(to: [1, -1, 1, -1, 1, -1, 0], each: 0.11)
            case .searching: await move(to: [-0.5, -1, -0.5, 0, 0.5, 1, 0.5, 0], each: 0.08)
            case .running: await move(to: [-1, 0, -1, 0], each: 0.4)
            case .helpers: await move(to: [0.6, 1, 0.6, 0, 0.6, 1, 0.6, 0], each: 0.05)
            }
            await pause(.random(in: 6...10))
        }
        beat = 0
    }

    /// In steps, not smoothly: at this size nobody sees the frames in between, and drawing them took 10% of a core.
    private func move(to beats: [CGFloat], each seconds: Double) async {
        for b in beats where !Task.isCancelled {
            beat = b
            await pause(seconds)
        }
    }

    /// Ears up, then two taps on the edge of the notch.
    private func tapNotch() async {
        tap = false
        guard nudge > 0, !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.1)) { perk = true; lift = 0.5 }
        await pause(0.1)
        for _ in 0..<2 {
            withAnimation(.easeIn(duration: 0.09)) { tap = true }
            await pause(0.09)
            withAnimation(.easeOut(duration: 0.12)) { tap = false }
            await pause(0.12)
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { perk = false; lift = 0 }
    }

    /// A hop and a few sparkles; one more hop after a long turn.
    private func celebrate() async {
        guard celebration.count > 0 else { return }
        cheering = true
        defer { cheering = false }
        guard !reduceMotion else { return await pause(Self.cheer) }
        burst = 0.01
        for _ in 0..<(celebration.big ? 2 : 1) {
            withAnimation(.easeOut(duration: 0.14)) { lift = 1; perk = true }
            await pause(0.14)
            withAnimation(.spring(response: 0.26, dampingFraction: 0.5)) { lift = 0; perk = false }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.55)) { burst = 0.99 }
            await pause(0.3)
        }
        lift = 0
        perk = false
        withAnimation(.easeOut(duration: 0.2)) { burst = 1 }
        await pause(Self.cheer - (celebration.big ? 0.88 : 0.44))
    }

    private func doBlink() async {
        blink = true
        await pause(0.12)
        blink = false
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

private extension AnyTransition {
    static var prop: AnyTransition { .scale(scale: 0.4, anchor: UnitPoint(x: 0.75, y: 0.7)).combined(with: .opacity) }
}

/// A drawing in hundredths of the dog's height, from the top left corner.
struct Plan: Shape {
    let draw: (inout Path) -> Void
    init(_ draw: @escaping (inout Path) -> Void) { self.draw = draw }

    func path(in r: CGRect) -> Path {
        var p = Path()
        draw(&p)
        return p.applying(CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: r.height / 100, y: r.height / 100))
    }
}

/// The edge of the notch below the screen's: down one side, along the bottom and up the other.
struct NotchEdge: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in full: CGRect) -> Path {
        let r = full.insetBy(dx: 1, dy: 1)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: full.minY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: full.minY), radius: radius)
        p.addLine(to: CGPoint(x: r.maxX, y: full.minY))
        return p
    }
}

/// A lit stretch of the notch's edge that ends at `head` (0...1 is the whole edge). It animates `head` itself:
/// animating the two ends of a `trim` moves them together, and the stretch stays empty.
struct LitEdge: Shape {
    var radius: CGFloat
    var head: CGFloat
    var length: CGFloat = 0.35
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(radius, head) }
        set { radius = newValue.first; head = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let from = max(0, head - length), to = min(1, head)
        guard from < to else { return Path() }
        return NotchEdge(radius: radius).path(in: rect).trimmedPath(from: from, to: to)
    }
}

/// An orange light that runs once along the notch when a chat needs you. With Reduce Motion the whole edge
/// lights for a moment instead.
struct EdgeLight: View {
    let nudge: Int
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var head: CGFloat = 0
    @State private var still = false

    var body: some View {
        LitEdge(radius: radius, head: still ? 1 : head, length: still ? 1 : 0.35)
            .stroke(.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .allowsHitTesting(false)
            .task(id: nudge) {
                head = 0
                still = false
                guard nudge > 0 else { return }
                if reduceMotion {
                    still = true
                    try? await Task.sleep(for: .seconds(1.2))
                    still = false
                } else {
                    try? await Task.sleep(for: .seconds(0.12))  // let the notch start to open first
                    withAnimation(.easeInOut(duration: 0.8)) { head = 1.35 }
                }
            }
    }
}
