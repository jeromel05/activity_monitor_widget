// SysWidget — a small floating CPU / GPU / memory pressure widget for Apple Silicon Macs.
// Build with build.sh (needs the Xcode command line tools). No sudo required.

import Cocoa
import IOKit

// MARK: - Settings

let refreshInterval: TimeInterval = 1.0          // seconds between samples
let widgetSize = NSSize(width: 200, height: 190)  // starting size; drag an edge to resize
let minimumWidgetSize = NSSize(width: 140, height: 140)
let cornerRadius: CGFloat = 14
// Mostly opaque so the white text stays readable over light and dark windows alike.
let panelTint = NSColor(srgbRed: 0.07, green: 0.17, blue: 0.38, alpha: 0.94)

// MARK: - CPU

/// Overall CPU load across all cores, from the kernel's tick counters.
final class CPUSampler {
    private var previous: host_cpu_load_info?

    private func read() -> host_cpu_load_info? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    /// Fraction of total CPU capacity used since the previous call (0...1).
    func sample() -> Double {
        guard let now = read() else { return 0 }
        defer { previous = now }
        guard let old = previous else { return 0 }

        let user = Double(now.cpu_ticks.0 &- old.cpu_ticks.0)
        let system = Double(now.cpu_ticks.1 &- old.cpu_ticks.1)
        let idle = Double(now.cpu_ticks.2 &- old.cpu_ticks.2)
        let nice = Double(now.cpu_ticks.3 &- old.cpu_ticks.3)
        let total = user + system + idle + nice
        return total > 0 ? (user + system + nice) / total : 0
    }
}

// MARK: - GPU

/// GPU utilisation (0...1) as reported by the graphics driver in the IORegistry.
/// This is the same "Device Utilization %" figure Activity Monitor draws on.
func readGPUUsage() -> Double? {
    var iterator: io_iterator_t = 0
    let matching = IOServiceMatching("IOAccelerator")
    guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
        return nil
    }
    defer { IOObjectRelease(iterator) }

    var best: Double?
    while true {
        let service = IOIteratorNext(iterator)
        if service == 0 { break }
        defer { IOObjectRelease(service) }

        let property = IORegistryEntryCreateCFProperty(
            service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
        guard let stats = property?.takeRetainedValue() as? [String: Any],
              let percent = stats["Device Utilization %"] as? NSNumber else { continue }

        let value = min(max(percent.doubleValue / 100.0, 0), 1)
        best = max(best ?? 0, value)
    }
    return best
}

// MARK: - Memory

/// Memory pressure (0...1): the share of memory the kernel does not count as available,
/// the complement of the "free percentage" that the memory_pressure tool prints.
func readMemoryPressure() -> Double? {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 else { return nil }
    return min(max(1 - Double(level) / 100, 0), 1)
}

// MARK: - Drawing

func percentString(_ value: Double) -> String {
    String(format: "%.0f%%", value * 100)
}
/// Red close button in the style of a window's traffic lights.
final class CloseButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        toolTip = "Close (reopen from the menu bar readout)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // The panel never becomes key, so the first click has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let red = NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 1)
        (isHighlighted ? red.shadow(withLevel: 0.25) ?? red : red).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()

        let inset = bounds.width * 0.32
        let box = bounds.insetBy(dx: inset, dy: inset)
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: box.minX, y: box.minY))
        cross.line(to: NSPoint(x: box.maxX, y: box.maxY))
        cross.move(to: NSPoint(x: box.minX, y: box.maxY))
        cross.line(to: NSPoint(x: box.maxX, y: box.minY))
        cross.lineWidth = 1.2
        cross.lineCapStyle = .round
        NSColor.black.withAlphaComponent(0.55).setStroke()
        cross.stroke()
    }
}

final class MeterView: NSView {
    struct Row {
        let title: String
        let color: NSColor
        var history: [Double] = []
        var available = true
    }

    static let historyLength = 60

    private var rows = [
        Row(title: "CPU", color: NSColor(srgbRed: 0.45, green: 0.95, blue: 0.45, alpha: 1)),
        Row(title: "GPU", color: .systemOrange),
        Row(title: "RAM", color: NSColor(srgbRed: 0.10, green: 0.82, blue: 0.80, alpha: 1)),
    ]

