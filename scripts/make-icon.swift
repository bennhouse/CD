// Icon from a finished picture: resizes the 1024 px master at SOURCE (path from the app's root)
// into every size macOS wants. Nothing is drawn here.
// Usage: swift make-icon.swift <folder | AppIcon.icns>
//   a folder gets AppIcon.iconset + icon-preview.png, an .icns path gets the icon itself.
import AppKit

let SOURCE = "Resources/icon-source.png"

let master: CGImage = {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: SOURCE) as CFURL, nil),
          let im = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        FileHandle.standardError.write("cannot read \(SOURCE)\n".data(using: .utf8)!); exit(1)
    }
    return im
}()

func resized(_ px: Int) -> CGImage {
    if px == master.width { return master }
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func writePNG(_ im: CGImage, _ path: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, im, nil); CGImageDestinationFinalize(d)
}

func writeIconset(to folder: String) {
    let set = folder + "/AppIcon.iconset"
    try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        writePNG(resized(base), "\(set)/icon_\(base)x\(base).png")
        writePNG(resized(base * 2), "\(set)/icon_\(base)x\(base)@2x.png")
    }
    writePNG(resized(512), "\(folder)/icon-preview.png")
}

let target = CommandLine.arguments[1]
if target.hasSuffix(".icns") {
    let tmp = NSTemporaryDirectory() + "artwork-icon-\(getpid())"
    writeIconset(to: tmp)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", tmp + "/AppIcon.iconset", "-o", target]
    try! p.run(); p.waitUntilExit()
    try? FileManager.default.removeItem(atPath: tmp)
    print("icon written to \(target)")
} else {
    writeIconset(to: target)
}
