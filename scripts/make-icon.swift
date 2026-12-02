#!/usr/bin/env swift
// Draws the Halcyon app icon ("calm after the storm": two scattered photos behind one straight photo of a
// sunset over still water) and writes every macOS size into App/Assets.xcassets/AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift [output-dir]
import AppKit
import CoreGraphics
import Foundation

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// A photo print centred at the origin of the current transform.
func photo(_ ctx: CGContext, size: CGSize, border: CGFloat, shadow: CGFloat, inner: (CGRect) -> Void) {
    let outer = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -shadow * 0.5), blur: shadow, color: rgb(0x0B1230, 0.45))
    ctx.addPath(rounded(outer, 22)); ctx.setFillColor(rgb(0xFBF8F2)); ctx.fillPath()
    ctx.restoreGState()
    let pic = outer.insetBy(dx: border, dy: border)
    ctx.saveGState()
    ctx.addPath(rounded(pic, 10)); ctx.clip()
    inner(pic)
    ctx.restoreGState()
}

func drawIcon(_ ctx: CGContext) {
    // macOS icon grid: 824 pt rounded square inside 1024, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(rounded(tile, 185)); ctx.setFillColor(rgb(0x1E2A4A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(rounded(tile, 185)); ctx.clip()
    linear(ctx, [rgb(0x34497A), rgb(0x1B2545)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    // A faint glow behind the photos.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [rgb(0xFFB27A, 0.28), rgb(0xFFB27A, 0)] as CFArray, locations: nil)!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 520), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 520), endRadius: 420, options: [])

    let size = CGSize(width: 500, height: 410)
    // The storm: two photos knocked askew behind.
    for (center, angle, colors) in [
        (CGPoint(x: 470, y: 560), 13.0, [rgb(0x8E9BB8), rgb(0x6A7796)]),
        (CGPoint(x: 560, y: 575), -10.0, [rgb(0x9FB4C4), rgb(0x768FA3)]),
    ] {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: CGFloat(angle) * .pi / 180)
        photo(ctx, size: size, border: 22, shadow: 18) { r in
            linear(ctx, colors, from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY))
        }
        ctx.restoreGState()
    }

    // The calm: one straight photo of a sunset over still water.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 470)
    photo(ctx, size: size, border: 22, shadow: 30) { r in
        let horizon = r.minY + r.height * 0.44
        // Sky
        linear(ctx, [rgb(0xF6765E), rgb(0xFDB97D), rgb(0xFFE1A8)],
               from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: horizon))
        // Sun, half set
        ctx.saveGState()
        ctx.clip(to: CGRect(x: r.minX, y: horizon, width: r.width, height: r.maxY - horizon))
        ctx.setFillColor(rgb(0xFFF4D6))
        ctx.fillEllipse(in: CGRect(x: r.midX - 78, y: horizon - 78, width: 156, height: 156))
        ctx.restoreGState()
        // Sea
        ctx.saveGState()
        ctx.clip(to: CGRect(x: r.minX, y: r.minY, width: r.width, height: horizon - r.minY))
        linear(ctx, [rgb(0x7FB7DD), rgb(0x3F78AE)],
               from: CGPoint(x: r.midX, y: horizon), to: CGPoint(x: r.midX, y: r.minY))
        ctx.restoreGState()
        // Still reflection
        ctx.setFillColor(rgb(0xFFE7B8, 0.9))
        for (i, w) in [CGFloat(190), 128, 72].enumerated() {
            let y = horizon - 26 - CGFloat(i) * 30
            ctx.addPath(rounded(CGRect(x: r.midX - w / 2, y: y - 6, width: w, height: 12), 6))
            ctx.fillPath()
        }
    }
    ctx.restoreGState()
    ctx.restoreGState()
}

func render(_ pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
              : "App/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(points * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
let catalog = out.deletingLastPathComponent().appendingPathComponent("Contents.json")
if !FileManager.default.fileExists(atPath: catalog.path) {
    try #"{"info":{"author":"xcode","version":1}}"#.write(to: catalog, atomically: true, encoding: .utf8)
}
print("Wrote \(images.count) icons to \(out.path)")
