import SwiftUI

struct StatusView: View {
    @Bindable var model: StatusModel

    private let columns = [GridItem(.adaptive(minimum: 230), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    healthCard
                    cpuCard
                    gpuCard
                    memoryCard
                    batteryCard
                    diskCard
                    networkCard
                    thermalCard
                }
                processCard
            }
            .padding(14)
        }
        .navigationTitle("Status")
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: Cards

    private var healthCard: some View {
        let report = model.health
        return StatCard(title: "Health", symbol: "heart.text.square", chips: [SystemSampler.chip.replacingOccurrences(of: "Apple ", with: ""), StatusFormat.memory(SystemSampler.physicalMemory)]) {
            HeroNumber(value: "\(report.score)", unit: report.label)
        } middle: {
            VStack(alignment: .leading, spacing: 3) {
                if report.issues.isEmpty {
                    Label("All checks passed", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(report.issues.prefix(3), id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .lineLimit(1)
                            .help(issue)
                    }
                }
            }
            .font(.caption)
        } footer: {
            if let boot = SystemSampler.bootTime {
                Text("\(SystemSampler.osVersion) · up \(StatusFormat.duration(Date().timeIntervalSince(boot)))")
                    .help("Running since \(boot.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text(SystemSampler.osVersion)
            }
        }
    }

    private var cpuCard: some View {
        StatCard(title: "CPU", symbol: "cpu", chips: ["\(SystemSampler.cores) cores"]) {
            HeroNumber(value: StatusFormat.number(model.cpu), unit: "%")
        } middle: {
            Sparkline(values: model.cpuHistory, ceiling: 100)
        } footer: {
            Text("Load \(StatusFormat.number(model.loadAverage, digits: 1)) · last 2 min")
        }
    }

    private var gpuCard: some View {
        StatCard(title: "GPU", symbol: "display", chips: []) {
            HeroNumber(value: model.gpu.map { StatusFormat.number($0) } ?? "–", unit: model.gpu == nil ? "" : "%")
        } middle: {
            Sparkline(values: model.gpuHistory, ceiling: 100)
        } footer: {
            Text(model.gpu == nil ? "Not reported by this Mac" : "Busiest GPU · last 2 min")
        }
    }

    private var memoryCard: some View {
        let m = model.memory
        return StatCard(title: "Memory", symbol: "memorychip", chips: m.map { ["Pressure \($0.pressure)%"] } ?? []) {
            HeroNumber(value: m.map { StatusFormat.number($0.usedPercent) } ?? "–", unit: "%")
        } middle: {
            Sparkline(values: model.memoryHistory, ceiling: 100)
        } footer: {
            if let m {
                Text("\(StatusFormat.memory(m.used)) of \(StatusFormat.memory(m.total)) · \(StatusFormat.memory(m.swapUsed)) swap")
            }
        }
    }

    private var batteryCard: some View {
        let b = model.battery
        return StatCard(title: "Battery", symbol: "battery.75percent", chips: b?.health.map { ["\($0)% health"] } ?? []) {
            if let b {
                HeroNumber(value: "\(b.percent)", unit: "% · " + batteryState(b))
            } else {
                HeroNumber(value: "–", unit: "")
            }
        } middle: {
            if let b { Meter(fraction: Double(b.percent) / 100) }
        } footer: {
            if let b {
                Text([
                    b.cycles.map { "\($0) cycles" },
                    b.temperature.map { "\(StatusFormat.number($0)) °C" },
                    b.minutesLeft.map { "\($0 / 60) h \($0 % 60) min \(b.charging ? "to full" : "left")" },
                ].compactMap { $0 }.joined(separator: " · "))
            } else {
                Text("This Mac has no battery")
            }
        }
    }

    private func batteryState(_ b: BatteryStats) -> String {
        if b.charging { return "Charging" + (b.adapterWatts.map { " \($0) W" } ?? "") }
        if b.onAC { return "Plugged in" + (b.adapterWatts.map { " \($0) W" } ?? "") }
        return "On battery"
    }

    private var diskCard: some View {
        let d = model.disk
        let used = d.map { $0.total - $0.free } ?? 0
        let fraction = d.map { Double(used) / Double(max($0.total, 1)) } ?? 0
        return StatCard(title: "Disk", symbol: "internaldrive", chips: d.map { [FileSize.format($0.total)] } ?? []) {
            HeroNumber(value: d.map { FileSize.format($0.free) } ?? "–", unit: "free")
        } middle: {
            Meter(fraction: fraction)
        } footer: {
            if d != nil { Text("\(FileSize.format(used)) used · \(StatusFormat.number(fraction * 100))%") }
        }
    }

    private var networkCard: some View {
        StatCard(title: "Network", symbol: "network", chips: []) {
            HeroNumber(value: StatusFormat.rate(model.netDown), unit: "down")
        } middle: {
            Sparkline(values: model.netHistory, ceiling: nil)
        } footer: {
            Text("↑ \(StatusFormat.rate(model.netUp)) · last 2 min")
        }
    }

    private var thermalCard: some View {
        let t = StatusFormat.thermal(model.thermal)
        return StatCard(title: "Thermal", symbol: "thermometer.medium", chips: []) {
            HeroNumber(value: t.label, unit: "")
        } middle: {
            Label(t.detail, systemImage: t.symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
        } footer: {
            Text("As reported by macOS")
        }
    }

    // MARK: Processes

    private var processCard: some View {
        let groups = model.topGroups
        let maxCPU = max(groups.map(\.cpu).max() ?? 0, 100)
        return VStack(spacing: 0) {
            HStack {
                Label("Top apps and tools", systemImage: "list.number")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Sort", selection: $model.sort) {
                    ForEach(StatusModel.Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if groups.isEmpty {
                ProgressView().controlSize(.small).padding(20)
            }
            ForEach(groups) { group in
                HStack(spacing: 10) {
                    Group {
                        if let app = group.appPath {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app)).resizable()
                        } else {
                            Image(systemName: "terminal").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 18, height: 18)
                    Text(group.name).lineLimit(1)
                    if group.count > 1 {
                        Text("\(group.count) processes").font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    Text(StatusFormat.memory(group.memBytes))
                        .monospacedDigit()
                        .frame(width: 84, alignment: .trailing)
                    Meter(fraction: group.cpu / maxCPU)
                        .frame(width: 70)
                    Text("\(StatusFormat.number(group.cpu, digits: 1))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .trailing)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .help(group.appPath ?? group.name)
            }
            Text("Memory is resident size added up over each app's processes; CPU is percent of one core.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Building blocks

/// One figure with its context: title, the number, a small visual, a line of detail.
struct StatCard<Hero: View, Middle: View, Footer: View>: View {
    let title: String
    let symbol: String
    let chips: [String]
    @ViewBuilder let hero: Hero
    @ViewBuilder let middle: Middle
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                ForEach(chips, id: \.self) { Badge(text: $0) }
            }
            .frame(height: 20)
            hero
            middle
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
            footer
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(minHeight: 14)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct HeroNumber: View {
    let value: String
    let unit: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(value)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(unit)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// A filled bar for "how much of the whole".
struct Meter: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Color.accentColor)
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 6)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// Recent history as a thin line over a faint fill. One series, one colour, no axes:
/// the number above it carries the value, the line only shows the shape.
struct Sparkline: View {
    let values: [Double]
    /// Top of the scale; nil scales to the largest value shown.
    let ceiling: Double?

    var body: some View {
        GeometryReader { geo in
            let top = max(ceiling ?? (values.max() ?? 0), 1)
            let points = Self.points(values, top: top, size: geo.size, slots: StatusModel.historyLength)
            ZStack {
                if points.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: points[0].x, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: points[points.count - 1].x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(Color.accentColor.opacity(0.12))
                    Path { p in
                        p.move(to: points[0])
                        points.dropFirst().forEach { p.addLine(to: $0) }
                    }
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                Rectangle().fill(.quaternary).frame(height: 1)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .accessibilityHidden(true)
    }

    /// Newest value at the right edge; the line grows leftwards as history fills.
    static func points(_ values: [Double], top: Double, size: CGSize, slots: Int) -> [CGPoint] {
        guard slots > 1, top > 0 else { return [] }
        let step = size.width / CGFloat(slots - 1)
        let offset = slots - values.count
        return values.enumerated().map { index, value in
            CGPoint(
                x: CGFloat(offset + index) * step,
                y: size.height - CGFloat(max(0, min(value, top)) / top) * (size.height - 1.5) - 0.75)
        }
    }
}
