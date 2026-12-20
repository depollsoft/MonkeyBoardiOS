#!/usr/bin/env swift
// Render an unmasked legacy icon and the two system appearances for the in-app mark.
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
    struct FillSpecialization: Decodable {
        struct Fill: Decodable { let solid: String? }
        let appearance: String?
        let value: Fill
    }
    let groups: [Group]
    let fillSpecializations: [FillSpecialization]
    enum CodingKeys: String, CodingKey {
        case groups
        case fillSpecializations = "fill-specializations"
    }
}

let icon = try JSONDecoder().decode(Icon.self, from: input)
guard let solid = icon.fillSpecializations.first(where: { $0.appearance == nil })?.value.solid,
      solid.hasPrefix("srgb:") else {
    fatalError("The legacy icon requires a solid sRGB default fill")
}
let components = solid.dropFirst("srgb:".count).split(separator: ",").compactMap { Double($0) }
guard components.count == 4 else { fatalError("Invalid sRGB fill: \(solid)") }
let color = NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1)
let layers = try icon.groups.reversed().flatMap(\.layers).map { layer in
    let url = document.appendingPathComponent("Assets").appendingPathComponent(layer.imageName)
    let data = try Data(contentsOf: url)
    guard let image = NSImage(data: data) else { fatalError("Cannot render \(url)") }
    return image
}

func renderFallback() throws {
    let width = 1024
    let file = "AppIcon.appiconset/AppIcon.png"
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

try renderFallback()

// Use the same appearance renderer as the Home Screen, including its dark backing.
let xcode = Process()
xcode.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
xcode.arguments = ["-p"]
let output = Pipe()
xcode.standardOutput = output
try xcode.run()
xcode.waitUntilExit()
let developer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
let renderer = URL(fileURLWithPath: developer).deletingLastPathComponent()
    .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool")
for (style, name) in [("Default", "Mark"), ("Dark", "Mark-Dark")] {
    let target = root.appendingPathComponent("App/Assets.xcassets/Mark.imageset/\(name).png")
    let export = Process()
    export.executableURL = renderer
    export.arguments = [document.path, "--export-image", "--output-file", target.path,
                        "--platform", "iOS", "--rendition", style,
                        "--width", "240", "--height", "240", "--scale", "1"]
    try export.run()
    export.waitUntilExit()
    guard export.terminationStatus == 0 else { exit(export.terminationStatus) }
}
