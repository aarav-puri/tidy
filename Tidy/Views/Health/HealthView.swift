import SwiftUI
import Charts

/// A one-screen read on how the Mac is doing: a score, the few things worth a
/// look, and live CPU, heat, network, memory, storage and battery cards.
struct HealthView: View {
    @Environment(AppModel.self) private var app
    @State private var showsFindings = true

    private var metrics: MetricsMonitor { app.metrics }
    private var report: HealthReport { HealthReport(app: app) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                findings
                VStack(alignment: .leading, spacing: 14) {
                    Text("Right now")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)], spacing: 16) {
                        CPUCard()
                        HeatCard()
                        NetworkCard()
                        MemoryCard()
                        StorageCard()
                        if metrics.battery != nil { BatteryCard() }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
            .glassGroup(spacing: 24)
        }
        .navigationTitle("Health")
        .onAppear {
            app.refreshVolume()
            metrics.start("health")
        }
        .onDisappear { metrics.stop("health") }
    }

    private var header: some View {
        let report = report
        return HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Health")
                    .font(.system(size: 30, weight: .semibold))
                    .tracking(-0.6)
                Text(report.summary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button {
                app.selection = .smartCleanup
                app.scanMac()
            } label: {
                Label("Full Checkup", systemImage: "stethoscope").padding(.horizontal, 4)
            }
            .glassButtonStyle()
            .controlSize(.large)
            .disabled(app.isScanningMac)
            .help("Scan for junk, leftovers and storage use")
            ScoreRing(score: report.score)
        }
    }

    @ViewBuilder
    private var findings: some View {
        let items = report.findings
        HealthCard(padding: 0) {
            VStack(spacing: 0) {
                Button {
                    withAnimation(.smooth(duration: 0.25)) { showsFindings.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: items.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(items.isEmpty ? Color.green : Color.orange)
                        Text(items.isEmpty ? "Nothing needs a look" : Format.count(items.count, singular: "thing to look at", plural: "things to look at"))
                            .font(.headline)
                        Spacer()
                        if !items.isEmpty {
                            Text(showsFindings ? "Hide" : "Show").foregroundStyle(.secondary)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(showsFindings ? 180 : 0))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(items.isEmpty)
                .accessibilityLabel(items.isEmpty ? "Nothing needs a look" : "\(items.count) things to look at")
                .accessibilityHint(showsFindings ? "Hides the list" : "Shows the list")

                if showsFindings, !items.isEmpty {
                    ForEach(items) { finding in
                        Divider().padding(.leading, 18)
                        FindingRow(finding: finding)
                    }
                }
            }
        }
    }
}

// MARK: - Report

struct HealthFinding: Identifiable {
    enum Severity: Int { case notice = 4, warning = 10, critical = 22 }

    let id: String
    let symbol: String
    let title: String
    let detail: String
    let severity: Severity
    var action: (title: String, destination: SidebarItem)?
}

/// Turns live readings into a score and a short list of findings.
@MainActor
struct HealthReport {
    let findings: [HealthFinding]
    let score: Int

    init(app: AppModel) {
        let metrics = app.metrics
        var items: [HealthFinding] = []

        if let volume = app.volume {
            if volume.utilization > 0.9 {
                items.append(.init(id: "disk", symbol: "internaldrive", title: "Your startup disk is almost full",
                                   detail: "\(Format.bytes(volume.available)) left. macOS slows down when it has little room to work.",
                                   severity: .critical, action: ("Smart Cleanup", .smartCleanup)))
            } else if volume.utilization > 0.8 {
                items.append(.init(id: "disk", symbol: "internaldrive", title: "Storage is getting full",
                                   detail: "\(Format.bytes(volume.available)) of \(Format.bytes(volume.total)) left.",
                                   severity: .warning, action: ("Storage Explorer", .storageExplorer)))
            }
        }
        if let memory = metrics.memory {
            if memory.pressure != .normal {
                items.append(.init(id: "pressure", symbol: "memorychip", title: "Memory is under pressure",
                                   detail: memory.pressure.explanation,
                                   severity: memory.pressure == .critical ? .critical : .warning, action: ("Performance", .performance)))
            } else if memory.swapUsed > 2 * 1_073_741_824 {
                items.append(.init(id: "swap", symbol: "memorychip", title: "Your Mac is leaning on swap",
                                   detail: "\(Format.memory(memory.swapUsed)) of memory is on disk. Quitting apps you aren't using frees it.",
                                   severity: .notice, action: ("Performance", .performance)))
            }
        }
        if metrics.heat.rawValue >= HeatLevel.hot.rawValue {
            items.append(.init(id: "heat", symbol: "thermometer.high", title: "Your Mac is running \(metrics.heat.title.lowercased())",
                               detail: metrics.heat.explanation, severity: metrics.heat == .veryHot ? .critical : .warning,
                               action: ("Performance", .performance)))
        }
        let recent = metrics.cpuHistory.suffix(30)
        if recent.count >= 15, recent.map(\.value).reduce(0, +) / Double(recent.count) > 0.8 {
            items.append(.init(id: "cpu", symbol: "cpu", title: "The CPU has been busy for a while",
                               detail: "Over 80% for the last minute. See which apps are using it.",
                               severity: .warning, action: ("Performance", .performance)))
        }
        if let battery = metrics.battery, let capacity = battery.maximumCapacity, capacity < 0.8 {
            items.append(.init(id: "battery", symbol: "battery.25percent", title: "Battery service recommended",
                               detail: "It holds \(Format.percent(capacity)) of its original charge.", severity: .warning))
        }
        if let boot = HealthReport.bootDate, let days = Calendar.current.dateComponents([.day], from: boot, to: .now).day, days >= 14 {
            items.append(.init(id: "uptime", symbol: "arrow.clockwise", title: "Restart when you get a chance",
                               detail: "Your Mac has been on for \(days) days. A restart clears memory and finishes updates.",
                               severity: .notice))
        }
        if app.cleanup.phase.hasResults, app.cleanup.reclaimable > 1_000_000_000 {
            items.append(.init(id: "junk", symbol: "eraser", title: "\(Format.bytes(app.cleanup.reclaimable)) of junk can go",
                               detail: "Caches, logs and leftovers that are safe to remove.",
                               severity: .notice, action: ("Review", .smartCleanup)))
        }
        if !app.hasFullDiskAccess {
            items.append(.init(id: "access", symbol: "lock", title: "Tidy can't see everything",
                               detail: "Without Full Disk Access, the Trash, app containers and backups are skipped.",
                               severity: .notice))
        }

        findings = items.sorted { $0.severity.rawValue > $1.severity.rawValue }
        score = max(0, 100 - items.reduce(0) { $0 + $1.severity.rawValue })
    }

    var summary: String {
        let opener = score >= 85 ? "Your Mac is in good shape." : score >= 65 ? "Your Mac is fine." : "Your Mac needs some attention."
        switch findings.count {
        case 0: return "Your Mac is in good shape. Nothing needs a look."
        case 1: return "\(opener) 1 thing is worth a look."
        default: return "\(opener) \(findings.count) things are worth a look."
        }
    }

    private static let bootDate = HealthSensors.bootDate()
}

// MARK: - Pieces

private struct HealthCard<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), clear: true)
    }
}

