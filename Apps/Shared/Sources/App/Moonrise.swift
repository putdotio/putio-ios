#if os(iOS) || os(tvOS)
  import PutioCore
  import SwiftUI

  struct MoonriseLaunch: ViewModifier {
    let title: String
    let session: PutioSessionState
    let interrupted: Bool
    var navigating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var playing = true

    private var skip: Bool {
      if interrupted || navigating || reduceMotion || scenePhase == .background { return true }
      switch session {
      case .unknown, .signedOut(nil), .signedIn, .signedInUnconfirmed, .authenticating: return false
      case .signedOut, .signingOut: return true
      }
    }

    func body(content: Content) -> some View {
      let restoring = session == .unknown && !interrupted
      let animate = playing && !skip
      let covered = restoring || animate
      content
        .disabled(covered)
        .accessibilityHidden(covered)
        .overlay {
          if covered {
            Moonrise(title: title, staticFrame: !animate, restoring: restoring) {
              playing = false
            }
            .accessibilityHidden(!restoring)
          }
        }
        .onChange(of: skip, initial: true) { _, skip in
          if skip { playing = false }
        }
    }
  }

  struct Moonrise: View {
    let title: String
    var staticFrame = false
    var restoring = true
    var onFinished: () -> Void = {}
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var reduced: Bool { reduceMotion || staticFrame }
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var start: Date?
    @State private var slow = false

    var body: some View {
      TimelineView(.animation(paused: reduced || scenePhase != .active)) { tick in
        let elapsed = reduced ? 3.2 : max(0, tick.date.timeIntervalSince(start ?? tick.date))
        Canvas { context, size in
          let factor = size.width / 350
          guard factor > 0 else { return }
          context.scaleBy(x: factor, y: factor)
          MoonriseFrame(time: elapsed, height: size.height / factor, regular: sizeClass == .regular)
            .draw(in: context)
        }
        .onChange(of: tick.date) { _, date in
          if start == nil && scenePhase == .active && !reduced { start = date }
        }
        .onChange(of: elapsed >= 2.3) { _, finished in
          if finished { onFinished() }
        }
      }
      .background(Color("MoonriseBackground"))
      .ignoresSafeArea()
      .accessibilityHidden(true)
      .overlay(alignment: .bottom) {
        VStack {
          if slow && restoring && !reduceMotion { ProgressView().tint(.white) }
          Text(verbatim: title)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .opacity(slow && restoring ? 1 : 0)
        }
        .padding()
        .background(
          .black.opacity(slow && restoring ? 0.72 : 0), in: RoundedRectangle(cornerRadius: 16)
        )
        .padding()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isStaticText)
      }
      .task {
        do {
          try await Task.sleep(for: .seconds(1.5))
          slow = true
        } catch {}
      }
    }
  }

  private struct MoonriseFrame {
    private enum Artwork: String {
      case blueprint, starfield, charcoal
    }
    private static let artwork =
      Artwork(
        rawValue: (Bundle.main.object(forInfoDictionaryKey: "PutioArtwork") as? String)?
          .lowercased() ?? "") ?? .charcoal
    let time: Double
    let height: Double
    let regular: Bool
    #if os(tvOS)
      private let width = 143.0
      private let ship = 48.0
    #else
      private var width: Double { regular ? 190 : 224 }
      private let ship = 85.0
    #endif
    private var scale: Double { width / 376 }
    private var x: Double { (350 - width) / 2 }
    private var y: Double { (height - 112 * scale) / 2 }
    private let yellow = Color(red: 253 / 255, green: 206 / 255, blue: 69 / 255)

    private func clamp(_ n: Double) -> Double { min(1, max(0, n)) }
    private func out(_ n: Double) -> Double { 1 - pow(1 - clamp(n), 3) }
    private func smooth(_ n: Double) -> Double { pow(clamp(n), 2) * (3 - 2 * clamp(n)) }
    private func noise(_ n: Double) -> Double {
      abs(sin(n * 937.47) * 9781.43).truncatingRemainder(dividingBy: 1)
    }

    private func spark(_ c: GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ color: Color)
    {
      c.fill(Path(CGRect(x: x - r, y: y - r / 4, width: r * 2, height: r / 2)), with: .color(color))
      c.fill(Path(CGRect(x: x - r / 4, y: y - r, width: r / 2, height: r * 2)), with: .color(color))
    }

    func draw(in context: GraphicsContext) {
      let blueprint = Self.artwork == .blueprint
      var logo = context.resolve(
        Image("MoonriseLogo").renderingMode(blueprint ? .template : .original))
      if blueprint { logo.shading = .color(.white) }
      let frame = CGRect(x: x, y: y, width: width, height: 112 * scale)
      func part(
        _ left: Double, _ top: Double, _ w: Double, _ h: Double, _ dx: Double = 0, _ dy: Double = 0,
        _ opacity: Double = 1
      ) {
        guard opacity > 0 && w > 0 else { return }
        var c = context
        c.opacity = opacity
        c.translateBy(x: dx, y: dy)
        c.clip(
          to: Path(
            CGRect(x: x + left * scale, y: y + top * scale, width: w * scale, height: h * scale)),
          style: FillStyle(antialiased: false))
        c.draw(logo, in: frame)
      }
      switch Self.artwork {
      case .blueprint:
        penPlotter(context, part)
      case .starfield:
        encounter(context, part)
      case .charcoal:
        pixelDrop(context, part)
      }
    }

    private typealias Part = (Double, Double, Double, Double, Double, Double, Double) -> Void

    private func pixelDrop(_ c: GraphicsContext, _ part: Part) {
      if time >= 1.32 { return part(0, 0, 376, 112, 0, 0, 1) }
      part(0, 0, 376, 112, 0, 0, 0.13)
      let bounds = [0.0, 82, 162, 223, 255, 295, 376]
      for i in 0..<6 {
        let start = bounds[i]
        let w = bounds[i + 1] - start
        if i == 3 {
          part(start, 0, w, 60, 0, -(1 - out((time - 0.11) / 0.4)) * 36, 1)
          continue
        }
        let u = (time - Double(i) * 0.055) / 0.43
        if u >= 1.1 {
          part(start, 0, w, 112, 0, 0, 1)
          continue
        }
        let bounce = sin(clamp((u - 0.65) / 0.45) * .pi) * 5
        for row in stride(from: 0.0, to: 112, by: 14) {
          for col in stride(from: 0.0, to: w, by: 14) {
            let f = out(u * 1.45 - noise(col * 7 + row) * 0.35)
            let dx = (noise(col + row) * 2 - 1) * 24 * (1 - f)
            let dy = -(1 - f) * (32 + noise(col * 9 + row) * 65) - bounce
            part(start + col, row, min(14, w - col), 14, dx, dy, f)
          }
        }
      }
      let u = clamp((time - 0.05) / 0.78)
      let px = x + (8 + 231 * u) * scale
      let py = y + 76 * scale - (1 - u) * 24 - abs(sin(.pi * 3 * u)) * (1 - u * 0.7) * 64
      if u < 1 {
        c.fill(Path(CGRect(x: px - 5, y: py - 5, width: 10, height: 10)), with: .color(yellow))
      } else {
        part(223, 60, 32, 52, 0, 0, 1)
        let f = out((time - 0.83) / 0.4)
        for i in 0..<8 {
          let angle = Double(i) * 0.785
          spark(c, px + cos(angle) * 22 * f, py + sin(angle) * 22 * f, 3 * (1 - f), yellow)
        }
      }
    }

    private func encounter(_ c: GraphicsContext, _ part: Part) {
      for top in stride(from: -350.0, to: height, by: 350) {
        c.draw(Image("MoonriseStars"), in: CGRect(x: 0, y: top + time * 2, width: 350, height: 350))
      }
      for i in 0..<20 {
        let top = noise(Double(i + 7)) * height
        if abs(top - height / 2) > width * 0.18 {
          spark(
            c, noise(Double(i + 12)) * 350, top, 1.9 + 1.6 * sin(time * 3 + Double(i)),
            i % 3 == 0 ? yellow : .white)
        }
      }
      let moon = min(420, height * 0.74)
      c.draw(
        Image("MoonriseMoon"),
        in: CGRect(
          x: -moon * 0.4, y: height - moon * (0.17 + 0.29 * out(time / 0.9)), width: moon,
          height: moon))
      let dotX = x + 273 * scale
      let dotY = y + 28 * scale
      let lift = smooth((time - 0.48) / 0.44) - smooth((time - 1.13) / 0.34)
      let drift = smooth((time - 1.6) / 0.7)
      let approach = 1 - out(time / 0.56)
      let sx = dotX + approach * 170 + drift * (16 + sin(time * 3) * 6)
      let sy = height * 0.255 + sin(time * 4) * 3
      let beam = clamp((time - 0.36) * 9) * clamp((1.56 - time) * 8)
      if beam > 0 {
        var light = c
        light.opacity = beam
        let color = Color(red: 1, green: 220 / 255, blue: 123 / 255)
        var cone = Path()
        cone.move(to: CGPoint(x: sx - 4, y: sy))
        cone.addLine(to: CGPoint(x: dotX - 15, y: dotY + 4))
        cone.addLine(to: CGPoint(x: dotX + 15, y: dotY + 4))
        cone.addLine(to: CGPoint(x: sx + 4, y: sy))
        light.fill(
          cone,
          with: .linearGradient(
            Gradient(colors: [color.opacity(0.6), color.opacity(16 / 255)]),
            startPoint: CGPoint(x: sx, y: sy), endPoint: CGPoint(x: sx, y: dotY)))
        for j in 0..<6 {
          let progress = (Double(j) / 6 + 2 - time * 0.84).truncatingRemainder(dividingBy: 1)
          spark(light, dotX + sin(Double(j) * 4) * 5, sy + (dotY - sy) * progress, 1.4, .white)
        }
      }
      part(0, 0, 255, 112, 0, 0, 1)
      part(255, 46, 40, 66, 0, 0, 1)
      part(295, 0, 81, 112, 0, 0, 1)
      part(255, 0, 40, 46, 0, (sy + ship * 0.23 - dotY) * lift, 1)
      var saucer = c
      saucer.translateBy(x: sx, y: sy)
      saucer.rotate(by: .radians(-approach * 0.38 + sin(time * 3) * 0.045))
      saucer.draw(
        Image("MoonriseShip"),
        in: CGRect(x: -ship / 2, y: -ship * 0.23, width: ship, height: ship * 0.46))
    }

    private func penPlotter(_ c: GraphicsContext, _ part: Part) {
      func line(
        _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ alpha: Double,
        _ grid: Bool = false, _ dashed: Bool = false
      ) {
        var path = Path()
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
        c.stroke(
          path, with: .color(.white.opacity(alpha)),
          style: StrokeStyle(lineWidth: grid ? 0.7 : 1, dash: dashed ? [4, 4] : []))
      }
      let grid = out(time / 0.55)
      for i in -20...20 {
        let alpha = Double(i % 4 == 0 ? 68 : 34) / 255
        let a = 175 + Double(i) * 20
        let b = height / 2 + Double(i) * 20
        line(a, height / 2 * (1 - grid), a, height / 2 * (1 + grid), alpha, true)
        line(175 * (1 - grid), b, 175 * (1 + grid), b, alpha, true)
      }
      let trace = smooth(time / 0.95)
      part(0, 0, 376, 112, 0, 0, 0.17)
      part(0, 0, 376 * trace, 112, 0, 0, 1)
      guard time < 1.38 else { return }
      let fade = clamp((1.38 - time) * 3)
      let px = x + width * trace
      let py = y + (56 + 35 * sin(38 * trace)) * scale
      for v in [y + 16 * scale, y + 96 * scale] { line(0, v, 350, v, fade * 0.6, false, true) }
      for v in [x, x + width] { line(v, 0, v, height, fade * 0.6, false, true) }
      line(px, 0, px, height, fade * 170 / 255)
      line(0, py, 350, py, fade * 136 / 255)
      c.stroke(
        Path(ellipseIn: CGRect(x: px - 7, y: py - 7, width: 14, height: 14)),
        with: .color(.white.opacity(fade)))
      spark(c, px, py, 4, .white.opacity(fade))
    }
  }
#endif
