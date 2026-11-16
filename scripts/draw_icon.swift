import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let directory = root.appendingPathComponent("A7C2/Resources/Assets.xcassets/AppIcon.appiconset")
let specifications: [(String, String, Int)] = [
    ("20x20", "2x", 40), ("20x20", "3x", 60), ("29x29", "2x", 58), ("29x29", "3x", 87),
    ("40x40", "2x", 80), ("40x40", "3x", 120), ("60x60", "2x", 120), ("60x60", "3x", 180), ("1024x1024", "1x", 1024),
    ("20x20", "1x", 20), ("20x20", "2x", 40), ("29x29", "1x", 29), ("29x29", "2x", 58),
    ("40x40", "1x", 40), ("40x40", "2x", 80), ("76x76", "1x", 76), ("76x76", "2x", 152), ("83.5x83.5", "2x", 167)
]
var entries: [[String: String]] = []
for (index, spec) in specifications.enumerated() {
    let image = NSImage(size: NSSize(width: spec.2, height: spec.2))
    image.lockFocus()
    let transform = NSAffineTransform(); transform.scale(by: CGFloat(spec.2) / 1024); transform.concat()
    NSColor(calibratedRed: 0.055, green: 0.065, blue: 0.065, alpha: 1).setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024)).fill()
    let accent = NSColor(calibratedRed: 0.79, green: 0.93, blue: 0.45, alpha: 1)
    accent.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 236, y: 300, width: 552, height: 552)); ring.lineWidth = 28; ring.stroke()
    let inner = NSBezierPath(ovalIn: NSRect(x: 332, y: 396, width: 360, height: 360)); inner.lineWidth = 5; inner.stroke()
    accent.setFill(); NSBezierPath(ovalIn: NSRect(x: 658, y: 737, width: 40, height: 40)).fill()
    let word: NSString = "A7C2"
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 132, weight: .bold), .foregroundColor: NSColor.white]
    let textSize = word.size(withAttributes: attrs)
    word.draw(at: NSPoint(x: (1024 - textSize.width) / 2, y: 120), withAttributes: attrs)
    image.unlockFocus()
    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
    let file = "icon-\(index).png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(file))
    entries.append(["idiom": index == 8 ? "ios-marketing" : (index > 8 ? "ipad" : "iphone"), "size": spec.0, "scale": spec.1, "filename": file])
}
let info: [String: Any] = ["author": "xcode", "version": 1]
let manifest: [String: Any] = ["images": entries, "info": info]
try JSONSerialization.data(withJSONObject: manifest, options: .prettyPrinted).write(to: directory.appendingPathComponent("Contents.json"))
