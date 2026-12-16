import SpotterCore
import SwiftUI

/// What the picture measures: where skin falls on a round color graph, and how bright everything
/// is. Two cameras share the graphs while they're being compared. Looking never changes anything,
/// so these work while the picture is locked or the camera is live.
struct ColorGraphs: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let other: CameraConfig?
    /// The picture is locked or busy, so nothing can be fixed.
    let locked: Bool

    static let otherColor = Color(red: 0.35, green: 0.78, blue: 1)

    var body: some View {
        let mine = model.colorReadings[camera.id], theirs = other.flatMap { model.colorReadings[$0.id] }
        PageSection("Skin tone and light") {
            if let mine {
                if let other {
                    HStack(spacing: 14) { key(camera.name, Palette.accent); key(other.name, Self.otherColor) }
                }
                HStack(alignment: .top, spacing: 12) {
                    ColorWheelGraph(mine: mine, theirs: theirs, comparing: other != nil).frame(width: 136, height: 136)
                    VStack(alignment: .leading, spacing: 8) {
                        skin(mine)
                        if let other, let theirs { compared(mine, theirs, other) }
                        Button("Fix skin tone") { Task { await model.fixSkinTone(camera.id) } }
                            .disabled(locked || model.isLive(camera.id) || mine.skinFixRefusal != nil)
                            .help("Spotter adjusts red and blue, watching the face, until its skin is a natural color. Use it under the normal white lights.")
                    }
                }
                if case .coloredLight = mine.face?.skin.verdict, let why = mine.skinFixRefusal {
                    Text(why).font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
                LightGraph(mine: mine, theirs: theirs).frame(height: 64)
                HStack {
                    Text("Dark")
                    Spacer()
                    Text("Bright")
                }
                .font(.caption2).foregroundStyle(Palette.muted)
                Text(mine.lightWords).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("The graphs show up when there's a picture.").font(.callout).foregroundStyle(Palette.muted)
            }
        }
        .task(id: camera.id) { await model.watchColors(camera.id) }
        .task(id: other?.id) { if let other { await model.watchColors(other.id) } }
    }

    private func key(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) { Circle().fill(color).frame(width: 8, height: 8); Text(name).lineLimit(1) }.font(.caption)
    }

    private func skin(_ r: ColorReading) -> some View {
        let natural = r.face?.skin.verdict == .natural
        return Label(r.skinWords, systemImage: natural ? "checkmark.circle.fill" : r.face == nil ? "person.crop.circle.dashed" : "circle.lefthalf.filled")
            .font(.callout)
            .foregroundStyle(natural ? Palette.preview : r.face == nil ? Palette.muted : .white)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func compared(_ mine: ColorReading, _ theirs: ColorReading, _ other: CameraConfig) -> some View {
        if mine.face != nil, let face = theirs.face {
            let words = face.skin.verdict.words
            Text("\(other.name): \(words.prefix(1).lowercased() + words.dropFirst())").font(.caption).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Every color in the picture on a circle: direction is which color, distance is how strong.
struct ColorWheelGraph: View {
    let mine: ColorReading
    let theirs: ColorReading?
    let comparing: Bool

    private static let ring: AngularGradient = {
        // Gradients go clockwise, the graph the other way.
        let stops = (0...36).map { i -> Gradient.Stop in
            let t = Double(i) / 36
            return .init(color: color(angle: 360 * (1 - t)), location: t)
        }
        return AngularGradient(stops: stops, center: .center)
    }()

    static func color(angle: Double, strength: Double = 0.45) -> Color {
        let p = ColorPlace(angle: angle, strength: strength)
        let r = 1 + 1.5748 * p.y, b = 1 + 1.8556 * p.x, g = (1 - 0.2126 * r - 0.0722 * b) / 0.7152
        let top = max(r, g, b)
        return Color(red: max(0, r / top), green: max(0, g / top), blue: max(0, b / top))
    }

    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.5))
            GeometryReader { geo in
                let size = geo.size.width
                if let theirs, let image = Self.dots(theirs, tint: ColorGraphs.otherColor) { dots(image) }
                if let image = Self.dots(mine, tint: comparing ? Palette.accent : nil) { dots(image) }
                Canvas { context, _ in
                    let middle = CGPoint(x: size / 2, y: size / 2)
                    func at(_ p: ColorPlace) -> CGPoint {
                        let out = min(p.strength, ColorPlace.edge) / ColorPlace.edge * size / 2, a = p.angle * .pi / 180
                        return CGPoint(x: middle.x + cos(a) * out, y: middle.y - sin(a) * out)
                    }
                    // Where natural skin falls.
                    var band = Path()
                    band.move(to: middle)
                    for a in stride(from: SkinTone.natural.lowerBound, through: SkinTone.natural.upperBound, by: 2) {
                        band.addLine(to: at(ColorPlace(angle: a, strength: ColorPlace.edge)))
                    }
                    band.closeSubpath()
                    context.fill(band, with: .color(.white.opacity(0.12)))
                    var line = Path()
                    line.move(to: middle)
                    line.addLine(to: at(ColorPlace(angle: SkinTone.line, strength: ColorPlace.edge)))
                    context.stroke(line, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                    func face(_ f: FaceReading?, _ color: Color) {
                        guard let f else { return }
                        let p = at(f.skin.place), r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                        context.fill(Path(ellipseIn: r), with: .color(color))
                        context.stroke(Path(ellipseIn: r), with: .color(.black), lineWidth: 1.5)
                        context.stroke(Path(ellipseIn: r.insetBy(dx: -1.5, dy: -1.5)), with: .color(.white), lineWidth: 1)
                    }
                    face(theirs?.face, ColorGraphs.otherColor)
                    face(mine.face, Palette.accent)
                }
            }
            .clipShape(Circle())
            .padding(5)
            Circle().strokeBorder(Self.ring, lineWidth: 4)
        }
        .help("Every color in the picture. Gray is in the middle and strong colors are near the edge. The dot is the face, and natural skin of every shade falls in the light band.")
        .accessibilityElement()
        .accessibilityLabel("Skin tone graph")
        .accessibilityValue(mine.skinWords)
    }

    private func dots(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.medium)
    }

    /// The colors as a small see-through picture: in their own color, or all in `tint`.
    private static func dots(_ r: ColorReading, tint: Color?) -> CGImage? {
        let side = ColorReading.colorSide
        let one = tint.map { NSColor($0).usingColorSpace(.sRGB) ?? .white }
        var px = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<side * side where r.colors[i] > 0 {
            let alpha = min(1, 0.25 + r.colors[i])
            var c = (1.0, 1.0, 1.0)
            if let one { c = (one.redComponent, one.greenComponent, one.blueComponent) } else {
                let y = (1 - (Double(i / side) + 0.5) / Double(side) * 2) * ColorPlace.edge
                let x = ((Double(i % side) + 0.5) / Double(side) * 2 - 1) * ColorPlace.edge
                let red = 1 + 1.5748 * y, blue = 1 + 1.8556 * x, green = (1 - 0.2126 * red - 0.0722 * blue) / 0.7152
                let top = max(red, green, blue)
                c = (max(0, red / top), max(0, green / top), max(0, blue / top))
            }
            px[i * 4] = UInt8(c.0 * alpha * 255); px[i * 4 + 1] = UInt8(c.1 * alpha * 255)
            px[i * 4 + 2] = UInt8(c.2 * alpha * 255); px[i * 4 + 3] = UInt8(alpha * 255)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return px.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}

/// How much of the picture is dark, middling and bright, with a mark where the face is.
struct LightGraph: View {
    let mine: ColorReading
    let theirs: ColorReading?

    var body: some View {
        Canvas { context, size in
            func x(_ v: Double) -> Double { v * size.width }
            func hills(_ light: [Double], closed: Bool) -> Path {
                var p = Path()
                for (i, v) in light.enumerated() {
                    let at = CGPoint(x: x((Double(i) + 0.5) / Double(light.count)), y: size.height - 1 - v * (size.height - 4))
                    if i == 0 {
                        if closed { p.move(to: CGPoint(x: at.x, y: size.height)); p.addLine(to: at) } else { p.move(to: at) }
                    } else { p.addLine(to: at) }
                }
                if closed { p.addLine(to: CGPoint(x: x(1), y: size.height)); p.closeSubpath() }
                return p
            }
            // Past here there's no detail left.
            let end = CGRect(x: x(247.0 / 256), y: 0, width: x(9.0 / 256), height: size.height)
            context.fill(Path(end), with: .color(Palette.onAir.opacity(mine.tooBright > 0.05 ? 0.9 : 0.3)))
            context.fill(hills(mine.light, closed: true), with: .color((theirs == nil ? Color.white : Palette.accent).opacity(0.45)))
            if let theirs { context.stroke(hills(theirs.light, closed: false), with: .color(ColorGraphs.otherColor), lineWidth: 1.5) }
            func face(_ f: FaceReading?, _ color: Color) {
                guard let f else { return }
                var p = Path()
                p.move(to: CGPoint(x: x(f.brightness), y: 0)); p.addLine(to: CGPoint(x: x(f.brightness), y: size.height))
                context.stroke(p, with: .color(color), lineWidth: 2)
            }
            face(theirs?.face, ColorGraphs.otherColor)
            face(mine.face, Palette.accent)
            if let f = mine.face {
                let right = f.brightness < 0.8
                context.draw(Text("Face").font(.caption2.weight(.semibold)).foregroundStyle(Palette.accent),
                             at: CGPoint(x: x(f.brightness) + (right ? 4 : -4), y: 7), anchor: right ? .leading : .trailing)
            }
        }
        .background(.black.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .help("How much of the picture is dark (left) and bright (right). The line marks the face. Anything at the red edge is too bright to show detail.")
        .accessibilityElement()
        .accessibilityLabel("Brightness graph")
        .accessibilityValue(mine.lightWords)
    }
}

/// Lies over the picture while someone picks something white.
struct WhitePicker: View {
    let pick: (CGPoint) -> Void
    @State private var pointer: CGPoint?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase { pointer = p } else { pointer = nil }
                    }
                    .onTapGesture { p in pick(CGPoint(x: p.x / geo.size.width, y: p.y / geo.size.height)) }
                if let pointer {
                    let size = max(14, PictureMeter.spotWidth * geo.size.width)
                    Circle().strokeBorder(.white, lineWidth: 2).background(Circle().strokeBorder(.black.opacity(0.7), lineWidth: 3.5))
                        .frame(width: size, height: size)
                        .offset(x: pointer.x - size / 2, y: pointer.y - size / 2)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}