/// The shared card layout: a labeled header with a large reading, a caption, then the visual.
private struct MetricCard<Visual: View>: View {
    let symbol: String
    let title: String
    let value: String
    var unit: String?
    let caption: String
    @ViewBuilder var visual: Visual

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(title, systemImage: symbol)
                            .font(.headline)
                        Spacer()
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(value)
                                .font(.system(size: 28, weight: .semibold).monospacedDigit())
                                .tracking(-0.5)
                                .contentTransition(.numericText())
                            if let unit {
                                Text(unit).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                visual
            }
            .frame(minHeight: 170, alignment: .top)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ScoreRing: View {
    let score: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { score >= 85 ? .green : score >= 65 ? .yellow : .orange }
    private var label: String { score >= 85 ? "Good" : score >= 65 ? "Fair" : "Needs care" }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 6)
                Circle()
                    .trim(from: 0, to: Double(score) / 100)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(score)")
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
            }
            .frame(width: 58, height: 58)
            .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: score)
            VStack(alignment: .leading, spacing: 1) {
                Text("Health score").font(.caption).foregroundStyle(.secondary)
                Text(label).font(.headline)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Health score \(score), \(label)")
    }
}

private struct FindingRow: View {
    @Environment(AppModel.self) private var app
    let finding: HealthFinding

