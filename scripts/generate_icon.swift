#!/usr/bin/env swift
//
//  generate_icon.swift — OrbDock "Mooring" app icon
//
//  Concept
//  -------
//  泊 is both "to moor" and "lake". One orb settles into one pane of Dock glass
//  on a glacier-pale ground. The ground and the glass are colourless; all the
//  colour is the orb's, cobalt sinking to mint, and it dissolves where the glass
//  covers it. The orb's equator stays clear of the pane, which keeps it reading
//  as a sphere in glass instead of a hat.
//
//  Technique
//  ---------
//  Every pixel is shaded from signed-distance fields:
//  - Pale squircle, tinted soft shadows, light transmitted under the pane
//  - Orb: vertical gradient plus a broad overhead veil, no hotspot
//  - Glass pane: the orb seen through it is diffused analytically (its edge is
//    widened, not blurred), bevel refraction, lit hairline rims
//  - Per-size supersampling plus optical-size tuning so 16–32 px stay crisp
//
//  This renders the .icns for macOS 14/15. The layered Icon Composer source for
//  macOS 26+ lives in Resources/AppIcon.icon with the same geometry and palette,
//  plus dark and tinted appearances.
//
//  Usage:  generate_icon <output.iconset> [preview.png]
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias Vec3 = SIMD3<Double>

// MARK: - Math

@inline(__always) func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
@inline(__always) func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clamp01((x - a) / (b - a))
    return t * t * (3 - 2 * t)
}
@inline(__always) func mix(_ a: Vec3, _ b: Vec3, _ t: Double) -> Vec3 { a + (b - a) * t }
@inline(__always) func hex(_ v: UInt32) -> Vec3 {
    Vec3(Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF)) / 255
}
/// Deterministic per-pixel hash for gradient dithering.
@inline(__always) func hash01(_ x: Int, _ y: Int) -> Double {
    var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
    h = (h ^ (h >> 13)) &* 1_274_126_177
    h ^= h >> 16
    return Double(h & 0xFFFF) / 65535
}

// MARK: - Palette

enum Palette {
    static let groundTop = hex(0xEFF4FA)
    static let groundBottom = hex(0xB9CBE2)

    static let orbStops: [(Double, Vec3)] = [
        (0.00, hex(0x1743D0)), (0.48, hex(0x1F84F2)), (0.76, hex(0x2FC3EC)), (1.00, hex(0x7DF2D2))
    ]
    static let transmitted = hex(0x3CC6F0)  // orb light that passes through the pane

    static let white = Vec3(repeating: 1)
    static let orbShadow = hex(0x2A5FC4)
    static let paneShadow = hex(0x3D5B86)
    static let rimShade = hex(0x6D86AC)     // unlit side of the glass rim
    static let dropShadow = hex(0x0B1A33)
}

// MARK: - Geometry (1024 × 1024 canvas, origin at centre, y up)

struct Geometry {
    /// Half of the 824 px macOS icon body.
    let body = 412.0
    /// Superellipse ≈ continuous-corner squircle.
    let exponent = 5.0
    /// The .icon source fills its 1024 canvas; here the same drawing sits inside `body`.
    static let scale = 824.0 / 1024.0

    let orbY: Double
    let orbRadius: Double
    let paneY: Double
    let paneHalfW: Double
    let paneHalfH: Double
    /// 0 … 1 optical-size factor for small renders.
    let tiny: Double

    init(pixelSize: Int) {
        tiny = smoothstep(64, 16, Double(pixelSize))
        orbRadius = (224 + 26 * tiny) * Self.scale
        orbY = (13 + 14 * tiny) * Self.scale
        paneHalfW = (368 + 14 * tiny) * Self.scale
        paneHalfH = (87 + 13 * tiny) * Self.scale
        paneY = (-150 - 12 * tiny) * Self.scale
    }
}

// MARK: - Renderer

struct Renderer {
    let g: Geometry
    let aa: Double
    /// Canvas units per output pixel.
    let unit: Double