    /// Shown in the top-left corner while the mouse is over the widget.
    let closeButton = CloseButton(frame: NSRect(x: 12, y: 9, width: 12, height: 12))

    private var isHovering = false {
        didSet {
            closeButton.isHidden = !isHovering
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.isHidden = true
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// Hiding the panel doesn't send mouseExited, so the owner resets it.
    func resetHover() { isHovering = false }

    func push(cpu: Double, gpu: Double?, memory: Double?) {
        append(cpu, to: 0)
        append(gpu, to: 1)
        append(memory, to: 2)
        needsDisplay = true
    }

    private func append(_ value: Double?, to index: Int) {
        rows[index].available = value != nil
        guard let value = value else { return }
        rows[index].history.append(value)
        let overflow = rows[index].history.count - Self.historyLength
        if overflow > 0 { rows[index].history.removeFirst(overflow) }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let rowHeight = bounds.height / CGFloat(rows.count)
        for (index, row) in rows.enumerated() {
            let rect = NSRect(x: 0, y: CGFloat(index) * rowHeight,
                              width: bounds.width, height: rowHeight)
            // Make room for the close button next to the first title.
            let titleInset: CGFloat = index == 0 && isHovering ? 18 : 0
            drawRow(row, in: rect.insetBy(dx: 12, dy: 8), titleInset: titleInset)
        }
    }

    private func drawRow(_ row: Row, in rect: NSRect, titleInset: CGFloat) {
        // Labels
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.7),
        ]
        let valueAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        (row.title as NSString).draw(at: NSPoint(x: rect.minX + titleInset, y: rect.minY),
                                     withAttributes: titleAttributes)

        let valueText: String
        if !row.available {
            valueText = "n/a"
        } else if let last = row.history.last {
            valueText = percentString(last)
        } else {
            valueText = "–"
        }
        let value = valueText as NSString
        let valueSize = value.size(withAttributes: valueAttributes)
        value.draw(at: NSPoint(x: rect.maxX - valueSize.width, y: rect.minY - 1),
                   withAttributes: valueAttributes)

        // Graph
        let labelHeight: CGFloat = 18
        let graph = NSRect(x: rect.minX, y: rect.minY + labelHeight,
                           width: rect.width, height: rect.height - labelHeight)
        drawHistoryGraph(row.available ? row.history : [], color: row.color,
                         trackColor: NSColor.white.withAlphaComponent(0.08),
                         in: graph, cornerRadius: 4, lineWidth: 1.5)
    }

    var cpuHistory: [Double] { rows[0].history }
    var gpuHistory: [Double]? { rows[1].available ? rows[1].history : nil }
    var memoryHistory: [Double]? { rows[2].available ? rows[2].history : nil }
}

/// Draws a usage history (0...1 samples, oldest first) as a filled line graph with the
/// newest sample at the right edge. Expects a flipped (y-down) drawing context.
func drawHistoryGraph(_ history: [Double], color: NSColor, trackColor: NSColor,
                      in graph: NSRect, cornerRadius: CGFloat, lineWidth: CGFloat) {
    let track = NSBezierPath(roundedRect: graph, xRadius: cornerRadius, yRadius: cornerRadius)
    trackColor.setFill()
    track.fill()

    guard history.count >= 2 else { return }

    NSGraphicsContext.saveGraphicsState()
    track.addClip()

    let step = graph.width / CGFloat(MeterView.historyLength - 1)
    let startX = graph.maxX - step * CGFloat(history.count - 1)
    let line = NSBezierPath()
    for (index, sample) in history.enumerated() {
        let clamped = CGFloat(min(max(sample, 0), 1))
        // Keep the line inside the track so 0% and 100% stay visible.
        let y = graph.maxY - lineWidth / 2 - clamped * (graph.height - lineWidth)
        let point = NSPoint(x: startX + step * CGFloat(index), y: y)
        if index == 0 {
            line.move(to: point)
        } else {
            line.line(to: point)
        }
    }

    let area = NSBezierPath()
    area.append(line)
    area.line(to: NSPoint(x: graph.maxX, y: graph.maxY))
    area.line(to: NSPoint(x: startX, y: graph.maxY))
    area.close()
    color.withAlphaComponent(0.28).setFill()
    area.fill()

    color.setStroke()
    line.lineWidth = lineWidth
    line.lineJoinStyle = .round
    line.stroke()

    NSGraphicsContext.restoreGraphicsState()
}

