#!/usr/bin/env swift
//
//  generate_icon.swift — OrbDock "Amethyst Orbit" app icon
//
//  Concept
//  -------
//  Architectural light-porcelain macOS squircle cradling a sculpted smoky-amethyst
//  optical-glass orbital ring (the radial launcher), opened at 1:30 by a single
//  luminous twilight-iris crystal orb (the floating OrbDock dot).
//
//  Technique
//  ---------
//  Every pixel is shaded procedurally from signed-distance fields:
//  - Cool-warm studio porcelain squircle with crisp outer edge & inner top bevel
//  - Directional glass contact shadow + focused violet caustic on the porcelain floor
//  - Optical amethyst glass torus: refracted porcelain core, Beer-Lambert / TIR depth
//    band, softbox Fresnel sheen, secondary internal bounce, and orb-to-tip light spill
//  - Deep twilight-iris crystal sphere with pearlescent internal caustic heart
//  - Per-size native supersampling with optical-size tuning for 16px–64px sharpness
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
@inline(__always) func dot3(_ a: Vec3, _ b: Vec3) -> Double { (a * b).sum() }
@inline(__always) func normalize3(_ v: Vec3) -> Vec3 { v / sqrt(dot3(v, v)) }
@inline(__always) func hex(_ v: UInt32) -> Vec3 {
    Vec3(Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF)) / 255
}
/// Soft optical shoulder so specular peaks never clip harshly.
@inline(__always) func shoulder(_ v: Double) -> Double {
    v <= 0.90 ? max(v, 0) : 0.90 + 0.10 * (1 - exp(-(v - 0.90) / 0.10))
}
/// Deterministic per-pixel hash for smooth gradient dithering.
@inline(__always) func hash01(_ x: Int, _ y: Int) -> Double {
    var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
    h = (h ^ (h >> 13)) &* 1_274_126_177
    h ^= h >> 16
    return Double(h & 0xFFFF) / 65535
}

// MARK: - Palette (Editorial Porcelain + Smoked Amethyst Optical Glass)

enum Palette {
    // Architectural pearl-porcelain squircle
    static let bgTop = hex(0xFCFCFE)
    static let bgMid = hex(0xF4F3F9)
    static let bgBottom = hex(0xE7E5F0)
    static let bgLavenderAir = hex(0xDED8F5)

    // Editorial Smoked Amethyst optical glass ring (restrained luxury saturation)
    static let glassDeep = hex(0x211442)      // twilight plum-obsidian optical thickness / TIR
    static let glassBody = hex(0x52399E)      // refined smoky royal amethyst
    static let glassMid = hex(0x785EC9)       // soft lilac-amethyst refraction
    static let glassCaustic = hex(0xC2B2FF)   // translucent orchid internal transmission
    static let glassSpecTint = hex(0xFAF7FF)  // silky studio pearl reflection

    // Subtle directional glass shadow & caustic on porcelain floor
    static let shadowPlum = hex(0x251A48)
    static let floorCaustic = hex(0xA692F2)

    // Luminous Twilight-Iris Crystal Orb (focal gem anchor)
    static let orbDeep = hex(0x201259)        // deep royal indigo-violet limb
    static let orbMid = hex(0x5B3CD4)         // rich iris-amethyst midtone
    static let orbCore = hex(0xEFE8FF)        // silky pearlescent internal focal caustic
    static let orbGlow = hex(0x7B5CF0)        // subtle bounce light onto ring tips
    static let orbRim = hex(0xDCD0FF)         // crisp translucent lilac rim
}

// MARK: - Geometry (canonical 1024 × 1024 canvas, origin at centre, y up)

struct Geometry {
    let body = 412.0             // half of Apple's 824 px icon body on a 1024 canvas
    let exponent = 5.0           // superellipse ≈ Apple continuous-corner squircle
    let ringRadius = 216.0
    let orbAngle = Double.pi / 4 // orb sits at 1:30 o'clock
    let tube: Double             // half thickness of the glass ring
    let orbRadius: Double
    let gapHalfAngle: Double
    let orbX: Double
    let orbY: Double
    let tiny: Double             // 0 … 1 optical-size factor for tiny icons

