// Иконка Simple Talk: лента разговора - две дорожки голосов на чернильном фоне, как в окне записи.
// swift tools/icon/make-icon.swift <out.png>  - рисует 1024x1024 по шаблону иконок macOS.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// Плашка по сетке macOS: 824 из 1024, скругление около 185, мягкая тень снизу.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.35))
ctx.addPath(shape)
ctx.setFillColor(rgb(0x1E2660))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()
let gradient = CGGradient(colorsSpace: cs, colors: [rgb(0x3A4AB0), rgb(0x1B2257)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Две дорожки: верхняя - один голос, нижняя - другой; отрезки чередуются, как реплики в разговоре.
let laneH: CGFloat = 92
let top: CGFloat = 560, bottom: CGFloat = 372
let left: CGFloat = 196, right: CGFloat = 828
func lane(_ y: CGFloat, _ spans: [(CGFloat, CGFloat)], _ color: CGColor) {
    ctx.setFillColor(rgb(0xFFFFFF, 0.10))
    ctx.fill(CGRect(x: left, y: y + laneH / 2 - 3, width: right - left, height: 6))
    ctx.setFillColor(color)
    for (a, b) in spans {
        let x = left + a * (right - left), w = (b - a) * (right - left)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: laneH), cornerWidth: 22, cornerHeight: 22, transform: nil))
        ctx.fillPath()
    }
}
lane(top, [(0.00, 0.22), (0.30, 0.38), (0.58, 0.80)], rgb(0x9AA6FF))
lane(bottom, [(0.24, 0.29), (0.40, 0.56), (0.82, 1.00)], rgb(0x86D69B))

// Линия текущего места - как в плеере.
ctx.setFillColor(rgb(0xFFFFFF))
ctx.addPath(CGPath(roundedRect: CGRect(x: left + 0.47 * (right - left) - 7, y: 300, width: 14, height: 424), cornerWidth: 7, cornerHeight: 7, transform: nil))
ctx.fillPath()
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print(out)