// MARK: - Menu bar

let menuBarGraphSize = NSSize(width: 26, height: 14)

/// Dark green on a light menu bar, bright green on a dark one, for contrast in both.
let menuBarCPUColor = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.35, green: 0.95, blue: 0.45, alpha: 1)
        : NSColor(srgbRed: 0.0, green: 0.50, blue: 0.12, alpha: 1)
}

/// Teal, darker on a light menu bar for the same reason.
let menuBarMemoryColor = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.10, green: 0.82, blue: 0.80, alpha: 1)
        : NSColor(srgbRed: 0.0, green: 0.45, blue: 0.48, alpha: 1)
}

/// The menu bar readout as one image: "CPU ⟋⟍ 23%  GPU ⟋⟍ 49%  RAM ⟋⟍ 61%". Each percentage gets
/// a slot as wide as "100%", so the item never changes width. Colours are resolved when
/// the image is drawn, so they follow the menu bar's light or dark appearance.
func menuBarImage(cpu: [Double], gpu: [Double]?, memory: [Double]?) -> NSImage {
    let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    let gap: CGFloat = 4
    let metricGap: CGFloat = 8
    let valueSlot = ("100%" as NSString).size(withAttributes: [.font: valueFont]).width
    let labelWidth = ["CPU", "GPU", "RAM"]
        .map { ($0 as NSString).size(withAttributes: [.font: labelFont]).width }.max()!
    let metricWidth = labelWidth + gap + menuBarGraphSize.width + gap + valueSlot
    let size = NSSize(width: ceil(metricWidth * 3 + metricGap * 2),
                      height: NSStatusBar.system.thickness)

    let metrics: [(title: String, history: [Double], color: NSColor, value: String)] = [
        ("CPU", cpu, menuBarCPUColor,cpu.last.map(percentString) ?? "–"),
        ("GPU", gpu ?? [], .systemOrange, gpu.map { $0.last.map(percentString) ?? "–" } ?? "n/a"),
        ("RAM", memory ?? [], menuBarMemoryColor,
         memory.map { $0.last.map(percentString) ?? "–" } ?? "n/a"),
    ]

    return NSImage(size: size, flipped: true) { _ in
        var x: CGFloat = 0
        for metric in metrics {
            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: labelFont, .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let labelHeight = (metric.title as NSString).size(withAttributes: labelAttributes).height
            (metric.title as NSString).draw(
                at: NSPoint(x: x, y: (size.height - labelHeight) / 2), withAttributes: labelAttributes)
            x += labelWidth + gap

            let graph = NSRect(x: x, y: (size.height - menuBarGraphSize.height) / 2,
                               width: menuBarGraphSize.width, height: menuBarGraphSize.height)
            drawHistoryGraph(metric.history, color: metric.color,
                             trackColor: NSColor.labelColor.withAlphaComponent(0.12),
                             in: graph, cornerRadius: 2.5, lineWidth: 1.5)
            x += menuBarGraphSize.width + gap

            let valueAttributes: [NSAttributedString.Key: Any] = [
                .font: valueFont, .foregroundColor: NSColor.labelColor,
            ]
            let valueHeight = (metric.value as NSString).size(withAttributes: valueAttributes).height
            (metric.value as NSString).draw(
                at: NSPoint(x: x, y: (size.height - valueHeight) / 2), withAttributes: valueAttributes)
            x += valueSlot + metricGap
        }
        return true
    }
}

/// Stretchable rounded-rectangle mask, used to round the blurred background.
func roundedMask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
}

// MARK: - Per-process peaks

let peakWindow: TimeInterval = 300    // how far back the peak lists look, in seconds
let peakListLength = 5
let minimumPeakUsage = 0.01           // ignore anything below 1%

struct ProcessPeak {
    let name: String
    let usage: Double
    let time: Date
}

/// Rolling per-process usage, kept long enough to answer "what caused that spike?".
final class PeakHistory {
    private var samples: [(time: Date, usage: [String: Double])] = []

