// Renders SVG files with AppKit's built-in SVG support (macOS 13+). No third-party tools.
//   render png <in.svg> <out.png> <pixels>
//   render pdf <in.svg> <out.pdf>            vector PDF at the SVG's own size
//   render sheet <out.png> <title:svg>...    icons large and at 32 px on light and dark
//   render grid <out.png> <columns> <cell-px> <light|dark> <label:svg>...   symbol sheet
import AppKit

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }
func load(_ path: String) -> NSImage {
    guard let image = NSImage(contentsOfFile: path) else { fail("cannot read \(path)") }
    return image
}
func bitmap(_ w: Int, _ h: Int, _ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
func write(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
func text(_ s: String, _ p: NSPoint, _ color: NSColor, size: CGFloat = 13, centredIn width: CGFloat? = nil) {
    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color]
    var p = p
    if let width { p.x += (width - (s as NSString).size(withAttributes: a).width) / 2 }
    (s as NSString).draw(at: p, withAttributes: a)
}
/// Draws a template (black) image tinted with one colour.
func tinted(_ image: NSImage, _ color: NSColor, _ px: Int) -> NSImage {
    let out = NSImage(size: NSSize(width: px, height: px))
    out.lockFocus()
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    color.set()
    NSRect(x: 0, y: 0, width: px, height: px).fill(using: .sourceAtop)
    out.unlockFocus()
    return out
}

let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first else { fail("usage: render png|pdf|sheet|grid …") }
switch mode {
case "png":
    let image = load(args[1]), px = Int(args[3])!
    write(bitmap(px, px) { image.draw(in: NSRect(x: 0, y: 0, width: px, height: px)) }, args[2])
case "pdf":
    let image = load(args[1])
    var box = CGRect(origin: .zero, size: image.size)
    let context = CGContext(URL(fileURLWithPath: args[2]) as CFURL, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: box)
    NSGraphicsContext.restoreGraphicsState()
    context.endPDFPage()
    context.closePDF()
case "sheet":
    let items = args.dropFirst(2).map { a -> (String, NSImage) in
        let parts = a.split(separator: ":", maxSplits: 1).map(String.init)
        return (parts[0], load(parts[1]))
    }
    let cell = 300, big = 256, rowH = 400, w = cell * items.count + 40, h = rowH * 2
    let rep = bitmap(w * 2, h * 2) {
        NSGraphicsContext.current?.cgContext.scaleBy(x: 2, y: 2)
        for (row, dark) in [false, true].enumerated() {
            let y = CGFloat(h - (row + 1) * rowH)
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y, width: CGFloat(w), height: CGFloat(rowH)).fill()
            let ink = dark ? NSColor.white : NSColor.black
            for (i, item) in items.enumerated() {
                let x = CGFloat(20 + i * cell)
                text(item.0, NSPoint(x: x, y: y + CGFloat(rowH) - 34), ink, size: 15, centredIn: CGFloat(cell))
                item.1.draw(in: NSRect(x: x + CGFloat(cell - big) / 2, y: y + 90, width: CGFloat(big), height: CGFloat(big)))
                // Small sizes as the Dock, Finder lists and the title bar would show them.
                var sx = x + 70
                for s in [64, 32, 16] {
                    let small = NSImage(size: NSSize(width: s, height: s))
                    small.addRepresentation(bitmap(s * 2, s * 2) { item.1.draw(in: NSRect(x: 0, y: 0, width: s * 2, height: s * 2)) })
                    small.draw(in: NSRect(x: sx, y: y + 20 + CGFloat(64 - s) / 2, width: CGFloat(s), height: CGFloat(s)))
                    sx += CGFloat(s) + 24
                }
            }
        }
    }
    write(rep, args[1])
case "grid":
    let columns = Int(args[2])!, px = Int(args[3])!, dark = args[4] == "dark"
    let items = args.dropFirst(5).map { a -> (String, NSImage) in
        let parts = a.split(separator: ":", maxSplits: 1).map(String.init)
        return (parts[0], load(parts[1]))
    }
    let cellW = 150, cellH = px + 86, rows = (items.count + columns - 1) / columns
    let w = cellW * columns + 20, h = cellH * rows + 20
    let ink = dark ? NSColor.white : NSColor.black
    let rep = bitmap(w * 2, h * 2) {
        NSGraphicsContext.current?.cgContext.scaleBy(x: 2, y: 2)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.96, alpha: 1)).setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        for (i, item) in items.enumerated() {
            let x = CGFloat(10 + (i % columns) * cellW), y = CGFloat(h - 10 - (i / columns + 1) * cellH)
            let parts = item.0.split(separator: "@").map(String.init)      // "label@colour"
            let color: NSColor = parts.count > 1 ? (["blue": .systemBlue, "teal": .systemTeal, "orange": .systemOrange,
                "yellow": .systemYellow, "red": .systemRed][parts[1]] ?? ink) : ink
            tinted(item.1, color, px * 2).draw(in: NSRect(x: x + CGFloat(cellW - px) / 2 - 14, y: y + 44, width: CGFloat(px), height: CGFloat(px)))
            tinted(item.1, ink, 32).draw(in: NSRect(x: x + CGFloat(cellW + px) / 2 - 6, y: y + 44, width: 16, height: 16))
            text(parts[0], NSPoint(x: x, y: y + 16), ink.withAlphaComponent(0.7), size: 11, centredIn: CGFloat(cellW))
        }
    }
    write(rep, args[1])
default: fail("unknown mode \(mode)")
}