    init(pixelSize: Int) {
        tiny = smoothstep(64, 16, Double(pixelSize))
        tube = 46 + 17 * tiny
        orbRadius = 75 + 13 * tiny
        let clearance = 28 + 10 * tiny
        let chord = orbRadius + clearance + tube
        gapHalfAngle = 2 * asin(min(1, chord / (2 * ringRadius)))
        orbX = ringRadius * cos(orbAngle)
        orbY = ringRadius * sin(orbAngle)
    }
}

// MARK: - Renderer

struct Renderer {
    let g: Geometry
    let aa: Double
    let light = normalize3(Vec3(-0.42, 0.74, 0.62))
    let halfVec: Vec3

    init(g: Geometry, aa: Double) {
        self.g = g
        self.aa = aa
        halfVec = normalize3(light + Vec3(0, 0, 1))
    }

    func squircleSD(_ x: Double, _ y: Double) -> Double {
        let n = g.exponent
        let ax = abs(x), ay = abs(y)
        let len = pow(pow(ax, n) + pow(ay, n), 1 / n)
        if len < 1e-6 { return -g.body }
        let k = pow(len, n - 1)
        let grad = hypot(pow(ax, n - 1) / k, pow(ay, n - 1) / k)
        return (len - g.body) / max(grad, 1e-6)
    }

    func ringOffset(_ x: Double, _ y: Double) -> (Double, Double) {
        let rel = remainder(atan2(y, x) - g.orbAngle, 2 * Double.pi)
        if abs(rel) >= g.gapHalfAngle {
            let d = max(hypot(x, y), 1e-9)
            return (x - x / d * g.ringRadius, y - y / d * g.ringRadius)
        }
        let end = g.orbAngle + (rel >= 0 ? g.gapHalfAngle : -g.gapHalfAngle)
        return (x - g.ringRadius * cos(end), y - g.ringRadius * sin(end))
    }

    func ringSD(_ x: Double, _ y: Double) -> Double {
        let o = ringOffset(x, y)
        return hypot(o.0, o.1) - g.tube
    }

    func background(_ x: Double, _ y: Double) -> Vec3 {
        let t = clamp01((g.body - y) / (2 * g.body))
        var c: Vec3
        if t < 0.50 {
            c = mix(Palette.bgTop, Palette.bgMid, t / 0.50)
        } else {
            c = mix(Palette.bgMid, Palette.bgBottom, (t - 0.50) / 0.50)
        }

        // Clean north-west studio light wash
        let sx = x + 160, sy = y - 200
        c = mix(c, Vec3(1.0, 1.0, 1.0), 0.30 * exp(-(sx * sx + sy * sy) / (460 * 460)))

        // Subtle atmospheric amethyst tint centered gently around the composition
        let ax = x - 18, ay = y - 16
        c = mix(c, Palette.bgLavenderAir, 0.14 * exp(-(ax * ax + ay * ay) / (330 * 330)))

        // Delicate glow pool beneath the orb
        let ox = x - g.orbX, oy = y - g.orbY
        let d2 = ox * ox + oy * oy
        c = mix(c, Palette.floorCaustic, 0.10 * exp(-d2 / (155 * 155)))
        return c
    }