    func record(_ usage: [String: Double], at time: Date) {
        samples.append((time, usage))
        samples.removeAll { !(0...peakWindow).contains(time.timeIntervalSince($0.time)) }
    }

    /// The processes with the highest single sample in the window, highest first.
    func topPeaks(now: Date) -> [ProcessPeak] {
        var best: [String: ProcessPeak] = [:]
        for sample in samples where (0...peakWindow).contains(now.timeIntervalSince(sample.time)) {
            for (name, usage) in sample.usage where usage > (best[name]?.usage ?? 0) {
                best[name] = ProcessPeak(name: name, usage: usage, time: sample.time)
            }
        }
        let ranked = best.values.sorted { ($0.usage, $1.name) > ($1.usage, $0.name) }
        return Array(ranked.prefix(peakListLength))
    }
}

/// Per-process CPU and GPU usage, from the difference in cumulative time between calls.
/// Processes with exactly the same executable name are added together.
final class ProcessSampler {
    private var lastTime: Date?
    private var lastCPU: [pid_t: Double] = [:]
    private var lastGPU: [UInt64: Double] = [:]  // by registry entry, as a process can have several
    private let coreCount = Double(ProcessInfo.processInfo.activeProcessorCount)

    /// Usage by process name as a fraction of the whole CPU or GPU, on the same scale as the
    /// graphs. Nil on the first call, which only sets the baseline, or if ps failed.
    func sample() -> (cpu: [String: Double], gpu: [String: Double], time: Date)? {
        guard let processes = readProcesses() else { return nil }
        let clients = readGPUClients()
        let now = Date()
        defer {
            lastTime = now
            lastCPU = processes.mapValues { $0.seconds }
            lastGPU = clients.mapValues { $0.seconds }
        }
        guard let last = lastTime, now.timeIntervalSince(last) > 0 else { return nil }
        let elapsed = now.timeIntervalSince(last)

        var cpu: [String: Double] = [:]
        for (pid, process) in processes {
            let used = timeUsed(total: process.seconds, previous: lastCPU[pid],
                                capacity: elapsed * coreCount)
            cpu[process.name, default: 0] += used / elapsed / coreCount
        }
        var gpu: [String: Double] = [:]
        for (id, client) in clients {
            let used = timeUsed(total: client.seconds, previous: lastGPU[id], capacity: elapsed)
            // The driver cuts names to 16 characters, so prefer the full one from ps.
            let name = processes[client.pid]?.name ?? client.name
            gpu[name, default: 0] += used / elapsed
        }
        return (significantUsage(cpu), significantUsage(gpu), now)
    }

    /// Time used since the previous reading. With no previous reading the process or client
    /// is either new, so its whole total counts, or an old one that was briefly missing, which
    /// shows as a total too big to fit in the interval and must not read as a false peak.
    private func timeUsed(total: Double, previous: Double?, capacity: Double) -> Double {
        guard let previous = previous else { return total <= capacity ? total : 0 }
        return max(total - previous, 0)
    }

    private func significantUsage(_ usage: [String: Double]) -> [String: Double] {
        usage.filter { $0.value >= minimumPeakUsage }.mapValues { min($0, 1) }
    }

    /// Name and total CPU time of every process. Uses ps because it can read system processes
    /// that proc_pidinfo can't without root (ps is setuid), such as WindowServer.
    private func readProcesses() -> [pid_t: (name: String, seconds: Double)]? {
        let ps = Process()
        let output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,time=,comm="]
        ps.standardOutput = output
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return nil }
        // A hung ps would otherwise stop all sampling for good.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if ps.isRunning { ps.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { return nil }

