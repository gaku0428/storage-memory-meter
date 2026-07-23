import Cocoa

// メニューバーに「本当の」ストレージ／メモリ使用状況を表示する常駐アプリ。
// ストレージは volumeAvailableCapacityForImportantUsage（空き＋パージ可能領域）を使わず、
// df と同じ statfs(2) の実測値だけを使う。
// メモリは host_statistics64(HOST_VM_INFO64) の実測値を使う。

let volumePath = "/System/Volumes/Data"

// MARK: - 数値の整形

// ストレージ用：Apple のカタログ表記に合わせて10進（1 TB = 1,000,000,000,000 bytes）
func humanize(_ bytes: Double) -> String {
    if bytes >= 1_000_000_000_000 {
        return String(format: "%.2f TB", bytes / 1_000_000_000_000)
    }
    return String(format: "%.1f GB", bytes / 1_000_000_000)
}

// メモリ用：RAM は慣習的に2進表記（64 GB = 64 GiB）なので分ける
func humanizeRAM(_ bytes: Double) -> String {
    String(format: "%.1f GB", bytes / 1_073_741_824)
}

// メニューバー用：横幅を詰めるため単位との間の空白を落とした短縮形
func compact(_ bytes: Double) -> String {
    if bytes >= 1_000_000_000_000 {
        return String(format: "%.2fTB", bytes / 1_000_000_000_000)
    }
    return String(format: "%.0fGB", bytes / 1_000_000_000)
}

func compactRAM(_ bytes: Double) -> String {
    String(format: "%.1fGB", bytes / 1_073_741_824)
}

// MARK: - ストレージ

struct DiskUsage {
    let total: Double
    let used: Double
    let avail: Double
    var percent: Double { used / (used + avail) * 100 }
}

func readDiskUsage() -> DiskUsage? {
    var s = statfs()
    guard statfs(volumePath, &s) == 0 else { return nil }
    let bs = Double(s.f_bsize)
    return DiskUsage(total: Double(s.f_blocks) * bs,
                     used:  Double(s.f_blocks - s.f_bfree) * bs,
                     avail: Double(s.f_bavail) * bs)
}

// MARK: - メモリ

struct MemUsage {
    let total: Double
    let app: Double
    let wired: Double
    let compressed: Double
    let free: Double
    let cached: Double
    let swapUsed: Double
    var used: Double { app + wired + compressed }
    var percent: Double { used / total * 100 }
}

func readMemUsage() -> MemUsage? {
    var stats = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &stats) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return nil }

    var pageSize: vm_size_t = 0
    host_page_size(mach_host_self(), &pageSize)
    let ps = Double(pageSize)

    var total: UInt64 = 0
    var totalSize = MemoryLayout<UInt64>.size
    sysctlbyname("hw.memsize", &total, &totalSize, nil, 0)

    var swap = xsw_usage()
    var swapSize = MemoryLayout<xsw_usage>.size
    sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

    let purgeable = Double(stats.purgeable_count) * ps
    let internalMem = Double(stats.internal_page_count) * ps

    return MemUsage(total: Double(total),
                    app: max(0, internalMem - purgeable),
                    wired: Double(stats.wire_count) * ps,
                    compressed: Double(stats.compressor_page_count) * ps,
                    free: Double(stats.free_count) * ps,
                    cached: Double(stats.external_page_count) * ps,
                    swapUsed: Double(swap.xsu_used))
}

// MARK: - 表示モード

enum BarMode: String {
    case percent, free, used

    var next: BarMode {
        switch self {
        case .percent: return .free
        case .free:    return .used
        case .used:    return .percent
        }
    }

    var label: String {
        switch self {
        case .percent: return "使用率"
        case .free:    return "空き"
        case .used:    return "使用量"
        }
    }
}

// MARK: - 共通のメニュー部品

func headerItem(_ text: String) -> NSMenuItem {
    let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
    item.isEnabled = false
    item.attributedTitle = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
        .foregroundColor: NSColor.secondaryLabelColor
    ])
    return item
}

