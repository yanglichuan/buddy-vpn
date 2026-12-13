#!/usr/bin/env swift
//
// 生成应用图标 Resources/AppIcon.icns
// 用法：swift scripts/make_icon.swift
//
import AppKit

let size = 1024
let outDir = FileManager.default.currentDirectoryPath + "/Resources"
let pngPath = outDir + "/AppIcon-1024.png"

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
}

let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

// 圆角底板 + 与 App 内一致的渐变
let inset: CGFloat = 96
let rect = NSRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
let plate = NSBezierPath(roundedRect: rect, xRadius: 210, yRadius: 210)
let gradient = NSGradient(colors: [color(0x5B8CFF), color(0xB07CFF)])!
gradient.draw(in: plate, angle: -45)

// 顶部高光
let highlight = NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0.0)])!
highlight.draw(in: plate, angle: -90)

// 闪电符号（与菜单栏图标一致）
if let symbol = NSImage(systemSymbolName: "bolt.horizontal.fill", accessibilityDescription: nil) {
    let config = NSImage.SymbolConfiguration(pointSize: 460, weight: .bold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let tinted = symbol.withSymbolConfiguration(config) {
        let sz = tinted.size
        let target = NSRect(x: (CGFloat(size) - sz.width) / 2,
                            y: (CGFloat(size) - sz.height) / 2,
                            width: sz.width,
                            height: sz.height)
        tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
}

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    print("✗ 渲染失败")
    exit(1)
}

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
do {
    try png.write(to: URL(fileURLWithPath: pngPath))
    print("✓ \(pngPath)")
} catch {
    print("✗ 写入失败：\(error)")
    exit(1)
}
