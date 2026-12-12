import AppKit

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let source = NSImage(data: input),
      let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else { fatalError("Unable to load launcher vector") }
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
source.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
else { fatalError("Unable to render launcher vector") }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