    func shadeRing(_ x: Double, _ y: Double, _ off: (Double, Double), _ dist: Double) -> Vec3 {
        let t = min(dist / g.tube, 0.995)
        let s = dist > 1e-9 ? t / dist : 0
        let n = Vec3(off.0 * s, off.1 * s, sqrt(1 - t * t))

        // 1) Translucent optical-glass transmission: refract light porcelain through amethyst glass
        let k = 56.0
        let bgRefR = background(x - n.x * k * 0.92, y - n.y * k * 0.92).x
        let bgRefG = background(x - n.x * k,        y - n.y * k       ).y
        let bgRefB = background(x - n.x * k * 1.10, y - n.y * k * 1.10).z
        let bgRef = Vec3(bgRefR, bgRefG, bgRefB)

        // Subtle diagonal hue shift across the ring (cool indigo-amethyst -> warmer orchid-amethyst)
        let diag = clamp01((y * 0.55 - x * 0.45 + 310) / 620)
        var glassColor = mix(Palette.glassDeep, Palette.glassBody, 0.45 + 0.55 * n.z)
        glassColor = mix(glassColor, Palette.glassMid, 0.35 * diag * n.z)

        // Real optical glass transmits luminous background cleanly through its center thickness
        let centerClear = pow(n.z, 1.55)
        var c = mix(glassColor, glassColor * 0.58 + bgRef * Palette.glassCaustic * 0.62, 0.52 * centerClear)

        // Internal transmitted caustic along the light-exit side of the glass rod
        let caustDot = clamp01(-dot3(n, Vec3(light.x, light.y, -0.32)))
        c = mix(c, Palette.glassCaustic, 0.48 * pow(caustDot, 2.0))

        // Beer-Lambert + Total Internal Reflection dark plum ring just inside the perimeter
        let tirBand = exp(-pow((t - 0.81) / 0.10, 2))
        c = mix(c, Palette.glassDeep, 0.62 * tirBand)

        // Studio softbox Fresnel reflection (broad silky reflection instead of harsh plastic stripe)
        let fres = 0.05 + 0.95 * pow(1 - n.z, 3.0)
        let skyMask = smoothstep(-0.22, 0.92, n.y * 0.82 - n.x * 0.45)
        let env = mix(Palette.glassDeep * 0.85, Palette.glassSpecTint, skyMask)
        c = mix(c, env, fres * 0.76)

        // Crisp liquid-glass edge line facing the studio light
        let lxy = hypot(light.x, light.y)
        let facing = t > 1e-6 ? (n.x * light.x + n.y * light.y) / (t * lxy) : 0
        let rim = smoothstep(0.85, 0.988, t)
        c += Palette.glassSpecTint * (rim * (0.06 + 0.52 * max(0, facing)))

        // Refined optical specular (crisp pin-sharp ridge + silky broad sheen)
        let ndh = max(0, dot3(n, halfVec))
        c += Vec3(repeating: 1) * (pow(ndh, 130) * 0.92 + pow(ndh, 22) * 0.12)

        // Subtle violet-iris light bounced from the orb onto the two open rounded glass tips
        let p = Vec3(x, y, n.z * g.tube)
        let toOrb = Vec3(g.orbX, g.orbY, 18) - p
        let dOrb = sqrt(dot3(toOrb, toOrb))
        let lo = toOrb / dOrb
        let fall = 1 / (1 + pow(dOrb / 140, 2))
        let ho = normalize3(lo + Vec3(0, 0, 1))
        c += Palette.orbGlow * (max(0, dot3(n, lo)) * fall * 0.42)
        c += Palette.orbRim * (pow(max(0, dot3(n, ho)), 32) * fall * 0.65)

        return c
    }

    func shadeOrb(_ dx: Double, _ dy: Double, _ d: Double) -> Vec3 {
        let s = min(d / g.orbRadius, 0.995)
        let scale = d > 1e-9 ? s / d : 0
        let n = Vec3(dx * scale, dy * scale, sqrt(1 - s * s))

        // Deep twilight-indigo-violet jewel body
        var c = mix(Palette.orbDeep, Palette.orbMid, smoothstep(0.06, 0.90, n.z))

        // Silky internal focused caustic shifted smoothly toward the lower-right exit lens
        let cx = n.x - 0.24, cy = n.y + 0.26
        c = mix(c, Palette.orbCore, exp(-(cx * cx + cy * cy) / 0.22) * 0.72)

        // Deep refractive crystal band just inside the rim
        let limbBand = exp(-pow((s - 0.85) / 0.09, 2))
        c = mix(c, Palette.orbDeep, 0.44 * limbBand)

        // Silky Fresnel limb catching upper-left studio light
        let sky = smoothstep(-0.20, 0.92, n.y * 0.76 - n.x * 0.50)
        c += Palette.orbRim * (pow(1 - n.z, 2.8) * (0.24 + 0.48 * sky))

        // Refined softbox highlight + crisp tiny pinpoint glint
        let ndh = max(0, dot3(n, halfVec))
        c += Vec3(repeating: 1) * (pow(ndh, 190) * 1.15 + pow(ndh, 24) * 0.14)
        return c
    }