    private var tint: Color {
        switch finding.severity {
        case .critical: .red
        case .warning: .orange
        case .notice: .secondary
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: finding.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).font(.body.weight(.medium))
                Text(finding.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let action = finding.action {
                Button(action.title) { app.selection = action.destination }
                    .glassButtonStyle()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

// MARK: - Cards

private struct CPUCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let metrics = app.metrics
        let loads = metrics.coreLoads
        let layout = app.isDemo ? (performance: 8, efficiency: 4) : HealthSensors.coreLayout()
        let split = layout.map { $0.performance + $0.efficiency == loads.count } ?? false
        MetricCard(symbol: "cpu", title: "CPU", value: metrics.cpu.map { "\(Int(($0.total * 100).rounded()))" } ?? "–", unit: "%",
                   caption: caption(layout)) {
            if loads.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 96)
            } else if split, let layout {
                // Each group's width follows its core count, so every bar is the same width.
                GeometryReader { proxy in
                    let gap: CGFloat = 18
                    let unit = (proxy.size.width - gap) / CGFloat(loads.count)
                    HStack(alignment: .bottom, spacing: gap) {
                        CoreBars(title: "Performance", loads: Array(loads.suffix(layout.performance)), tint: .blue)
                            .frame(width: unit * CGFloat(layout.performance))
                        CoreBars(title: "Efficiency", loads: Array(loads.prefix(layout.efficiency)), tint: .teal)
                            .frame(width: unit * CGFloat(layout.efficiency))
                    }
                }
                .frame(height: 100)
            } else {
                CoreBars(title: "Cores", loads: loads, tint: .blue)
            }
        }
    }

    private func caption(_ layout: (performance: Int, efficiency: Int)?) -> String {
        let count = app.metrics.coreLoads.isEmpty ? (layout.map { $0.performance + $0.efficiency } ?? 0) : app.metrics.coreLoads.count
        guard count > 0 else { return app.macInfo.processor }
        if let layout { return "\(count) cores · \(layout.performance) performance, \(layout.efficiency) efficiency" }
        return "\(count) cores"
    }
}

private struct CoreBars: View {
    let title: String
    let loads: [Double]
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(loads.indices, id: \.self) { index in
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary.opacity(0.6))
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(tint.gradient)
                                .frame(height: max(4, proxy.size.height * loads[index]))
                        }
                    }
                }
            }
            .frame(height: 76)
            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: loads)
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) cores")
        .accessibilityValue(loads.map { Format.percent($0) }.joined(separator: ", "))
    }
}

private struct HeatCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let heat = app.metrics.heat
        MetricCard(symbol: "thermometer.medium", title: "Heat", value: heat.title, caption: heat.explanation) {
            HStack(spacing: 6) {
                ForEach(HeatLevel.allCases, id: \.self) { level in
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(level == heat ? AnyShapeStyle(color(level).gradient) : AnyShapeStyle(.quaternary.opacity(0.6)))
                            .frame(height: 76)
                        Text(level.title)
                            .font(.caption.weight(level == heat ? .semibold : .regular))
                            .foregroundStyle(level == heat ? .primary : .secondary)
                    }
                }
            }
        }
    }

    private func color(_ level: HeatLevel) -> Color {
        switch level {
        case .normal: .green
        case .warm: .yellow
        case .hot: .orange
        case .veryHot: .red
        }
    }
}

