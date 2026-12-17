#!/usr/bin/env swift
//
//  generate_icon.swift — OrbDock "Edge Light" app icon
//
//  Concept
//  -------
//  A night-indigo squircle. Along its lower edge rests one slim pane of liquid
//  glass — the Dock — holding three orbs of cold light. The middle orb is the
//  app in use and glows brightest; the light it gives off washes up the
//  squircle like a screen lit from its edge. Nothing else.
//
//  Technique
//  ---------
//  Every pixel is shaded from signed-distance fields:
//  - Indigo squircle with a cool edge-light wash rising from the Dock
//  - Glass pane: refracted backdrop, bevel-normal Fresnel rim, top specular
//    hairline, soft contact shadow
//  - Light orbs: pearl core, cyan body, additive bloom over glass and backdrop
//  - Per-size supersampling plus optical-size tuning so 16–32 px stay crisp
//
//  The layered Icon Composer source for macOS 26+ lives in Resources/AppIcon.icon
//  and uses the same geometry and palette.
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
/// Soft shoulder so highlights roll off instead of clipping.
@inline(__always) func shoulder(_ v: Double) -> Double {
    v <= 0.88 ? max(v, 0) : 0.88 + 0.12 * (1 - exp(-(v - 0.88) / 0.12))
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
    static let skyTop = hex(0x090C22)       // ink indigo
    static let skyMid = hex(0x10173F)
    static let skyLow = hex(0x0B1033)
    static let washBlue = hex(0x2C4FD8)     // broad edge-light wash, restrained
    static let washCyan = hex(0x46D2FF)     // tight glow right above the Dock

    static let glassTint = hex(0xBFD8FF)
    static let glassRim = hex(0xEAF4FF)
    static let shadow = hex(0x03051A)

    static let orbCore = hex(0xF4FEFF)
    static let orbBody = hex(0x7FE6FF)
    static let orbBloom = hex(0x1E9BFF)
    static let orbIdle = hex(0x6FA8FF)
}

// MARK: - Geometry (1024 × 1024 canvas, origin at centre, y up)

struct Geometry {
    let body = 412.0              // half of the 824 px macOS icon body
    let exponent = 5.0            // superellipse ≈ continuous-corner squircle
    let barCenterY: Double
    let barHalfW: Double
    let barHalfH: Double
    let barRadius: Double
    let orbY: Double
    let orbSpacing: Double
    let orbRadius: Double
    let idleOrbRadius: Double
    let tiny: Double              // 0 … 1 optical-size factor for small renders

    init(pixelSize: Int) {
        tiny = smoothstep(64, 16, Double(pixelSize))
        barHalfW = 296 + 14 * tiny
        barHalfH = 62 + 26 * tiny
        barRadius = barHalfH * 0.94
        barCenterY = -206 + 10 * tiny
        orbY = barCenterY
        orbSpacing = 156 - 4 * tiny
        orbRadius = 30 + 22 * tiny
        idleOrbRadius = 20 + 18 * tiny
    }
}

// MARK: - Renderer

struct Renderer {
    let g: Geometry
    let aa: Double

    func squircleSD(_ x: Double, _ y: Double) -> Double {
        let n = g.exponent
        let ax = abs(x), ay = abs(y)
        let len = pow(pow(ax, n) + pow(ay, n), 1 / n)
        if len < 1e-6 { return -g.body }
        let k = pow(len, n - 1)
        let grad = hypot(pow(ax, n - 1) / k, pow(ay, n - 1) / k)
        return (len - g.body) / max(grad, 1e-6)
    }

    func barSD(_ x: Double, _ y: Double) -> Double {
        let qx = abs(x) - g.barHalfW + g.barRadius
        let qy = abs(y - g.barCenterY) - g.barHalfH + g.barRadius
        return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - g.barRadius
    }

    /// Unit vector pointing outward from the bar's nearest edge.
    func barOutward(_ x: Double, _ y: Double) -> (Double, Double) {
        let e = 0.75
        let dx = barSD(x + e, y) - barSD(x - e, y)
        let dy = barSD(x, y + e) - barSD(x, y - e)
        let l = max(hypot(dx, dy), 1e-9)
        return (dx / l, dy / l)
    }

