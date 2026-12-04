// SPDX-License-Identifier: GPL-2.0-or-later
// swift Scripts/make-icon.swift Resources/icon.svg out.png
import AppKit
let n = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                              isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSImage(contentsOfFile: CommandLine.arguments[1])!.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