    func squircleSD(_ x: Double, _ y: Double) -> Double {
        let n = g.exponent
        let ax = abs(x), ay = abs(y)
        let len = pow(pow(ax, n) + pow(ay, n), 1 / n)
        if len < 1e-6 { return -g.body }
        let k = pow(len, n - 1)
        let grad = hypot(pow(ax, n - 1) / k, pow(ay, n - 1) / k)
        return (len - g.body) / max(grad, 1e-6)
    }

    func orbSD(_ x: Double, _ y: Double) -> Double { hypot(x, y - g.orbY) - g.orbRadius }

    func paneSD(_ x: Double, _ y: Double) -> Double {
        hypot(max(abs(x) - (g.paneHalfW - g.paneHalfH), 0), y - g.paneY) - g.paneHalfH
    }

    /// Unit vector pointing outward from the pane's nearest edge.
    func paneOutward(_ x: Double, _ y: Double) -> (Double, Double) {
        let straight = g.paneHalfW - g.paneHalfH
        let dx = x - min(max(x, -straight), straight), dy = y - g.paneY
        let l = max(hypot(dx, dy), 1e-9)
        return (dx / l, dy / l)
    }

    func orbColor(_ x: Double, _ y: Double) -> Vec3 {
        let t = clamp01((g.orbY + g.orbRadius - y) / (2 * g.orbRadius))
        let stops = Palette.orbStops
        var c = stops[stops.count - 1].1
        for (lower, upper) in zip(stops, stops.dropFirst()) where t <= upper.0 {
            c = mix(lower.1, upper.1, (t - lower.0) / (upper.0 - lower.0))
            break
        }
        // Broad overhead veil: volume without a specular spot.
        let d = hypot(x, y - g.orbY - g.orbRadius * 0.62) / (g.orbRadius * 1.25)
        return mix(c, Palette.white, 0.16 * pow(1 - clamp01(d), 1.6))
    }

    func ground(_ x: Double, _ y: Double) -> Vec3 {
        mix(Palette.groundTop, Palette.groundBottom, clamp01((g.body - y) / (2 * g.body)))
    }

    /// Ground with the shadows and light the orb and the pane throw on it.
    func litGround(_ x: Double, _ y: Double) -> Vec3 {
        var c = ground(x, y)
        c = mix(c, Palette.orbShadow, 0.22 * (1 - smoothstep(-26, 40, orbSD(x, y + 10))))
        c = mix(c, Palette.paneShadow, 0.20 * (1 - smoothstep(-26, 38, paneSD(x, y + 13))))
        let ux = x / 210, uy = (y - (g.paneY - g.paneHalfH)) / 58
        return mix(c, Palette.transmitted, 0.20 * exp(-(ux * ux + uy * uy) * 2.2))
    }

    /// What the pane shows: the ground and the orb, diffused.
    func shadeGlass(_ x: Double, _ y: Double, _ sd: Double) -> Vec3 {
        let (ox, oy) = paneOutward(x, y)
        let slope = 1 - clamp01(-sd / 22)
        let bend = 16 * slope * slope
        let sx = x - ox * bend, sy = y - oy * bend

        // Diffusion softens as the optical size shrinks, or the orb would lose its edge at 16 px.
        let spread = 34 - 16 * g.tiny
        let presence = 1 - smoothstep(-spread, spread, orbSD(sx, sy))
        var c = mix(ground(sx, sy), orbColor(sx, sy), presence)

        let depth = clamp01((g.paneY + g.paneHalfH - y) / (2 * g.paneHalfH))
        c = mix(c, Palette.white, 0.38 - 0.18 * depth)

        // Rims: lit where they face up or down, shaded where they turn sideways.
        let width = max(1.9, unit * 0.55)
        let line = exp(-pow((sd + width) / width, 2))
        let facing = abs(oy)
        c = mix(c, Palette.rimShade, 0.50 * line * smoothstep(0.75, 0.1, facing) * (1 - 0.5 * g.tiny))
        return mix(c, Palette.white, line * smoothstep(0.55, 1, facing) * (oy > 0 ? 0.80 : 0.92) * (1 - 0.55 * g.tiny))
    }