    /// Returns premultiplied RGBA.
    func shade(_ x: Double, _ y: Double) -> SIMD4<Double> {
        let sd = squircleSD(x, y)
        let bodyA = clamp01(0.5 - sd / aa)
        let shadowA = 0.17 * (1 - smoothstep(-10, 24, squircleSD(x, y + 10)))
            + 0.08 * (1 - smoothstep(-18, 56, squircleSD(x, y + 18)))
        if bodyA <= 0 {
            let sc = Palette.shadowPlum * 0.38
            let sa = min(shadowA, 1)
            return SIMD4(sc.x * sa, sc.y * sa, sc.z * sa, sa)
        }

        var c = background(x, y)

        // 1) Crisp, architectural contact shadow + subtle violet transmitted caustic under the glass ring
        let rs = ringSD(x - 8, y + 16)
        let ringShadowMask = 1 - smoothstep(-14, 34, rs)
        c = mix(c, Palette.shadowPlum, 0.18 * ringShadowMask)
        // Focused luminous amethyst caustic transmitted right through the glass center
        let causticMask = exp(-pow((rs + 14) / 22, 2))
        c = mix(c, Palette.floorCaustic, 0.20 * causticMask)

        // 2) Subtle floating shadow + focused violet light pool beneath the orb
        let odxS = x - (g.orbX + 8), odyS = y - (g.orbY - 18)
        let odS = hypot(odxS, odyS) - g.orbRadius * 0.88
        let orbShadowMask = 1 - smoothstep(-12, 34, odS)
        c = mix(c, Palette.shadowPlum, 0.21 * orbShadowMask)
        let orbCaustic = exp(-pow((odS + 16) / 22, 2))
        c = mix(c, Palette.floorCaustic, 0.20 * orbCaustic)

        // 3) Sculpted Smoked-Amethyst Optical Glass Ring
        let off = ringOffset(x, y)
        let dist = hypot(off.0, off.1)
        let ringA = clamp01(0.5 - (dist - g.tube) / aa)
        if ringA > 0 { c = mix(c, shadeRing(x, y, off, dist), ringA) }

        // 4) Luminous Twilight-Iris Crystal Orb
        let dx = x - g.orbX, dy = y - g.orbY
        let dO = hypot(dx, dy)
        let orbA = clamp01(0.5 - (dO - g.orbRadius) / aa)
        if orbA > 0 { c = mix(c, shadeOrb(dx, dy, dO), orbA) }

        // Delicate ambient violet bloom immediately around the orb
        let halo = max(0, dO - g.orbRadius)
        c = mix(c, Palette.orbGlow, 0.09 * exp(-halo / 20) * (1 - orbA))

        // 5) Porcelain squircle framing: crisp outer cool-slate hairline + inner top highlight bevel
        let inside = max(0, -sd)
        let top = 0.5 + 0.5 * (y / g.body)
        let outerEdge = exp(-inside / max(2.2, aa * 1.1))
        c = mix(c, hex(0xBCB8D0), outerEdge * (0.34 - 0.15 * top) * (1 - 0.35 * g.tiny))
        let innerBevel = exp(-pow((inside - max(3.5, aa * 1.6)) / max(2.4, aa * 1.1), 2))
        c = mix(c, Vec3(1, 1, 1), innerBevel * (0.30 + 0.56 * top * top) * (1 - 0.35 * g.tiny))

        c = Vec3(shoulder(c.x), shoulder(c.y), shoulder(c.z))
        let a = bodyA + shadowA * (1 - bodyA)
        let sc = Palette.shadowPlum * 0.38
        let r = c.x * bodyA + sc.x * shadowA * (1 - bodyA)
        let gr = c.y * bodyA + sc.y * shadowA * (1 - bodyA)
        let b = c.z * bodyA + sc.z * shadowA * (1 - bodyA)
        return SIMD4(r, gr, b, a)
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