    /// The indigo backdrop with the light that spills up from the Dock.
    func backdrop(_ x: Double, _ y: Double) -> Vec3 {
        let t = clamp01((g.body - y) / (2 * g.body))       // 0 top … 1 bottom
        var c = t < 0.62
            ? mix(Palette.skyTop, Palette.skyMid, smoothstep(0, 0.62, t))
            : mix(Palette.skyMid, Palette.skyLow, smoothstep(0.62, 1, t))

        // Broad blue wash, elliptical, anchored on the Dock and rising upward.
        let wx = x / 560, wy = (y - g.barCenterY - 30) / 420
        c = mix(c, Palette.washBlue, 0.26 * exp(-(wx * wx + wy * wy) * 1.7))

        // Tight cyan glow hugging the top of the glass, strongest at the active orb.
        let cx = x / 320, cy = (y - g.barCenterY - 60) / 140
        c = mix(c, Palette.washCyan, 0.26 * exp(-(cx * cx + cy * cy) * 1.4))

        // A soft column of light rising from the active orb, fading as it climbs.
        let rise = max(0, y - g.barCenterY)
        let colW = 120 + rise * 0.34
        let col = exp(-pow(x / colW, 2)) * exp(-rise / 420) * smoothstep(0, 70, rise)
        c = mix(c, Palette.washCyan, 0.16 * col)

        // Gentle vignette into the upper corners keeps the top calm.
        let vx = x / g.body, vy = (y - 120) / g.body
        c *= 1 - 0.20 * smoothstep(0.55, 1.35, hypot(vx, vy))
        return c
    }

    /// Additive light from the three orbs, used on backdrop and glass alike.
    func orbBloom(_ x: Double, _ y: Double) -> Vec3 {
        var light = Vec3(repeating: 0)
        let dy = y - g.orbY
        let d0 = hypot(x, dy)
        light += Palette.orbBloom * (0.42 * exp(-pow(d0 / 78, 2)) + 0.16 * exp(-d0 / 110))
        for side in [-1.0, 1.0] {
            let d = hypot(x - side * g.orbSpacing, dy)
            light += Palette.orbIdle * (0.10 * exp(-pow(d / 50, 2)))
        }
        return light
    }

    func shadeGlass(_ x: Double, _ y: Double, _ sd: Double) -> Vec3 {
        // Bevel profile: a quarter-round lip of width `bevel` inside the edge.
        let bevel = 30.0
        let inset = clamp01(-sd / bevel)
        let slope = 1 - inset
        let (ox, oy) = barOutward(x, y)
        let nx = ox * slope, ny = oy * slope
        let nz = sqrt(max(0, 1 - slope * slope))

        // Refraction: the lip bends the backdrop inward.
        let k = 34.0 * slope
        var c = backdrop(x - nx * k, y - ny * k)

        // Clear body: barely lift the backdrop so the light shows through.
        c = mix(c, Palette.glassTint, 0.035 + 0.02 * nz)
        c += Vec3(0.006, 0.012, 0.030)
        // Thicker glass toward the bottom reads slightly deeper.
        let depth = clamp01((g.barCenterY - y) / g.barHalfH)
        c *= 1 - 0.10 * depth * nz

        // Fresnel: edges reflect more, mostly the sky above.
        let sky = smoothstep(-0.6, 0.9, ny - 0.15 * nx)
        let fres = pow(slope, 2.6)
        c = mix(c, mix(Palette.skyLow * 1.2, Palette.glassRim, sky), fres * 0.62)

        // Specular hairline along the top lip, fainter return along the bottom.
        let rimLine = exp(-pow((sd + 2.2) / 2.0, 2))
        let topFacing = smoothstep(-0.1, 0.9, oy)
        let bottomFacing = smoothstep(-0.1, 0.9, -oy)
        let centered = exp(-pow(x / (g.barHalfW * 0.85), 2))
        c += Palette.glassRim * rimLine * (0.70 * topFacing * (0.35 + 0.65 * centered) + 0.10 * bottomFacing + 0.03)

        // Inner soft sheen across the upper half of the pane.
        let sheenY = (y - (g.barCenterY + g.barHalfH * 0.55)) / (g.barHalfH * 0.6)
        c += Palette.glassRim * (0.045 * exp(-sheenY * sheenY) * nz)
        return c
    }

