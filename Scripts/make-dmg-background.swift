#!/usr/bin/env swift
// Renders the Finder background artwork for the installer disk image.
//
// Usage: swift Scripts/make-dmg-background.swift <output.png> [scale]
//
// The artwork deliberately contains no app or folder icon: Finder draws those
// itself at the coordinates set by Scripts/make-dmg.sh. It only provides the
// arrow, the instruction text and the notes below the icons.

import AppKit
import Foundation

// Keep in sync with the window size and icon coordinates in make-dmg.sh.
let canvasWidth: CGFloat = 660
let canvasHeight: CGFloat = 400
let arrowY: CGFloat = 185
let arrowStartX: CGFloat = 236
let arrowEndX: CGFloat = 424

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Draws `text` with its top edge `top` points below the top of the canvas.
func draw(_ text: String, font: NSFont, color: NSColor, top: CGFloat) {
    let string = NSAttributedString(string: text, attributes: [
        .font: font,
        .foregroundColor: color
    ])
    let size = string.size()
    let x = (canvasWidth - size.width) / 2
    string.draw(at: CGPoint(x: x, y: canvasHeight - top - size.height))
}

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    FileHandle.standardError.write(Data("Usage: make-dmg-background.swift <output.png> [scale]\n".utf8))
    exit(2)
}
let outputURL = URL(fileURLWithPath: arguments[1])
let scale = max(1, arguments.count > 2 ? (Int(arguments[2]) ?? 1) : 1)

guard let representation = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvasWidth) * scale,
    pixelsHigh: Int(canvasHeight) * scale,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: representation) else {
    FileHandle.standardError.write(Data("Unable to create a \(scale)x bitmap context\n".utf8))
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

// Window background: a soft top-to-bottom wash so Finder's black icon labels
// stay readable in both light and dark appearance.
let canvas = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
NSGradient(colors: [color(0xFFFFFF), color(0xF4F5F7)])?.draw(in: canvas, angle: -90)

// Title and the drag instruction.
draw("安装 TNT go", font: .systemFont(ofSize: 23, weight: .semibold), color: color(0x1D1D1F), top: 38)
draw("将左侧图标拖到右侧的「应用程序」文件夹", font: .systemFont(ofSize: 13), color: color(0x6E6E73), top: 76)

// Arrow between the two icons, in the accent gradient of the app icon.
let arrowColor = color(0xFF5F3D)
let shaft = NSBezierPath()
shaft.move(to: CGPoint(x: arrowStartX, y: canvasHeight - arrowY))
shaft.line(to: CGPoint(x: arrowEndX - 12, y: canvasHeight - arrowY))
shaft.lineWidth = 3
shaft.lineCapStyle = .round
arrowColor.setStroke()
shaft.stroke()

let head = NSBezierPath()
head.move(to: CGPoint(x: arrowEndX - 16, y: canvasHeight - arrowY + 11))
head.line(to: CGPoint(x: arrowEndX, y: canvasHeight - arrowY))
head.line(to: CGPoint(x: arrowEndX - 16, y: canvasHeight - arrowY - 11))
head.lineWidth = 3
head.lineCapStyle = .round
head.lineJoinStyle = .round
arrowColor.setStroke()
head.stroke()

// Notes below the icons.
let noteFont = NSFont.systemFont(ofSize: 11)
draw("首次启动后，在「设置 → 触屏」安装并启用原生触屏驱动", font: noteFont, color: color(0x8E8E93), top: 322)
draw("软件音量驱动可在「设置 → 设备」中安装 · 需要 macOS 27 或更高版本", font: noteFont, color: color(0x8E8E93), top: 342)

NSGraphicsContext.restoreGraphicsState()

guard let png = representation.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("Unable to encode PNG data\n".utf8))
    exit(1)
}
do {
    try png.write(to: outputURL)
} catch {
    FileHandle.standardError.write(Data("Unable to write \(outputURL.path): \(error.localizedDescription)\n".utf8))
    exit(1)
}
