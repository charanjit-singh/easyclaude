// Draws assets/buddy.gif with the app's own buddy code. Nothing appears on screen.
//   mkdir -p /tmp/gif && cp scripts/buddy-gif.swift /tmp/gif/main.swift
//   swiftc -o /tmp/gif/make Sources/EasyClaude/Buddy.swift /tmp/gif/main.swift && /tmp/gif/make assets/buddy.gif
import AppKit
import ImageIO
import UniformTypeIdentifiers

let scenes: [(BuddyView.Mood, String)] = [
    (.wave, "Hi! Keep up the good work."), (.tea, "Tea break. You could have one too."), (.cheer, "docs-refresh is done. Nice work!"),
]
let size = NSSize(width: 480, height: 50), scale: CGFloat = 2, fps = 12.5, stay = 4.5, stop: CGFloat = 90
let length = Double((stop + 34) / 80 + (size.width - stop) / 80) + stay
let view = BuddyView(frame: NSRect(x: 0, y: 0, width: size.width, height: 30))
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.gif.identifier as CFString,
                                          scenes.count * Int(length * fps), nil)!
CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
for (mood, line) in scenes {
    for i in 0..<Int(length * fps) {
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.translateBy(x: 0, y: size.height * scale)
        c.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        c.translateBy(x: 0, y: 10)
        view.render(mood, line, stop: stop, stay: stay, at: Double(i) / fps)
        CGImageDestinationAddImage(out, c.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary)
    }
}
CGImageDestinationFinalize(out)