    func shadeOrb(_ dx: Double, _ dy: Double, radius: Double, active: Bool) -> (Vec3, Double) {
        let d = hypot(dx, dy)
        let a = clamp01(0.5 - (d - radius) / aa)
        if a <= 0 { return (Vec3(repeating: 0), 0) }
        let s = clamp01(d / radius)
        let nz = sqrt(max(0, 1 - s * s))
        var c: Vec3
        if active {
            c = mix(Palette.orbBody, Palette.orbCore, smoothstep(0.15, 0.85, nz))
            c = mix(c, Palette.orbBloom * 1.2, 0.45 * pow(s, 5))
        } else {
            c = mix(Palette.orbIdle * 0.62, Palette.orbIdle * 1.05, pow(nz, 1.5))
        }
        // Small glint up-left.
        let gx = dx / radius + 0.32, gy = dy / radius - 0.36
        c += Vec3(repeating: 1) * (active ? 0.30 : 0.18) * exp(-(gx * gx + gy * gy) / 0.06)
        return (c, a)
    }

    /// Returns premultiplied RGBA.
    func shade(_ x: Double, _ y: Double) -> SIMD4<Double> {
        let sd = squircleSD(x, y)
        let bodyA = clamp01(0.5 - sd / aa)
        let dropA = 0.20 * (1 - smoothstep(-12, 26, squircleSD(x, y + 12)))
            + 0.10 * (1 - smoothstep(-20, 60, squircleSD(x, y + 22)))
        if bodyA <= 0 {
            let sc = Palette.shadow
            return SIMD4(sc.x * dropA, sc.y * dropA, sc.z * dropA, dropA)
        }

        var c = backdrop(x, y)

        // Contact shadow under the glass pane.
        let shadowSD = barSD(x, y + 18)
        c = mix(c, Palette.shadow, 0.40 * (1 - smoothstep(-24, 46, shadowSD)))

        // Glass pane.
        let bsd = barSD(x, y)
        let barA = clamp01(0.5 - bsd / aa)
        if barA > 0 { c = mix(c, shadeGlass(x, y, bsd), barA) }

        // Orb light spills over glass and backdrop.
        c += orbBloom(x, y)

        // Orbs.
        let (ac, aA) = shadeOrb(x, y - g.orbY, radius: g.orbRadius, active: true)
        c = mix(c, ac, aA)
        for side in [-1.0, 1.0] {
            let (ic, iA) = shadeOrb(x - side * g.orbSpacing, y - g.orbY, radius: g.idleOrbRadius, active: false)
            c = mix(c, ic, iA)
        }

        // Squircle edge: faint lit rim on top, darker hairline all round.
        let inside = max(0, -sd)
        let top = 0.5 + 0.5 * (y / g.body)
        let rim = exp(-pow((inside - max(2.4, aa * 1.2)) / max(2.0, aa), 2))
        c += Vec3(0.55, 0.68, 1.0) * rim * (0.05 + 0.20 * top * top) * (1 - 0.4 * g.tiny)
        c = mix(c, Palette.shadow, exp(-inside / max(1.6, aa)) * 0.45)

        c = Vec3(shoulder(c.x), shoulder(c.y), shoulder(c.z))
        let a = bodyA + dropA * (1 - bodyA)
        let sc = Palette.shadow * dropA * (1 - bodyA)
        return SIMD4(c.x * bodyA + sc.x, c.y * bodyA + sc.y, c.z * bodyA + sc.z, a)
    }
}

// MARK: - Rasterisation

func renderIcon(px size: Int) -> CGImage {
    let g = Geometry(pixelSize: size)
    let unit = 1024.0 / Double(size)
    let ss = size <= 64 ? 4 : (size <= 256 ? 3 : 2)
    let renderer = Renderer(g: g, aa: unit / Double(ss))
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
