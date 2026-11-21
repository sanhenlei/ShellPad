// ShellPad 应用图标生成器（纯 CoreGraphics 绘制，无外部素材）
// 用法: swift scripts/make_icon.swift <输出PNG路径>
// 设计: macOS squircle 深色终端窗口 + 左侧命令列表条 + 绿色 ❯ 提示符 + 光标
import AppKit

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255.0,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(rgb & 0xFF) / 255.0,
                  alpha: 1)
    }
}

let size = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
    fatalError("无法创建位图")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
defer { NSGraphicsContext.restoreGraphicsState() }

func fill(_ color: NSColor, _ rect: NSRect, radius: CGFloat) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}

// ---- 背景 squircle（macOS 图标安全区：1024 画布内 824，圆角 ~22.5%）----
let bgRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(rgb: 0x2A3444), NSColor(rgb: 0x0E1218)])!
    .draw(in: bgPath, angle: 90)
NSColor.white.withAlphaComponent(0.06).setStroke()
bgPath.lineWidth = 3
bgPath.stroke()

// ---- 左侧命令列表面板（对应应用左侧资料库）----
fill(NSColor(rgb: 0x313C4D), NSRect(x: 170, y: 190, width: 210, height: 644), radius: 26)

// 命令条目：首条为主题绿（代表快捷命令），其余为中性列表条
let bars: [(alpha: CGFloat, width: CGFloat)] = [
    (0.75, 150), (0.22, 158), (0.22, 128), (0.22, 142), (0.22, 92),
]
var barY: CGFloat = 748
for bar in bars {
    let color: NSColor = bar.alpha > 0.5
        ? NSColor(rgb: 0x5BE38F).withAlphaComponent(bar.alpha)
        : NSColor.white.withAlphaComponent(bar.alpha)
    fill(color, NSRect(x: 196, y: barY, width: bar.width, height: 26), radius: 13)
    barY -= 88
}

// ---- 右侧主区：❯ 提示符 + 光标（对应终端，垂直居中于画布中心 512）----
let chevron = NSBezierPath()
chevron.move(to: NSPoint(x: 486, y: 636))
chevron.line(to: NSPoint(x: 610, y: 512))
chevron.line(to: NSPoint(x: 486, y: 388))
chevron.lineWidth = 58
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
NSColor(rgb: 0x5BE38F).setStroke()
chevron.stroke()

// 块状光标（近白，模拟终端输入光标）
fill(NSColor(rgb: 0xE9EEF5), NSRect(x: 700, y: 440, width: 90, height: 144), radius: 24)

// ---- 输出 ----
guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG 编码失败")
}
try! png.write(to: URL(fileURLWithPath: output))
print("written \(output)")
