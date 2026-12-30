#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

// Generates all 10 required macOS HIG AppIcon PNGs for Tiba Tiba Notch.
// Usage: swift Scripts/generate_app_icon.swift

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func makeSquirclePath(center: CGPoint, halfSize: CGFloat, exponent: CGFloat = 4.6, segments: Int = 256) -> CGPath {
    let path = CGMutablePath()
    let invExp = 2.0 / exponent
    for i in 0..<segments {
        let theta = (CGFloat(i) / CGFloat(segments)) * (.pi * 2.0)
        let ct = cos(theta)
        let st = sin(theta)
        let x = center.x + halfSize * (ct >= 0 ? 1 : -1) * pow(abs(ct), invExp)
        let y = center.y + halfSize * (st >= 0 ? 1 : -1) * pow(abs(st), invExp)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

func makeWingedNotchPath(width bw: CGFloat, height bh: CGFloat) -> CGPath {
    let hw = bw * 0.5
    let hh = bh * 0.5
    let wingY = -hh + bh * 0.34
    let chinTopY = wingY + bh * 0.23
    let chinBotCornerY = hh - bh * 0.26

    let path = CGMutablePath()
    path.move(to: CGPoint(x: -hw * 0.78, y: -hh))
    path.addLine(to: CGPoint(x: hw * 0.78, y: -hh))
    path.addCurve(
        to: CGPoint(x: hw, y: wingY - bh * 0.03),
        control1: CGPoint(x: hw * 0.93, y: -hh),
        control2: CGPoint(x: hw, y: -hh + bh * 0.13)
    )
    path.addQuadCurve(
        to: CGPoint(x: hw * 0.97, y: wingY),
        control: CGPoint(x: hw, y: wingY)
    )
    path.addLine(to: CGPoint(x: hw * 0.66, y: wingY))
    path.addCurve(
        to: CGPoint(x: hw * 0.51, y: chinTopY),
        control1: CGPoint(x: hw * 0.56, y: wingY),
        control2: CGPoint(x: hw * 0.525, y: wingY + bh * 0.09)
    )
    path.addLine(to: CGPoint(x: hw * 0.47, y: chinBotCornerY))
    path.addCurve(
        to: CGPoint(x: hw * 0.34, y: hh),
        control1: CGPoint(x: hw * 0.46, y: hh - bh * 0.04),
        control2: CGPoint(x: hw * 0.42, y: hh)
    )
    path.addLine(to: CGPoint(x: -hw * 0.34, y: hh))
    path.addCurve(
        to: CGPoint(x: -hw * 0.47, y: chinBotCornerY),
        control1: CGPoint(x: -hw * 0.42, y: hh),
        control2: CGPoint(x: -hw * 0.46, y: hh - bh * 0.04)
    )
    path.addLine(to: CGPoint(x: -hw * 0.51, y: chinTopY))
    path.addCurve(
        to: CGPoint(x: -hw * 0.66, y: wingY),
        control1: CGPoint(x: -hw * 0.525, y: wingY + bh * 0.09),
        control2: CGPoint(x: -hw * 0.56, y: wingY)
    )
    path.addLine(to: CGPoint(x: -hw * 0.97, y: wingY))
    path.addQuadCurve(
        to: CGPoint(x: -hw, y: wingY - bh * 0.03),
        control: CGPoint(x: -hw, y: wingY)
    )
    path.addCurve(
        to: CGPoint(x: -hw * 0.78, y: -hh),
        control1: CGPoint(x: -hw, y: -hh + bh * 0.13),
        control2: CGPoint(x: -hw * 0.93, y: -hh)
    )
    path.closeSubpath()
    return path
}

func makeBitmapContext(pixelSize: Int) -> CGContext {
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    return CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    )!
}

func renderMasterIcon(pixelSize: Int) -> CGImage {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // 1. Apple macOS HIG Squircle (824x824 centered at 512,512 -> 100px safe margin)
    let squircle = makeSquirclePath(center: CGPoint(x: 512, y: 512), halfSize: 412, exponent: 5.2)

    // Ambient squircle contact shadow (contained cleanly within 100px margin)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 26 * scale, color: rgba(0, 0, 0, 0.28))
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(255, 255, 255, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Porcelain Platinum Studio Tile vertical gradient (#FFFFFF -> #F5F7FB -> #E4E9F2)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let tileGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(255, 255, 255, 1.0),
            rgba(245, 247, 251, 1.0),
            rgba(228, 233, 242, 1.0)
        ] as CFArray,
        locations: [0.0, 0.50, 1.0]
    )!
    ctx.drawLinearGradient(
        tileGradient,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Subtle inner top glass highlight
    let highlightGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(255, 255, 255, 0.90), rgba(255, 255, 255, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        highlightGradient,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 740),
        options: []
    )
    ctx.restoreGState()

    // Crisp 2px outer perimeter stroke for sharp light/dark contrast
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(15, 23, 42, 0.10))
    ctx.setLineWidth(2.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle 1.5px inner top rim highlight
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let innerSquircle = makeSquirclePath(center: CGPoint(x: 512, y: 511), halfSize: 410.5, exponent: 5.2)
    ctx.addPath(innerSquircle)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.90))
    ctx.setLineWidth(2.0)
    ctx.strokePath()
    ctx.restoreGState()

    // 2. Iconic Winged Tiba Tiba Notch Mascot (optical center, Y-flipped to match SwiftUI Y-down coords)
    let bw: CGFloat = 664
    let bh: CGFloat = 282
    let mascotPath = makeWingedNotchPath(width: bw, height: bh)

    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1, y: -1)

    // Soft drop shadow beneath the black winged notch
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 28 * scale, color: rgba(15, 23, 42, 0.24))
    ctx.addPath(mascotPath)
    ctx.setFillColor(rgba(11, 13, 18, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Matte obsidian fill (#1B1F28 top -> #0B0D12 bottom)
    ctx.saveGState()
    ctx.addPath(mascotPath)
    ctx.clip()

    let bodyGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(27, 31, 40, 1.0), rgba(11, 13, 18, 1.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bodyGradient,
        start: CGPoint(x: 0, y: -bh * 0.5),
        end: CGPoint(x: 0, y: bh * 0.5),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Subtle top specular sheen
    let sheenGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(255, 255, 255, 0.11), rgba(255, 255, 255, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        sheenGradient,
        start: CGPoint(x: 0, y: -bh * 0.5),
        end: CGPoint(x: 0, y: -bh * 0.05),
        options: []
    )
    ctx.restoreGState()

    // Delicate 2.5px rim stroke (white 22% top -> Tiba Blue 35% bottom)
    ctx.saveGState()
    ctx.addPath(mascotPath)
    ctx.setLineWidth(2.5)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(255, 255, 255, 0.22), rgba(10, 132, 255, 0.35)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGradient,
        start: CGPoint(x: 0, y: -bh * 0.5),
        end: CGPoint(x: 0, y: bh * 0.5),
        options: []
    )
    ctx.restoreGState()

    // 3. Signature Winking Face (clipped inside winged notch silhouette)
    ctx.saveGState()
    ctx.addPath(mascotPath)
    ctx.clip()

    let eyeY = bh * 0.02
    let leftX = -bw * 0.098
    let rightX = bw * 0.130

    // 3 Golden-Orange Sparks (#FFB81C) spaced cleanly upper-left of wink chevron inside silhouette
    let sparkOrigin = CGPoint(x: leftX - bw * 0.030, y: eyeY - bh * 0.11)
    ctx.setStrokeColor(rgba(255, 184, 28, 1.0))
    ctx.setLineWidth(bh * 0.056)
    ctx.setLineCap(.round)
    for degrees in [-96.0, -133.0, -170.0] {
        let rad = CGFloat(degrees * .pi / 180.0)
        let innerR = bh * 0.125
        let outerR = bh * 0.232
        ctx.beginPath()
        ctx.move(to: CGPoint(x: sparkOrigin.x + cos(rad) * innerR, y: sparkOrigin.y + sin(rad) * innerR))
        ctx.addLine(to: CGPoint(x: sparkOrigin.x + cos(rad) * outerR, y: sparkOrigin.y + sin(rad) * outerR))
        ctx.strokePath()
    }

    // Left eye wink chevron '>' (#FFFFFF)
    let cw = bh * 0.095
    let ch = bh * 0.105
    ctx.setStrokeColor(rgba(255, 255, 255, 1.0))
    ctx.setLineWidth(bh * 0.088)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: leftX - cw, y: eyeY - ch))
    ctx.addLine(to: CGPoint(x: leftX + cw, y: eyeY))
    ctx.addLine(to: CGPoint(x: leftX - cw, y: eyeY + ch))
    ctx.strokePath()

    // Centered smile arc '◡' (#FFFFFF)
    let smileR = bh * 0.145
    let smileCenter = CGPoint(x: bw * 0.005, y: bh * 0.24 - smileR * 0.65)
    ctx.setStrokeColor(rgba(255, 255, 255, 1.0))
    ctx.setLineWidth(bh * 0.082)
    ctx.setLineCap(.round)
    ctx.beginPath()
    ctx.addArc(
        center: smileCenter,
        radius: smileR,
        startAngle: 28.0 * .pi / 180.0,
        endAngle: 152.0 * .pi / 180.0,
        clockwise: false
    )
    ctx.strokePath()

    // Right eye vibrant Tiba Blue dot (#2699FF top -> #0070F3 bottom)
    let dotD = bh * 0.255
    let dotRect = CGRect(x: rightX - dotD * 0.5, y: eyeY - dotD * 0.5, width: dotD, height: dotD)
    ctx.saveGState()
    ctx.addEllipse(in: dotRect)
    ctx.clip()
    let eyeGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(38, 153, 255, 1.0), rgba(10, 132, 255, 1.0), rgba(0, 112, 243, 1.0)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        eyeGradient,
        start: CGPoint(x: rightX, y: dotRect.minY),
        end: CGPoint(x: rightX, y: dotRect.maxY),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // end face clip
    ctx.restoreGState() // end Y-flipped mascot space

    return ctx.makeImage()!
}

