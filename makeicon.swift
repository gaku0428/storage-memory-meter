import Cocoa

// アプリアイコンを生成する。
// 二重のリングで「ストレージ（外側）」と「メモリ（内側）」を表す。
// 小さいサイズでも形が潰れないよう、各サイズをネイティブに描画する。

let storageRatio = 0.73   // 外側リングの充填率
let memoryRatio  = 0.59   // 内側リングの充填率

func makeIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
        let s = size / 1024.0   // 1024基準で設計してスケールする

        // --- 角丸の本体（macOSのアイコングリッドに合わせて824/1024） ---
        let plateSide = 824.0 * s
        let inset = (size - plateSide) / 2
        let plate = NSRect(x: inset, y: inset, width: plateSide, height: plateSide)
        let corner = 185.0 * s
        let path = NSBezierPath(roundedRect: plate, xRadius: corner, yRadius: corner)

        ctx.saveGState()
        path.addClip()
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0.28, green: 0.55, blue: 0.98, alpha: 1),
            NSColor(calibratedRed: 0.10, green: 0.27, blue: 0.75, alpha: 1)
        ])!
        gradient.draw(in: plate, angle: -90)
        ctx.restoreGState()

        // --- リング ---
        let center = NSPoint(x: size / 2, y: size / 2)

        func ring(radius: CGFloat, width: CGFloat, ratio: Double, alpha: CGFloat) {
            // 背景トラック
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = width
            NSColor.white.withAlphaComponent(0.22).setStroke()
            track.stroke()

            // 実測値ぶん
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius,
                          startAngle: 90, endAngle: 90 - 360 * ratio, clockwise: true)
            arc.lineWidth = width
            arc.lineCapStyle = .round
            NSColor.white.withAlphaComponent(alpha).setStroke()
            arc.stroke()
        }

        if size <= 32 {
            // 小サイズでは二重リングが潰れて読めないので、太い1本だけにする
            ring(radius: 230 * s, width: 130 * s, ratio: storageRatio, alpha: 1.0)
        } else {
            ring(radius: 268 * s, width: 78 * s, ratio: storageRatio, alpha: 1.0)
            ring(radius: 148 * s, width: 66 * s, ratio: memoryRatio,  alpha: 0.72)
        }

        return true
    }
    return image
}

// --- 書き出し ---
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),      ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),      ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),   ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),   ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),   ("icon_512x512@2x.png", 1024)
]

for (name, px) in sizes {
    let img = makeIcon(size: px)
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("失敗: \(name)"); continue
    }
    try! png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
print("アイコン画像を \(sizes.count) サイズ書き出しました")
