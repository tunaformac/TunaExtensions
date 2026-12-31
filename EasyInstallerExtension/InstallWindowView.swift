import AppKit
import SwiftUI

struct InstallWindowView: View {
  let model: InstallWindowModel

  var body: some View {
    VStack(spacing: 14) {
      Image(nsImage: model.icon).resizable().scaledToFit().frame(width: 84, height: 84)
        .accessibilityHidden(true)
      VStack(spacing: 5) {
        Text(title).font(.system(size: 22, weight: .semibold, design: .rounded)).lineLimit(1)
        if let versions { Text(versions).font(.callout.weight(.medium)).monospacedDigit() }
      }
      if let assessment = model.prepared?.assessment {
        Label(assessment.summary, systemImage: symbol(for: assessment))
          .font(.callout).foregroundStyle(.installSecondary).lineLimit(1)
      }
      detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      footer
    }
    .padding(24)
    // The system's own dialog. A destructive button is never the default, so Return can't press it.
    .confirmationDialog(
      title, isPresented: Binding(get: { model.state == .confirming }, set: { _ in }),
      titleVisibility: .visible
    ) {
      Button("Replace", role: .destructive) { model.replace() }
      Button("Cancel", role: .cancel) { if model.state == .confirming { model.handle(.escape) } }
    } message: {
      Text([versions, replaceMessage].compactMap { $0 }.joined(separator: "\n\n"))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(InstallGlass())
  }

  private var name: String { model.name }

  private var title: String {
    switch model.state {
    case .working, .cancelling: "Installing \(name)"
    case .confirming: "Replace \(name)?"
    case .installed: "\(name) Installed"
    case .stopped(let title, _): title
    }
  }

  private var versions: String? {
    if model.state == .confirming {
      let unknown = "unknown version"
      return "\(model.prepared?.existingVersion ?? unknown) → \(model.version ?? unknown)"
    }
    // The title doesn't name the app here.
    if case .stopped = model.state { return "\(name) \(model.version ?? "")" }
    return model.version.map { "Version \($0)" }
  }

  private func symbol(for assessment: Assessment) -> String {
    switch assessment {
    case .trusted: "checkmark.shield"
    case .unidentified: "exclamationmark.shield"
    case .refused: "xmark.shield"
    }
  }

  @ViewBuilder private var detail: some View {
    switch model.state {
    case .working(let step): progress(step.title)
    case .cancelling: progress("Cancelling…")
    case .confirming: EmptyView()
    case .installed(let note): message(note)
    case .stopped(_, let text): message(text)
    }
  }

  private var replaceMessage: String? {
    model.prepared.map {
      "The copy in \($0.destination.deletingLastPathComponent().path) moves to the Trash, and so does \($0.source.lastPathComponent)."
    }
  }

  private func progress(_ text: String) -> some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text(text).font(.callout)
    }
  }

  private func message(_ text: String) -> some View {
    Text(text).font(.callout).multilineTextAlignment(.center).minimumScaleFactor(0.8)
      .textSelection(.enabled)
  }

  @ViewBuilder private var footer: some View {
    HStack(spacing: 10) {
      switch model.state {
      case .working(.installing), .cancelling, .confirming: EmptyView()
      case .working: button("Cancel", hint: "Esc") { model.handle(.escape) }
      case .installed, .stopped: button("Close", hint: "Esc") { model.handle(.escape) }
      }
    }
    .controlSize(.large)
    .frame(height: 30)
  }

  private func button(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title)
        Text(hint).font(.caption).opacity(0.65)
      }
      .frame(minWidth: 110)
    }
    .accessibilityLabel(title)
  }
}

/// The system's secondary shade loses its contrast on glass, so this one is fixed.
extension ShapeStyle where Self == Color {
  fileprivate static var installSecondary: Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          ? NSColor(white: 1, alpha: 0.82) : NSColor(white: 0, alpha: 0.66)
      })
  }
}