    /// Returns premultiplied RGBA.
    func shade(_ x: Double, _ y: Double) -> SIMD4<Double> {
        let sd = squircleSD(x, y)
        let bodyA = clamp01(0.5 - sd / aa)
        let dropA = 0.16 * (1 - smoothstep(-12, 24, squircleSD(x, y + 10)))
            + 0.08 * (1 - smoothstep(-20, 56, squircleSD(x, y + 20)))
        let drop = Palette.dropShadow
        if bodyA <= 0 { return SIMD4(drop.x * dropA, drop.y * dropA, drop.z * dropA, dropA) }

        var c = litGround(x, y)
        c = mix(c, orbColor(x, y), clamp01(0.5 - orbSD(x, y) / aa))
        let pane = paneSD(x, y)
        let paneA = clamp01(0.5 - pane / aa)
        if paneA > 0 { c = mix(c, shadeGlass(x, y, pane), paneA) }

        // Body edge: a lit inner rim, strongest at the top.
        let inside = max(0, -sd)
        let rimWidth = max(2.2, unit * 0.6)
        let rim = exp(-pow((inside - rimWidth) / rimWidth, 2))
        c = mix(c, Palette.white, rim * (0.45 + 0.40 * clamp01(y / g.body)) * (1 - 0.7 * g.tiny))

        c = Vec3(clamp01(c.x), clamp01(c.y), clamp01(c.z))
        let behind = dropA * (1 - bodyA)
        return SIMD4(c.x * bodyA + drop.x * behind, c.y * bodyA + drop.y * behind, c.z * bodyA + drop.z * behind, bodyA + behind)
    }
}

// MARK: - Rasterisation

func renderIcon(px size: Int) -> CGImage {
    let g = Geometry(pixelSize: size)
    let unit = 1024.0 / Double(size)
    let ss = size <= 64 ? 4 : (size <= 256 ? 3 : 2)
    let renderer = Renderer(g: g, aa: unit / Double(ss), unit: unit)
    var buf = [UInt8](repeating: 0, count: size * size * 4)
    let inv = 1.0 / Double(ss * ss)

    for j in 0..<size {
        for i in 0..<size {
            var acc = SIMD4<Double>(repeating: 0)
            for sj in 0..<ss {
                let fy = 512 - (Double(j) + (Double(sj) + 0.5) / Double(ss)) * unit
                for si in 0..<ss {
                    let fx = (Double(i) + (Double(si) + 0.5) / Double(ss)) * unit - 512
                    acc += renderer.shade(fx, fy)
                }
            }
            acc *= inv
            let dither = (hash01(i, j) - 0.5) / 255 * acc.w
            let a = clamp01(acc.w)
            let o = (j * size + i) * 4
            buf[o + 0] = UInt8(min(clamp01(acc.x + dither), a) * 255 + 0.5)
            buf[o + 1] = UInt8(min(clamp01(acc.y + dither), a) * 255 + 0.5)
            buf[o + 2] = UInt8(min(clamp01(acc.z + dither), a) * 255 + 0.5)
            buf[o + 3] = UInt8(a * 255 + 0.5)
        }
    }

    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let provider = CGDataProvider(data: Data(buf) as CFData)!
    return CGImage(
        width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
        space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
    )!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "generate_icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot write \(url.path)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "generate_icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot finalize \(url.path)"])
    }
}

// MARK: - Main

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon <output_iconset_dir> [optional_preview_png]\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

var cache: [Int: CGImage] = [:]
for (filename, px) in specs {
    let image = cache[px] ?? renderIcon(px: px)
    cache[px] = image
    try writePNG(image, to: iconsetURL.appendingPathComponent(filename))
}

if CommandLine.arguments.count >= 3 {
    try writePNG(cache[1024] ?? renderIcon(px: 1024), to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