private struct NetworkCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let metrics = app.metrics
        let total = Format.rate(metrics.networkDown + metrics.networkUp).split(separator: " ", maxSplits: 1)
        MetricCard(symbol: "network", title: "Network", value: String(total.first ?? "0"), unit: total.count > 1 ? String(total[1]) : nil,
                   caption: "Down \(Format.rate(metrics.networkDown)), up \(Format.rate(metrics.networkUp))") {
            VStack(alignment: .leading, spacing: 8) {
                Chart {
                    ForEach(metrics.networkDownHistory) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Rate", point.value), series: .value("Direction", "Down"))
                            .foregroundStyle(Color.blue)
                            .interpolationMethod(.monotone)
                    }
                    ForEach(metrics.networkUpHistory) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Rate", point.value), series: .value("Direction", "Up"))
                            .foregroundStyle(Color.orange)
                            .interpolationMethod(.monotone)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let v = value.as(Double.self) { Text(v == 0 ? "0" : Format.rate(v)).font(.caption2) } }
                    }
                }
                .frame(height: 76)
                HStack(spacing: 14) {
                    Legend(color: .blue, title: "Down")
                    Legend(color: .orange, title: "Up")
                }
            }
        }
    }
}

private struct Legend: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MemoryCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let memory = app.metrics.memory
        let used = memory.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0
        MetricCard(symbol: "memorychip", title: "Memory", value: memory == nil ? "–" : "\(Int((used * 100).rounded()))", unit: "%",
                   caption: memory.map { "\(Format.memory($0.used)) of \(Format.memory($0.total)) used · pressure \($0.pressure.title.lowercased())" } ?? "Measuring…") {
            VStack(alignment: .leading, spacing: 8) {
                MetricChart(points: app.metrics.memoryHistory, maxValue: 1, tint: pressureColor(memory?.pressure), height: 76, format: { Format.percent($0) })
                Text(memory.map { "Swap \(Format.memory($0.swapUsed))" } ?? " ")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func pressureColor(_ pressure: MemoryPressure?) -> Color {
        switch pressure {
        case .warning: .yellow
        case .critical: .red
        default: .green
        }
    }
}

private struct StorageCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let volume = app.volume {
            let parts = Format.bytes(volume.available).split(separator: " ", maxSplits: 1)
            let tint: Color = volume.utilization > 0.9 ? .red : volume.utilization > 0.8 ? .orange : .accentColor
            MetricCard(symbol: "internaldrive", title: "Storage", value: String(parts.first ?? ""), unit: parts.count > 1 ? String(parts[1]) : nil,
                       caption: "Available of \(Format.bytes(volume.total)) on \(volume.name)") {
                VStack(alignment: .leading, spacing: 8) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary.opacity(0.6))
                            Capsule().fill(tint.gradient).frame(width: max(8, proxy.size.width * volume.utilization))
                        }
                    }
                    .frame(height: 12)
                    HStack {
                        Text("\(Format.percent(volume.utilization)) used")
                        Spacer()
                        if volume.purgeable > 0 {
                            Text("\(Format.bytes(volume.purgeable)) purgeable")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Open Storage Explorer") { app.selection = .storageExplorer }
                        .glassButtonStyle()
                }
            }
        }
    }
}

private struct BatteryCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let battery = app.metrics.battery {
            MetricCard(symbol: symbol(battery), title: "Battery", value: "\(Int((battery.charge * 100).rounded()))", unit: "%",
                       caption: battery.isCharging ? "Charging" : battery.isPluggedIn ? "Plugged in, not charging" : "On battery") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                    row("Condition", battery.condition)
                    if let capacity = battery.maximumCapacity { row("Maximum capacity", Format.percent(capacity)) }
                    if let cycles = battery.cycleCount { row("Charge cycles", cycles.formatted()) }
                }
                .font(.callout)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit().gridColumnAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func symbol(_ battery: BatteryInfo) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.charge {
        case ..<0.15: return "battery.0percent"
        case ..<0.4: return "battery.25percent"
        case ..<0.65: return "battery.50percent"
        case ..<0.9: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