        var result: [pid_t: (name: String, seconds: Double)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            // "  600 4797:40.99 /path/to/name" (the path may contain spaces)
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = pid_t(fields[0]) else { continue }
            let seconds = fields[1].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            let name = fields[2].split(separator: "/").last.map(String.init) ?? String(fields[2])
            result[pid] = (name, seconds)
        }
        return result
    }

    /// GPU time of each user client the graphics driver keeps for a process, by registry entry.
    private func readGPUClients() -> [UInt64: (pid: pid_t, name: String, seconds: Double)] {
        var result: [UInt64: (pid: pid_t, name: String, seconds: Double)] = [:]
        var accelerators: io_iterator_t = 0
        let matching = IOServiceMatching("IOAccelerator")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &accelerators) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(accelerators) }

        while true {
            let accelerator = IOIteratorNext(accelerators)
            if accelerator == 0 { break }
            defer { IOObjectRelease(accelerator) }

            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(children) }

            while true {
                let client = IOIteratorNext(children)
                if client == 0 { break }
                defer { IOObjectRelease(client) }

                // Creator looks like "pid 600, WindowServer".
                guard let creator = IORegistryEntryCreateCFProperty(
                        client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                      let usage = IORegistryEntryCreateCFProperty(
                        client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? [[String: Any]] else { continue }
                let parts = creator.dropFirst("pid ".count).split(separator: ",", maxSplits: 1)
                var id: UInt64 = 0
                guard parts.count == 2, let pid = pid_t(parts[0]),
                      IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS else { continue }

                let nanoseconds = usage.reduce(0.0) {
                    $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0)
                }
                result[id] = (pid, parts[1].trimmingCharacters(in: .whitespaces), nanoseconds / 1e9)
            }
        }
        return result
    }
}

/// Section title for a peak list in the menu.
func peakHeaderItem(_ title: String) -> NSMenuItem {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    item.attributedTitle = NSAttributedString(string: title, attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
        .foregroundColor: NSColor.secondaryLabelColor,
    ])
    item.isEnabled = false
    return item
}

