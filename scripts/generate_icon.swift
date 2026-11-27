#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir> [optional_preview_png]\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

/// Studio-grade macOS squircle icon harmonized with Arbor & Lumen:
/// - Clean alabaster-pearl squircle canvas with soft studio depth
/// - Sculptural floating periwinkle-iris Dock capsule cradling 3 warm pastel app tiles
/// - Iridescent sapphire-lavender Liquid Glass Orb floating cleanly above with crisp airy separation
func renderIcon(px: Int) -> Data {
    let size = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let inset = size * 0.088
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.228
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // 1) Soft ambient squircle shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.016),
        blur: size * 0.036,
        color: CGColor(red: 0.20, green: 0.24, blue: 0.42, alpha: 0.22)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.985, green: 0.99, blue: 1.0, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle interior
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 2) Luminous Pearl-Alabaster Background Gradient
    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            CGColor(red: 0.958, green: 0.968, blue: 0.995, alpha: 1.0),
            CGColor(red: 0.902, green: 0.922, blue: 0.980, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 0.56, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: size * 0.5, y: rect.maxY),
        end: CGPoint(x: size * 0.5, y: rect.minY),
        options: []
    )

    // Soft pastel violet-blue ambient studio glow
    let auraGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.48, green: 0.56, blue: 1.0, alpha: 0.16),
            CGColor(red: 0.68, green: 0.54, blue: 0.98, alpha: 0.06),
            CGColor(red: 0.68, green: 0.54, blue: 0.98, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawRadialGradient(
        auraGrad,
        startCenter: CGPoint(x: size * 0.50, y: size * 0.56),
        startRadius: 0,
        endCenter: CGPoint(x: size * 0.50, y: size * 0.56),
        endRadius: size * 0.42,
        options: []
    )

    let orbRadius = rect.width * 0.215
    let orbCenter = CGPoint(x: size * 0.5, y: rect.minY + rect.height * 0.645)
    let orbRect = CGRect(x: orbCenter.x - orbRadius, y: orbCenter.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2)
    let haloRadius = orbRadius * 1.36

    // 3) Delicate Orbital Halo Ring — drawn FIRST so it cleanly sits BEHIND both the Dock & the Orb!
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 0.46, green: 0.52, blue: 0.96, alpha: 0.24))
    ctx.setLineWidth(max(1.2, size * 0.013))
    ctx.setLineCap(.round)
    // Open graceful upper arc (avoids crossing into the Dock capsule!)
    ctx.addArc(center: orbCenter, radius: haloRadius, startAngle: -.pi * 0.16, endAngle: .pi * 1.16, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // 4) Sculptural Periwinkle-Violet Dock Capsule (Clean airy gap beneath the floating Orb)
    let dockW = rect.width * 0.72
    let dockH = rect.height * 0.245
    let dockX = size * 0.5 - dockW / 2
    let dockY = rect.minY + rect.height * 0.125
    let dockRect = CGRect(x: dockX, y: dockY, width: dockW, height: dockH)
    let dockPath = CGPath(roundedRect: dockRect, cornerWidth: dockH / 2, cornerHeight: dockH / 2, transform: nil)

    // Lush colored drop shadow under Dock capsule
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.022),
        blur: size * 0.052,
        color: CGColor(red: 0.34, green: 0.40, blue: 0.94, alpha: 0.36)
    )
    ctx.addPath(dockPath)
    ctx.setFillColor(CGColor(red: 0.44, green: 0.50, blue: 0.98, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Smooth vertical periwinkle-to-iris gradient inside Dock capsule (zero diagonal artifact!)
    ctx.saveGState()
    ctx.addPath(dockPath)
    ctx.clip()
    let dockGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.56, green: 0.64, blue: 1.00, alpha: 1.0),
            CGColor(red: 0.42, green: 0.48, blue: 0.96, alpha: 1.0),
            CGColor(red: 0.35, green: 0.39, blue: 0.90, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        dockGrad,
        start: CGPoint(x: size * 0.5, y: dockRect.maxY),
        end: CGPoint(x: size * 0.5, y: dockRect.minY),
        options: []
    )

    // Subtle soft top glass sheen
    let sheenGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.34),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        sheenGrad,
        start: CGPoint(x: size * 0.5, y: dockRect.maxY),
        end: CGPoint(x: size * 0.5, y: dockRect.midY),
        options: []
    )
    ctx.restoreGState()

    // Crisp specular edge around Dock capsule
    ctx.saveGState()
    ctx.addPath(dockPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.52))
    ctx.setLineWidth(max(1.0, size * 0.008))
    ctx.strokePath()
    ctx.restoreGState()

    // 5) Three Tactile Pastel App Squircle Tiles inside Dock (Coral, Sunlit Gold, Mint — harmonizing with Arbor!)
    let beadColors: [(CGFloat, CGFloat, CGFloat)] = [
        (1.00, 0.56, 0.45), // Warm Coral
        (1.00, 0.83, 0.40), // Sunlit Gold
        (0.32, 0.86, 0.70)  // Mint Teal
    ]
    let beadSize = dockH * 0.48
    let beadSpacing = dockW * 0.275
    for (i, rgb) in beadColors.enumerated() {
        let offsetIndex = CGFloat(i - 1)
        let bx = size * 0.5 + offsetIndex * beadSpacing
        let by = dockRect.midY
        let beadRect = CGRect(x: bx - beadSize / 2, y: by - beadSize / 2, width: beadSize, height: beadSize)
        let beadPath = CGPath(roundedRect: beadRect, cornerWidth: beadSize * 0.30, cornerHeight: beadSize * 0.30, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.007),
            blur: size * 0.016,
            color: CGColor(red: 0.14, green: 0.17, blue: 0.50, alpha: 0.32)
        )
        ctx.addPath(beadPath)
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Delicate top highlight inside each tile
        ctx.saveGState()
        ctx.addPath(beadPath)
        ctx.clip()
        let tileSheen = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.32),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            tileSheen,
            start: CGPoint(x: bx, y: beadRect.maxY),
            end: CGPoint(x: bx, y: beadRect.midY),
            options: []
        )
        ctx.restoreGState()
    }

    // 6) Hero Sculptural Iridescent Glass Orb (Rich sapphire-lavender-pearl depth, zero center artifact!)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.024),
        blur: size * 0.056,
        color: CGColor(red: 0.28, green: 0.34, blue: 0.84, alpha: 0.36)
    )
    ctx.setFillColor(CGColor(red: 0.58, green: 0.66, blue: 0.98, alpha: 1.0))
    ctx.fillEllipse(in: orbRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: orbRect)
    ctx.clip()

    // Rich silky pearl-to-indigo-violet glass sphere body (startRadius = 0 for spotless smooth core!)
    let orbBodyGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.99, green: 0.995, blue: 1.00, alpha: 1.0),
            CGColor(red: 0.78, green: 0.86, blue: 1.00, alpha: 1.0),
            CGColor(red: 0.52, green: 0.60, blue: 0.98, alpha: 1.0),
            CGColor(red: 0.42, green: 0.40, blue: 0.88, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 0.34, 0.72, 1.0]
    )!
    ctx.drawRadialGradient(
        orbBodyGrad,
        startCenter: CGPoint(x: orbCenter.x - orbRadius * 0.30, y: orbCenter.y + orbRadius * 0.34),
        startRadius: 0,
        endCenter: CGPoint(x: orbCenter.x + orbRadius * 0.12, y: orbCenter.y - orbRadius * 0.14),
        endRadius: orbRadius * 1.24,
        options: [.drawsAfterEndLocation]
    )

    // Warm sunset-peach internal caustic bounce light (echoing Lumen's warm pearl horizon!)
    let causticGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1.00, green: 0.84, blue: 0.76, alpha: 0.72),
            CGColor(red: 0.92, green: 0.70, blue: 0.98, alpha: 0.30),
            CGColor(red: 0.92, green: 0.70, blue: 0.98, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 0.50, 1.0]
    )!
    ctx.drawRadialGradient(
        causticGrad,
        startCenter: CGPoint(x: orbCenter.x + orbRadius * 0.32, y: orbCenter.y - orbRadius * 0.42),
        startRadius: 0,
        endCenter: CGPoint(x: orbCenter.x + orbRadius * 0.32, y: orbCenter.y - orbRadius * 0.42),
        endRadius: orbRadius * 0.80,
        options: []
    )

    // Soft glass highlight dome at upper-left
    let specRect = CGRect(
        x: orbCenter.x - orbRadius * 0.54,
        y: orbCenter.y + orbRadius * 0.18,
        width: orbRadius * 0.70,
        height: orbRadius * 0.48
    )
    let specGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.88),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.saveGState()
    ctx.addEllipse(in: specRect)
    ctx.clip()
    ctx.drawLinearGradient(
        specGrad,
        start: CGPoint(x: specRect.minX, y: specRect.maxY),
        end: CGPoint(x: specRect.maxX, y: specRect.minY),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // End orb clip

    // Delicate luminous rim on the Orb
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.82))
    ctx.setLineWidth(max(1.2, size * 0.011))
    ctx.strokeEllipse(in: orbRect)
    ctx.restoreGState()

    // 7) Tiny Mint-Emerald Satellite Jewel perched gracefully on the upper-right halo arc
    let satAngle: CGFloat = .pi * 0.22
    let satR = size * 0.036
    let satCenter = CGPoint(
        x: orbCenter.x + cos(satAngle) * haloRadius,
        y: orbCenter.y + sin(satAngle) * haloRadius
    )
    let satRect = CGRect(x: satCenter.x - satR, y: satCenter.y - satR, width: satR * 2, height: satR * 2)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.008),
        blur: size * 0.020,
        color: CGColor(red: 0.18, green: 0.78, blue: 0.56, alpha: 0.45)
    )
    ctx.setFillColor(CGColor(red: 0.28, green: 0.86, blue: 0.66, alpha: 1.0))
    ctx.fillEllipse(in: satRect)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.90))
    ctx.setLineWidth(max(0.9, size * 0.007))
    ctx.strokeEllipse(in: satRect)
    ctx.restoreGState()

    // Crisp outer porcelain bevel on the squircle
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.88))
    ctx.setLineWidth(max(1.2, size * 0.012))
    ctx.strokePath()

    ctx.restoreGState()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let data = renderIcon(px: px)
    try data.write(to: iconsetURL.appendingPathComponent(filename))
}

if CommandLine.arguments.count >= 3 {
    let previewURL = URL(fileURLWithPath: CommandLine.arguments[2])
    try renderIcon(px: 512).write(to: previewURL)
}
