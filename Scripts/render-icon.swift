#!/usr/bin/env swift
// Render the Icon Composer source layers as opaque, unmasked legacy and in-app icons.
// Run from the project root on macOS.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let document = root.appendingPathComponent("App/AppIcon.icon")
let input = try Data(contentsOf: document.appendingPathComponent("icon.json"))

struct Icon: Decodable {
    struct Group: Decodable {
        struct Layer: Decodable {
            let imageName: String
            enum CodingKeys: String, CodingKey { case imageName = "image-name" }
        }
        let layers: [Layer]
    }
    struct Fill: Decodable {
        struct Value: Decodable { let solid: String }
        let value: Value
    }
    let groups: [Group]
    let fills: [Fill]
    enum CodingKeys: String, CodingKey { case groups, fills = "fill-specializations" }
}

let icon = try JSONDecoder().decode(Icon.self, from: input)
let components = icon.fills[0].value.solid.dropFirst("srgb:".count).split(separator: ",").compactMap { Double($0) }
let color = NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1)
let layers = try icon.groups.reversed().flatMap(\.layers).map { layer in
    let url = document.appendingPathComponent("Assets").appendingPathComponent(layer.imageName)
    let data = try Data(contentsOf: url)
    guard let image = NSImage(data: data) else { fatalError("Cannot render \(url)") }
    return image
}

for (width, file) in [(1024, "AppIcon.appiconset/AppIcon.png"), (240, "Mark.imageset/Mark.png")] {
    let bitmap = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bounds = NSRect(x: 0, y: 0, width: width, height: width)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    color.setFill()
    bounds.fill()
    for image in layers { image.draw(in: bounds) }
    NSGraphicsContext.restoreGraphicsState()
    let rep = NSBitmapImageRep(cgImage: bitmap.makeImage()!)
    let output = root.appendingPathComponent("App/Assets.xcassets").appendingPathComponent(file)
    try rep.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
}
