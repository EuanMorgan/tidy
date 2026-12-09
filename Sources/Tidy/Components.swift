import AppKit
import SwiftUI
import TidyCore

enum RingMode: Equatable {
    case resting
    case working
    case filled(Double)
}

/// The large ring at the top of each module. It spins while working and fills to show a result.
struct ScanRing<Center: View>: View {
    let palette: Palette
    let mode: RingMode
    var diameter: CGFloat = 240
    @ViewBuilder let center: Center

    private var lineWidth: CGFloat { diameter * 0.075 }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [palette.start.opacity(0.35), palette.end.opacity(0.08), .clear], center: .center, startRadius: 0, endRadius: diameter * 0.55))
                .blur(radius: diameter * 0.06)
            Circle()
                .stroke(.primary.opacity(0.08), lineWidth: lineWidth)
            arc
            center
        }
        .frame(width: diameter, height: diameter)
        .padding(lineWidth / 2)
    }

    @ViewBuilder private var arc: some View {
        switch mode {
        case .resting:
            Circle()
                .trim(from: 0, to: 1)
                .stroke(palette.angular, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .opacity(0.45)
        case .working:
            TimelineView(.animation) { context in
                let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360
                Circle()
                    .trim(from: 0, to: 0.32)
                    .stroke(palette.angular, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(angle))
                    .shadow(color: palette.start.opacity(0.7), radius: lineWidth * 0.6)
            }
        case .filled(let fraction):
            Circle()
                .trim(from: 0, to: max(0.002, fraction))
                .stroke(palette.angular, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: palette.start.opacity(0.6), radius: lineWidth * 0.5)
        }
    }
}

struct SelectionMark: View {
    enum State { case none, some, all }

    let state: State
    let palette: Palette

    var body: some View {
        Image(systemName: state == .all ? "checkmark.circle.fill" : state == .some ? "minus.circle.fill" : "circle")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(state == .none ? AnyShapeStyle(.tertiary) : AnyShapeStyle(palette.gradient))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 22)
    }
}

struct FileIcon: View {
    let url: URL
    var size: CGFloat = 28

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

struct GlassCard<Content: View>: View {
    var padding: CGFloat = 18
    var cornerRadius: CGFloat = 22
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.hasFullDiskAccess {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tidy can't see everything yet")
                        .font(.headline)
                    Text("Give Tidy Full Disk Access so it can check the Trash, Mail and app containers.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Settings") { AppModel.openFullDiskAccessSettings() }
                    .buttonStyle(.glass)
                Button("Check again") { model.refreshAccess() }
                    .buttonStyle(.borderless)
            }
            .padding(14)
            .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 16))
        }
    }
}

extension Date {
    var relativeDescription: String {
        RelativeDateTimeFormatter().localizedString(for: self, relativeTo: .now)
    }
}

func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}