/// One row of a peak list: name, peak usage and how long ago it happened, in aligned columns.
func peakAttributedTitle(_ peak: ProcessPeak, now: Date) -> NSAttributedString {
    let maxNameLength = 30
    let name = peak.name.count > maxNameLength ? peak.name.prefix(maxNameLength - 1) + "…" : peak.name
    let age = Int(now.timeIntervalSince(peak.time))
    let ageText = age < 60 ? "\(age)s ago" : "\(age / 60)m ago"

    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [
        NSTextTab(textAlignment: .right, location: 262),
        NSTextTab(textAlignment: .right, location: 322),
    ]
    return NSAttributedString(string: "\(name)\t\(percentString(peak.usage))\t\(ageText)", attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph,
    ])
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let cpuSampler = CPUSampler()
    private let meter = MeterView()
    private let cpuPeaks = PeakHistory()
    private let gpuPeaks = PeakHistory()
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var processTimer: DispatchSourceTimer?
    private var toggleWidgetItem: NSMenuItem!
    private var onTopItem: NSMenuItem!
    private var peakItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildPanel()
        buildMenu()

        _ = cpuSampler.sample() // prime the tick counters
        let timer = Timer(timeInterval: refreshInterval, target: self,
                          selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common) // keeps updating while a menu is open
        self.timer = timer

        startProcessSampling()
    }

    /// Opening the app again brings the panel back, in case the menu bar item doesn't fit.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setWidgetVisible(true)
        return false
    }

    private func buildPanel() {
        let frame = NSRect(origin: .zero, size: widgetSize)
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.borderless, .nonactivatingPanel, .resizable],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true // drag anywhere to move

        let background = NSVisualEffectView(frame: frame)
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = roundedMask(radius: cornerRadius)
        background.appearance = NSAppearance(named: .vibrantDark) // don't turn pale in light mode

        let tint = NSView(frame: background.bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.backgroundColor = panelTint.cgColor
        tint.layer?.cornerRadius = cornerRadius
        background.addSubview(tint)

        meter.frame = background.bounds
        meter.autoresizingMask = [.width, .height]
        meter.closeButton.target = self
        meter.closeButton.action = #selector(closeWidget)
        background.addSubview(meter)
        panel.contentView = background

        // Restore the last position, or start in the top-right corner.
        if !panel.setFrameUsingName("SysWidget"), let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - widgetSize.width - 20,
                                         y: visible.maxY - widgetSize.height - 20))
        }
        _ = panel.setFrameAutosaveName("SysWidget")
        fitSavedSize(panel)
        panel.contentMinSize = minimumWidgetSize // after restoring, so an old size isn't clamped first
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// A size saved when there were only two graphs is too short for three, so grow it
    /// once. Any saved size below the minimum is raised too. The top edge stays put unless
    /// that would push the panel off the screen.
    private func fitSavedSize(_ panel: NSPanel) {
        let key = "rowCount"
        let defaults = UserDefaults.standard
        let saved = panel.frame
        var frame = saved
        // A fresh install already has the three-row default size.
        if defaults.integer(forKey: key) != 3 && frame.height != widgetSize.height {
            frame.size.height *= 1.5
        }
        defaults.set(3, forKey: key)
        frame.size.height = max(frame.height, minimumWidgetSize.height)
        guard frame.height != saved.height else { return }

        frame.origin.y = saved.maxY - frame.height
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.height = min(frame.height, visible.height)
            frame.origin.y = max(min(frame.origin.y, visible.maxY - frame.height), visible.minY)
        }
        panel.setFrame(frame, display: true)
    }

    private func buildMenu() {
        let menu = NSMenu()

        toggleWidgetItem = NSMenuItem(title: "Hide Widget",
                                      action: #selector(toggleWidget), keyEquivalent: "")
        toggleWidgetItem.target = self
        menu.addItem(toggleWidgetItem)

        onTopItem = NSMenuItem(title: "Keep on Top",
                               action: #selector(toggleOnTop), keyEquivalent: "")
        onTopItem.target = self
        onTopItem.state = .on
        menu.addItem(onTopItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit SysWidget",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))

        menu.delegate = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.image = menuBarImage(cpu: [], gpu: [], memory: [])
            button.toolTip = "Click for recent CPU and GPU peaks by process"
        }
        statusItem.menu = menu
        meter.menu = menu // right-click the widget for the same menu
    }

    /// Fills in the peak lists each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        peakItems.forEach(menu.removeItem)
        peakItems = peakMenuItems(now: Date())
        for (index, item) in peakItems.enumerated() {
            menu.insertItem(item, at: index)
        }
    }

    private func peakMenuItems(now: Date) -> [NSMenuItem] {
        let minutes = Int(peakWindow / 60)
        var items: [NSMenuItem] = []
        for (title, history) in [("CPU", cpuPeaks), ("GPU", gpuPeaks)] {
            items.append(peakHeaderItem("Top \(title) peaks, last \(minutes) min"))
            let peaks = history.topPeaks(now: now)
            for peak in peaks {
                let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                item.attributedTitle = peakAttributedTitle(peak, now: now)
                item.isEnabled = false
                items.append(item)
            }
            if peaks.isEmpty {
                let item = NSMenuItem(title: "Nothing above \(percentString(minimumPeakUsage))",
                                      action: nil, keyEquivalent: "")
                item.isEnabled = false
                items.append(item)
            }
            items.append(.separator())
        }
        return items
    }

    /// Samples processes off the main thread, because each sample waits for ps to finish.
    private func startProcessSampling() {
        let sampler = ProcessSampler()
        let queue = DispatchQueue(label: "local.syswidget.processes", qos: .utility,
                                  autoreleaseFrequency: .workItem)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: refreshInterval, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let sample = sampler.sample() else { return }
            DispatchQueue.main.async {
                self?.cpuPeaks.record(sample.cpu, at: sample.time)
                self?.gpuPeaks.record(sample.gpu, at: sample.time)
            }
        }
        timer.resume()
        processTimer = timer
    }

    @objc private func tick() {
        let cpu = cpuSampler.sample()
        let gpu = readGPUUsage()
        meter.push(cpu: cpu, gpu: gpu, memory: readMemoryPressure())
        statusItem.button?.image = menuBarImage(cpu: meter.cpuHistory, gpu: meter.gpuHistory,
                                                memory: meter.memoryHistory)
    }

    @objc private func toggleWidget() {
        setWidgetVisible(!panel.isVisible)
    }

    @objc private func closeWidget() {
        setWidgetVisible(false)
    }

    private func setWidgetVisible(_ visible: Bool) {
        if visible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
            meter.resetHover()
        }
        toggleWidgetItem.title = visible ? "Hide Widget" : "Show Widget"
    }

    @objc private func toggleOnTop() {
        let onTop = panel.level != .floating
        panel.level = onTop ? .floating : .normal
        onTopItem.state = onTop ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // no Dock icon
app.run()
