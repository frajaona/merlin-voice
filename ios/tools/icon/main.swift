import AppKit
import OlympiaCore
import SwiftUI

// Draws the app icon from the app's own ribbon orb painter (App/Orb.swift),
// so the icon is the orb and not a drawing of it. Run through render.sh.
//   iconrender <out dir> candidates                         a sheet of poses to choose from
//   iconrender <out dir> final <state> <seconds> <loud> [sphere]
//       ios-1024.png (full square, opaque) and mac-16 … mac-1024.png (rounded square, shadow)

struct Pose { var name: String; var state: OrbState; var seconds: Double; var loud: Double }

@MainActor func painter(_ pose: Pose) -> OrbPainter {
    let painter = OrbPainter()
    var now = 0.0
    for _ in 0..<Int((pose.seconds * 60).rounded()) {
        now += 1.0 / 60
        let syllables = 0.5 + 0.5 * sin(now * 17.3) * sin(now * 5.1)
        let phrase = 0.55 + 0.45 * sin(now * 1.9)
        painter.animator.advance(to: now, state: pose.state, rawLevel: pose.loud * syllables * phrase, cue: .none, palette: .sphere)
    }
    return painter
}

/// The icon's picture, `side` points across, edge to edge: a near-black
/// ground with a little indigo under the sphere, and the sphere.
@MainActor func art(_ pose: Pose, side: Double, sphere: Double) -> some View {
    let painter = painter(pose)
    // The sphere's diameter is 0.66 of the painter's inner side; the canvas adds 0.2 of overflow on each side.
    let canvas = side * sphere / 0.66 * (1 + 2 * Orb.overflow)
    return ZStack {
        Color(.sRGB, red: 0.016, green: 0.016, blue: 0.027, opacity: 1)
        RadialGradient(stops: [
            .init(color: Color(.sRGB, red: 0.13, green: 0.11, blue: 0.33, opacity: 0.55), location: 0),
            .init(color: Color(.sRGB, red: 0.07, green: 0.06, blue: 0.2, opacity: 0.28), location: 0.5),
            .init(color: Color(.sRGB, red: 0.02, green: 0.02, blue: 0.05, opacity: 0), location: 1),
        ], center: UnitPoint(x: 0.5, y: 0.6), startRadius: 0, endRadius: side * 0.72)
        Canvas(rendersAsynchronously: false) { context, size in
            painter.draw(&context, size, large: false)
        }
        .frame(width: canvas, height: canvas)
    }
    .frame(width: side, height: side)
    .clipped()
}

/// A picture at `pixels` across, with or without its transparency.
func scaled(_ image: CGImage, to pixels: Int, opaque: Bool) -> CGImage? {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
    context.interpolationQuality = .high
    if opaque {
        context.setFillColor(CGColor(srgbRed: 0.016, green: 0.016, blue: 0.027, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return context.makeImage()
}

func save(_ image: CGImage?, _ url: URL) {
    guard let image, let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        print("could not write \(url.lastPathComponent)"); return
    }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    print(url.lastPathComponent, image.width, image.alphaInfo == .noneSkipLast ? "opaque" : "alpha")
}

@MainActor func picture(_ view: some View) -> CGImage? {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    return renderer.cgImage
}

@MainActor func write(_ view: some View, _ url: URL) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    guard let image = renderer.cgImage else { print("no image for \(url.lastPathComponent)"); return }
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    print(url.lastPathComponent, image.width, image.height)
}

MainActor.assumeIsolated {
    let out = URL(fileURLWithPath: CommandLine.arguments[1])
    if CommandLine.arguments[2] == "candidates" {
        let poses = [
            Pose(name: "idle", state: .idle, seconds: 6, loud: 0),
            Pose(name: "idle-b", state: .idle, seconds: 9.5, loud: 0),
            Pose(name: "opening", state: .opening, seconds: 4, loud: 0),
            Pose(name: "listening", state: .listening, seconds: 6.3, loud: 0.8),
            Pose(name: "listening-b", state: .listening, seconds: 8.1, loud: 0.8),
            Pose(name: "thinking", state: .thinking, seconds: 6, loud: 0),
            Pose(name: "speaking", state: .speaking, seconds: 6.3, loud: 0.8),
            Pose(name: "speaking-b", state: .speaking, seconds: 7.4, loud: 0.8),
        ]
        let sheet = LazyVGrid(columns: Array(repeating: GridItem(.fixed(360), spacing: 8), count: 4), spacing: 8) {
            ForEach(poses, id: \.name) { pose in
                art(pose, side: 360, sphere: 0.6)
                    .clipShape(RoundedRectangle(cornerRadius: 81, style: .continuous))
                    .overlay(alignment: .bottom) { Text(pose.name).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).padding(8) }
            }
        }
        .padding(8)
        .frame(width: 4 * 360 + 5 * 8)
        .background(Color(white: 0.35))
        write(sheet, out.appendingPathComponent("candidates.png"))
    } else {
        let state = OrbState(rawValue: CommandLine.arguments[3]) ?? .idle
        let pose = Pose(name: "final", state: state, seconds: Double(CommandLine.arguments[4]) ?? 6, loud: Double(CommandLine.arguments[5]) ?? 0)
        let sphere = Double(CommandLine.arguments.count > 6 ? CommandLine.arguments[6] : "") ?? 0.6
        // iPad and iPhone: the full square, no transparency; the system cuts the corners.
        if let ios = picture(art(pose, side: 1024, sphere: sphere)) {
            save(scaled(ios, to: 1024, opaque: true), out.appendingPathComponent("ios-1024.png"))
        }
        // Mac: the rounded square of Apple's template (824 of 1024), with its shadow.
        let shape = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
        let mac = art(pose, side: 824, sphere: sphere)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1.5) }
            .shadow(color: .black.opacity(0.3), radius: 10, y: 10)
            .frame(width: 1024, height: 1024)
        if let image = picture(mac) {
            for pixels in [16, 32, 64, 128, 256, 512, 1024] {
                save(scaled(image, to: pixels, opaque: false), out.appendingPathComponent("mac-\(pixels).png"))
            }
        }
    }
}