func rowItem(_ label: String, _ value: String) -> NSMenuItem {
    let item = NSMenuItem(title: "\(label)：\(value)", action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
}

func noteItem(_ text: String) -> NSMenuItem {
    let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
    item.isEnabled = false
    item.attributedTitle = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: 10),
        .foregroundColor: NSColor.tertiaryLabelColor
    ])
    return item
}

// MARK: - メーター1個分

final class Meter: NSObject {
    enum Kind: String { case disk, ram }

    let kind: Kind
    let statusItem: NSStatusItem
    private var mode: BarMode
    private let onQuit: () -> Void

    init(kind: Kind, onQuit: @escaping () -> Void) {
        self.kind = kind
        self.onQuit = onQuit
        let key = "barMode.\(kind.rawValue)"
        let raw = UserDefaults.standard.string(forKey: key) ?? BarMode.percent.rawValue
        self.mode = BarMode(rawValue: raw) ?? .percent
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }

    /// 文字列ごとの上下補正量のキャッシュ（実測は初回だけでよい）
    private static var shiftCache: [String: CGFloat] = [:]

    /// メニューバーを2段組み（小さいラベル＋数値）で描く。
    ///
    /// 上下位置は「文字の設計上の高さ」ではなく **実際に描いたインクの範囲を測って**決める。
    /// 丸い字（S・3・0 など）は見た目を揃えるため基準線を微妙に超えて描かれるので、
    /// 設計値で中央に置くと約0.6pt下に沈んで見える（実測で確認済み）。
    private func setBar(_ label: String, _ value: String) {
        guard let button = statusItem.button else { return }

        let barHeight = NSStatusBar.system.thickness      // 通常22pt
        let labelFont = NSFont.systemFont(ofSize: 7, weight: .semibold)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let gap: CGFloat = 1.5                           // ラベルと数値のすき間

        // テンプレート画像はアルファで濃淡を表現する（ラベルを薄く見せる）
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.55)
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: NSColor.black
        ]

        let labelWidth = (label as NSString).size(withAttributes: labelAttrs).width
        let valueWidth = (value as NSString).size(withAttributes: valueAttrs).width
        let leftInset: CGFloat = 1
        let width = ceil(max(labelWidth, valueWidth)) + leftInset + 3

        // 2段を cap height（Aの上端〜ベースライン）で積んだときの上端
        let blockTop = (barHeight - (labelFont.capHeight + gap + valueFont.capHeight)) / 2

        // shift だけ下げた位置に2段を描く
        func paint(shift: CGFloat) {
            let top = blockTop + shift
            (label as NSString).draw(
                at: NSPoint(x: leftInset, y: top - labelFont.ascender + labelFont.capHeight),
                withAttributes: labelAttrs)
            (value as NSString).draw(
                at: NSPoint(x: leftInset, y: top + labelFont.capHeight + gap - valueFont.ascender + valueFont.capHeight),
                withAttributes: valueAttrs)
        }

        let shift = Meter.centeringShift(key: "\(label)|\(value)",
                                         width: width, barHeight: barHeight, paint: paint)

        let image = NSImage(size: NSSize(width: width, height: barHeight), flipped: true) { _ in
            paint(shift: shift)
            return true
        }
        image.isTemplate = true   // ライト／ダークに自動追従

        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
    }

    /// 一度そのまま描いてインクの上下端をピクセル走査し、中央に来るための補正量を返す。
    /// 補正量は文字列によって変わる（"73%" と "547GB" で異なる）ため固定値にはできない。
    private static func centeringShift(key: String, width: CGFloat, barHeight: CGFloat,
                                       paint: @escaping (CGFloat) -> Void) -> CGFloat {
        if let cached = shiftCache[key] { return cached }

        let probeScale: CGFloat = 4      // 0.25pt刻みで測れれば十分
        let probe = NSImage(size: NSSize(width: width * probeScale, height: barHeight * probeScale),
                            flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSGraphicsContext.current?.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.scale(by: probeScale)
            transform.concat()
            paint(0)
            NSGraphicsContext.current?.restoreGraphicsState()
            return true
        }

        guard let tiff = probe.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return 0 }

        var inkTop = rep.pixelsHigh
        var inkBottom = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                if color.brightnessComponent < 0.75 {   // 白背景より暗い＝インクあり
                    if y < inkTop { inkTop = y }
                    if y > inkBottom { inkBottom = y }
                    break
                }
            }
        }
        guard inkBottom >= inkTop else { return 0 }

        let topMargin = CGFloat(inkTop) / probeScale
        let bottomMargin = barHeight - CGFloat(inkBottom + 1) / probeScale
        let shift = (bottomMargin - topMargin) / 2

        shiftCache[key] = shift
        return shift
    }

    @objc func toggleMode() {
        mode = mode.next
        UserDefaults.standard.set(mode.rawValue, forKey: "barMode.\(kind.rawValue)")
        refresh()
    }

    @objc func refreshNow() { refresh() }

    @objc func quit() { onQuit() }

    func refresh() {
        switch kind {
        case .disk: refreshDisk()
        case .ram:  refreshRAM()
        }
    }

    private func refreshDisk() {
        guard let d = readDiskUsage() else {
            setBar("SSD", "--")
            return
        }
        switch mode {
        case .percent: setBar("SSD", String(format: "%.0f%%", d.percent))
        case .free:    setBar("SSD空", compact(d.avail))
        case .used:    setBar("SSD使", compact(d.used))
        }

        let menu = NSMenu()
        menu.addItem(headerItem("ストレージ — Macintosh HD Data"))
        menu.addItem(rowItem("使用中", "\(humanize(d.used))  (\(String(format: "%.1f%%", d.percent)))"))
        menu.addItem(rowItem("空き",   humanize(d.avail)))
        menu.addItem(rowItem("合計",   humanize(d.total)))
        menu.addItem(noteItem("  df と同じ statfs(2) の実測値"))
        addCommonItems(to: menu)
        statusItem.menu = menu
    }

    private func refreshRAM() {
        guard let m = readMemUsage() else {
            setBar("RAM", "--")
            return
        }
        switch mode {
        case .percent: setBar("RAM", String(format: "%.0f%%", m.percent))
        case .free:    setBar("RAM空", compactRAM(m.total - m.used))
        case .used:    setBar("RAM使", compactRAM(m.used))
        }

        let menu = NSMenu()
        menu.addItem(headerItem("メモリ"))
        menu.addItem(rowItem("使用中", "\(humanizeRAM(m.used))  (\(String(format: "%.0f%%", m.percent)))"))
        menu.addItem(rowItem("　アプリ", humanizeRAM(m.app)))
        menu.addItem(rowItem("　システム(Wired)", humanizeRAM(m.wired)))
        menu.addItem(rowItem("　圧縮済み", humanizeRAM(m.compressed)))
        menu.addItem(.separator())
        menu.addItem(rowItem("キャッシュ", humanizeRAM(m.cached)))
        menu.addItem(rowItem("完全な空き", humanizeRAM(m.free)))
        menu.addItem(rowItem("スワップ使用", humanizeRAM(m.swapUsed)))
        menu.addItem(rowItem("合計", humanizeRAM(m.total)))
        menu.addItem(noteItem("  使用中＝アプリ＋Wired＋圧縮済み"))
        addCommonItems(to: menu)
        statusItem.menu = menu
    }

    private func addCommonItems(to menu: NSMenu) {
        menu.addItem(.separator())
        let toggle = NSMenuItem(title: "表示切替: \(mode.label) → \(mode.next.label)",
                                action: #selector(toggleMode), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)

        let reload = NSMenuItem(title: "今すぐ更新", action: #selector(refreshNow), keyEquivalent: "r")
        reload.target = self
        menu.addItem(reload)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "終了", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }
}

// MARK: - アプリ本体

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var meters: [Meter] = []
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        meters = [Meter(kind: .ram) { NSApp.terminate(nil) },
                  Meter(kind: .disk) { NSApp.terminate(nil) }]
        meters.forEach { $0.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.meters.forEach { $0.refresh() }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
