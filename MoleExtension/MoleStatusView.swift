import SwiftUI

struct MoleStatusView: View {
  let status: MoleStatus

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2)

  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        health
        LazyVGrid(columns: columns, spacing: 12) {
          processor
          memory
          ForEach(status.disks ?? [], id: \.mount) { disk in
            card(
              disk.mount == "/" ? "Disk" : (disk.mount as NSString).lastPathComponent, "internaldrive",
              percent(disk.usedPercent), share: disk.usedPercent / 100
            ) {
              Text("\(MoleText.size(disk.total - disk.used)) free of \(MoleText.size(disk.total))")
            }
          }
          ForEach(Array((status.batteries ?? []).enumerated()), id: \.offset) { _, battery in
            card(
              "Battery", "battery.75percent", percent(battery.percent), share: battery.percent / 100,
              tint: battery.percent < 20 ? .red : .green
            ) { Text(batteryDetail(battery)) }
          }
          ForEach(status.activeNetworks, id: \.name) { network in
            card("Network", "network", network.ip ?? "") {
              Text("\(network.name) · ↓ \(MoleStatus.rate(network.rxRateMbs)) · ↑ \(MoleStatus.rate(network.txRateMbs))")
            }
          }
        }
        programs
      }
    }
  }

  // MARK: Cards

  private var health: some View {
    HStack(spacing: 18) {
      ZStack {
        Circle().stroke(.primary.opacity(0.1), lineWidth: 8)
        Circle().trim(from: 0, to: Double(status.healthScore) / 100)
          .stroke(healthTint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
          .rotationEffect(.degrees(-90))
        Text("\(status.healthScore)").font(.system(size: 26, weight: .semibold, design: .rounded))
          .monospacedDigit()
      }
      .frame(width: 78, height: 78)
      .accessibilityLabel("Health score \(status.healthScore) of 100")
      VStack(alignment: .leading, spacing: 4) {
        Text(status.healthScoreMsg ?? "Health").font(.title3.weight(.semibold))
        Text(join([status.hardware?.model, status.hardware?.cpuModel, status.hardware?.osVersion]))
        Text(
          join([
            status.uptime.map { "Up \($0)" }, status.procs.map { "\($0) processes" },
            status.thermal?.cpuTemp.flatMap { $0 > 0 ? "\(Int($0.rounded())) °C" : nil },
            status.thermal?.fanSpeed.flatMap { $0 > 0 ? "Fan \(Int($0)) RPM" : nil },
            status.thermal?.systemPower.flatMap { $0 > 0 ? String(format: "%.1f W", $0) : nil },
          ]))
      }
      .font(.callout).lineLimit(1)
      Spacer(minLength: 0)
    }
    .modifier(MoleCard())
  }

  private var healthTint: Color {
    switch status.healthScore {
    case 80...: .green
    case 60..<80: .yellow
    default: .red
    }
  }

  @ViewBuilder private var processor: some View {
    if let cpu = status.cpu {
      card("Processor", "cpu", percent(cpu.usage ?? 0), share: (cpu.usage ?? 0) / 100) {
        HStack(alignment: .bottom, spacing: 3) {
          ForEach(Array((cpu.perCore ?? []).enumerated()), id: \.offset) { _, usage in
            RoundedRectangle(cornerRadius: 2).fill(tint(usage / 100).opacity(0.85))
              .frame(maxWidth: 12).frame(height: 3 + 15 * min(max(usage / 100, 0), 1))
          }
          Spacer(minLength: 6)
          Text(String(format: "Load %.2f", cpu.load1 ?? 0))
        }
        .frame(height: 18, alignment: .bottom)
      }
    }
  }

  @ViewBuilder private var memory: some View {
    if let memory = status.memory {
      card("Memory", "memorychip", percent(memory.usedPercent ?? 0), share: (memory.usedPercent ?? 0) / 100) {
        Text(
          join([
            "\(ram(memory.used)) of \(ram(memory.total))",
            memory.swapUsed.flatMap { $0 > 0 ? "\(ram($0)) swap" : nil },
          ]))
          .frame(height: 18, alignment: .bottom)
      }
    }
  }

  @ViewBuilder private var programs: some View {
    let programs = (status.topProcesses ?? []).prefix(5)
    if !programs.isEmpty {
      VStack(alignment: .leading, spacing: 7) {
        Label("Busiest Processes", systemImage: "list.number").font(.callout.weight(.semibold))
        ForEach(Array(programs.enumerated()), id: \.offset) { _, program in
          HStack {
            Text(program.name).lineLimit(1)
            Spacer()
            Text(percent(program.cpu ?? 0) + " CPU").frame(width: 90, alignment: .trailing)
            Text(percent(program.memory ?? 0) + " memory").frame(width: 110, alignment: .trailing)
          }
          .font(.callout).monospacedDigit()
        }
      }
      .modifier(MoleCard())
    }
  }

  private func card<Detail: View>(
    _ title: String, _ symbol: String, _ value: String, share: Double? = nil, tint: Color? = nil,
    @ViewBuilder detail: () -> Detail
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(title, systemImage: symbol).font(.callout.weight(.semibold))
        Spacer()
        Text(value).font(.title3.weight(.semibold)).monospacedDigit()
      }
      if let share { MoleBar(share: share, tint: tint ?? self.tint(share)) }
      detail().font(.caption).foregroundStyle(.moleSecondary).lineLimit(1)
    }
    .modifier(MoleCard())
    .accessibilityElement(children: .combine)
  }

  // MARK: Words and colours

  private func tint(_ share: Double) -> Color {
    share >= 0.9 ? .red : share >= 0.75 ? .orange : .accentColor
  }

  private func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

  private func ram(_ bytes: Int64?) -> String {
    ByteCountFormatter.string(fromByteCount: bytes ?? 0, countStyle: .memory)
  }

  private func join(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private func batteryDetail(_ battery: MoleStatus.Battery) -> String {
    join([
      battery.status?.capitalized,
      battery.timeLeft.flatMap { $0.isEmpty || $0 == "0:00" ? nil : "\($0) left" },
      battery.capacity.map { "\($0)% capacity" }, battery.cycleCount.map { "\($0) cycles" },
    ])
  }
}

private struct MoleCard: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}
