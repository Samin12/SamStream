// Regenerate the checked-in catalogs on macOS with `swift apple/Brand/Generate.swift`.
// The icon and in-app mark share the same editable SVG paths.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let assets = source.deletingLastPathComponent().appendingPathComponent("Assets")
let svg = try String(contentsOf: source.appendingPathComponent("SamStream.svg"), encoding: .utf8)
let tile = svg.range(of: #"<g id="tile">[\s\S]*?</g>"#, options: .regularExpression)!
let mark = svg.replacingCharacters(in: tile, with: "")
    .replacingOccurrences(of: "0 0 1024 1024", with: "128 128 768 768")
let iconImage = NSImage(data: Data(svg.utf8))!
let markImage = NSImage(data: Data(mark.utf8))!
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// All drawing is in a 1024-point design grid, including the Dock's outer margin.
func draw(_ size: Int, opaque: Bool = false, _ render: (CGContext) -> Void) -> CGImage {
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    ctx.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    render(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
let ios = draw(2048, opaque: true) { _ in iconImage.draw(in: full) }
let inline = draw(1536) { _ in markImage.draw(in: full) }
let mac = draw(2048) { ctx in
    let frame = full.insetBy(dx: 100, dy: 100)
    let mask = RoundedRectangle(cornerRadius: 183, style: .continuous).path(in: frame).cgPath
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 46,
                  color: CGColor(gray: 0, alpha: 0.34))
    ctx.addPath(mask)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(mask)
    ctx.clip()
    iconImage.draw(in: frame)
    ctx.addPath(mask)
    ctx.setLineWidth(9)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.17))
    ctx.strokePath()
}

typealias Entry = [String: String]
let info: [String: Any] = ["version": 1, "author": "xcode"]

func write(_ folder: URL, _ contents: [String: Any]) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    data.append(0x0A)
    try data.write(to: folder.appendingPathComponent("Contents.json"))
}

func catalog(_ name: String, set: String) throws -> URL {
    let catalog = assets.appendingPathComponent(name + ".xcassets")
    try write(catalog, ["info": info])
    let folder = catalog.appendingPathComponent(set)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

func png(_ image: CGImage, _ size: Int, _ url: URL, opaque: Bool = false, white: Bool = false) {
    let output = draw(size, opaque: opaque) { ctx in
        ctx.draw(image, in: full)
        // Preserve the resampled silhouette and play cutout on the white rail glyph.
        if white {
            ctx.setBlendMode(.sourceIn)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(full)
        }
    }
    let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, output, nil)
    precondition(CGImageDestinationFinalize(file), "PNG export failed")
}

let iOSSet = try catalog("iOS", set: "AppIcon.appiconset")
let iOSName = "SamStream.png"
png(ios, 1024, iOSSet.appendingPathComponent(iOSName), opaque: true)
try write(iOSSet, ["info": info, "images": [
    ["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": iOSName]
]])

let macSet = try catalog("macOS", set: "AppIcon.appiconset")
var macEntries: [Entry] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "SamStream-\(size)@\(scale)x.png"
        png(mac, size * scale, macSet.appendingPathComponent(name))
        macEntries.append(["idiom": "mac", "scale": "\(scale)x",
                           "size": "\(size)x\(size)", "filename": name])
    }
}
try write(macSet, ["info": info, "images": macEntries])

for markName in ["BrandMark", "RailMark"] {
    let markSet = try catalog("Media", set: "\(markName).imageset")
    var entries: [Entry] = []
    for scale in [1, 2, 3] {
        let name = "\(markName)@\(scale)x.png"
        png(inline, 192 * scale, markSet.appendingPathComponent(name), white: markName == "RailMark")
        entries.append(["idiom": "universal", "scale": "\(scale)x", "filename": name])
    }
    try write(markSet, ["info": info, "images": entries,
                        "properties": ["template-rendering-intent": "original"]])
}
