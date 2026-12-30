#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

// Generates crisp official toolbar/store icons for the Zen / Firefox companion extension.
// Usage: swift Scripts/generate_extension_icons.swift

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func makeSquirclePath(center: CGPoint, halfSize: CGFloat, exponent: CGFloat = 5.2, segments: Int = 256) -> CGPath {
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

    // Slightly tighter margin (halfSize 472 -> 40px padding) so toolbar icons stay crisp and readable.
    let squircle = makeSquirclePath(center: CGPoint(x: 512, y: 512), halfSize: 472, exponent: 5.2)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 18 * scale, color: rgba(0, 0, 0, 0.24))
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
        start: CGPoint(x: 512, y: 984),
        end: CGPoint(x: 512, y: 40),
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
        start: CGPoint(x: 512, y: 984),
        end: CGPoint(x: 512, y: 760),
        options: []
    )
    ctx.restoreGState()

    // Crisp outer perimeter stroke for sharp light/dark toolbar contrast
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(15, 23, 42, 0.14))
    ctx.setLineWidth(3.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle inner top rim highlight
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let innerSquircle = makeSquirclePath(center: CGPoint(x: 512, y: 511), halfSize: 470, exponent: 5.2)
    ctx.addPath(innerSquircle)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.90))
    ctx.setLineWidth(2.5)
    ctx.strokePath()
    ctx.restoreGState()

    // Iconic Winged Tiba Tiba Notch Mascot (optical center, Y-flipped)
    let bw: CGFloat = 752
    let bh: CGFloat = 320
    let mascotPath = makeWingedNotchPath(width: bw, height: bh)

    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1, y: -1)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 28 * scale, color: rgba(15, 23, 42, 0.24))
    ctx.addPath(mascotPath)
    ctx.setFillColor(rgba(11, 13, 18, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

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

    // Rim stroke (white 22% top -> Tiba Blue 35% bottom)
    ctx.saveGState()
    ctx.addPath(mascotPath)
    ctx.setLineWidth(3.0)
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

    // Signature Winking Face
    ctx.saveGState()
    ctx.addPath(mascotPath)
    ctx.clip()

    let eyeY = bh * 0.02
    let leftX = -bw * 0.098
    let rightX = bw * 0.130

    // 3 Golden-Orange Sparks (#FFB81C)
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

    // Right eye vibrant Tiba Blue dot (#2699FF -> #0A84FF -> #0070F3)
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

    ctx.restoreGState()
    ctx.restoreGState()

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
    .appendingPathComponent("CompanionExtension", isDirectory: true)
    .appendingPathComponent("ytmusic-bridge-firefox", isDirectory: true)
    .appendingPathComponent("icons", isDirectory: true)

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let master1024 = renderMasterIcon(pixelSize: 1024)

for size in [16, 32, 48, 96, 128] {
    let image = downsample(master1024, to: size)
    let filename = "icon-\(size).png"
    try writePNG(image, to: outputDir.appendingPathComponent(filename))
    print("Generated \(filename) (\(image.width)x\(image.height))")
}