func downsample(_ source: CGImage, to pixelSize: Int) -> CGImage {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.draw(source, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG for \(url.lastPathComponent)")
    }
    try data.write(to: url, options: .atomic)
}

let scriptURL = URL(fileURLWithPath: #filePath)
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let outputDir = repoRoot
    .appendingPathComponent("Resources", isDirectory: true)
    .appendingPathComponent("Assets.xcassets", isDirectory: true)
    .appendingPathComponent("AppIcon.appiconset", isDirectory: true)

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let master1024 = renderMasterIcon(pixelSize: 1024)

let specs: [(filename: String, pixels: Int, useDownsample: Bool)] = [
    ("icon_16x16.png", 16, true),
    ("icon_16x16@2x.png", 32, true),
    ("icon_32x32.png", 32, true),
    ("icon_32x32@2x.png", 64, true),
    ("icon_128x128.png", 128, false),
    ("icon_128x128@2x.png", 256, false),
    ("icon_256x256.png", 256, false),
    ("icon_256x256@2x.png", 512, false),
    ("icon_512x512.png", 512, false),
    ("icon_512x512@2x.png", 1024, false)
]

var renderedBySize: [Int: CGImage] = [1024: master1024]

for spec in specs {
    let image: CGImage
    if let cached = renderedBySize[spec.pixels] {
        image = cached
    } else if spec.useDownsample {
        image = downsample(master1024, to: spec.pixels)
        renderedBySize[spec.pixels] = image
    } else {
        image = renderMasterIcon(pixelSize: spec.pixels)
        renderedBySize[spec.pixels] = image
    }

    let destination = outputDir.appendingPathComponent(spec.filename)
    try writePNG(image, to: destination)
    print("Generated \(spec.filename) (\(image.width)x\(image.height))")
}
