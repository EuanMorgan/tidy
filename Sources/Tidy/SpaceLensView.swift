import AppKit
import SwiftUI
import TidyCore

@MainActor @Observable
final class SpaceLensModel {
    private(set) var root: FileNode?
    /// From the root down to the folder in focus.
    private(set) var trail: [FileNode] = []
    private(set) var isScanning = false
    private(set) var progress = ScanReporter.Snapshot()
    private(set) var revision = 0
    /// For a map of the whole disk, the space in use that the map doesn't show.
    private(set) var hiddenBytes: Int64?
    var lastError: String?
    private var scanTask: Task<Void, Never>?

    var focus: FileNode? { trail.last }

    func scan(_ url: URL) {
        scanTask?.cancel()
        isScanning = true
        progress = .init()
        scanTask = Task {
            let map = await runScan(onProgress: { self.progress = $0 }) { reporter in
                await SpaceLens.map(url, reporter: reporter)
            }
            guard !Task.isCancelled else { return }
            hiddenBytes = url.path == "/" ? SpaceLens.usedOnStartupDisk().map { max(0, $0 - map.size) } : nil
            root = map
            trail = [map]
            isScanning = false
        }
    }

    func cancel() {
        scanTask?.cancel()
        isScanning = false
    }

    func open(_ node: FileNode) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        withAnimation(.smooth(duration: 0.35)) { trail.append(node) }
    }

    func goUp(to index: Int? = nil) {
        guard trail.count > 1 else { return }
        withAnimation(.smooth(duration: 0.35)) { trail.removeLast(trail.count - 1 - (index ?? trail.count - 2)) }
    }

    func moveToTrash(_ node: FileNode, _ locations: Locations) {
        let report = Disposer(locations: locations).dispose([CleanupItem(url: node.url, size: node.size, isRecommended: true)], as: .moveToTrash)
        if report.removed.isEmpty {
            lastError = report.failures.first?.reason
        } else {
            FileNode.detach(node, ancestors: trail)
            lastError = nil
            revision += 1
        }
    }
}

private extension FileNode {
    /// The disk's top folder has no name, so it goes by the disk's.
    var label: String { url.path == "/" ? FileManager.default.displayName(atPath: "/") : name }
}

/// One arc in the sunburst.
private struct Segment: Identifiable {
    let node: FileNode
    let depth: Int
    let start: Angle
    let end: Angle
    let color: Color
    var id: URL { node.url }
}

private let segmentColors: [Color] = [0x22D3EE, 0xA855F7, 0xFF6B9A, 0xFFB347, 0x5EEAD4, 0x6366F1, 0xA3E635, 0xF59E0B, 0x3B82F6, 0xEC4899].map { Color(hex: $0) }

struct SpaceLensView: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: FileNode?
    private let palette = Module.spaceLens.palette

    private var lens: SpaceLensModel { model.spaceLens }

    var body: some View {
        Group {
            if lens.isScanning {
                scanning
            } else if let focus = lens.focus {
                results(focus)
            } else {
                start
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if model.autoScan, lens.root == nil, !lens.isScanning { lens.scan(model.locations.isRealHome ? wholeDisk : model.locations.home) }
        }
    }

    private var wholeDisk: URL { URL(fileURLWithPath: "/") }

    private var start: some View {
        VStack(spacing: 28) {
            ScanRing(palette: palette, mode: .resting) {
                Image(systemName: Module.spaceLens.symbol)
                    .font(.system(size: 64, weight: .medium))
                    .foregroundStyle(palette.gradient)
            }
            VStack(spacing: 8) {
                Text("Space Lens").font(.system(size: 30, weight: .bold, design: .rounded))
                Text(Module.spaceLens.blurb).font(.title3).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if model.locations.isRealHome {
                    Button("Map the whole disk") { lens.scan(wholeDisk) }
                        .buttonStyle(.glassProminent)
                        .tint(palette.end)
                        .controlSize(.extraLarge)
                    Button("Map my home folder") { lens.scan(model.locations.home) }
                        .buttonStyle(.glass)
                        .controlSize(.extraLarge)
                } else {
                    Button("Map my home folder") { lens.scan(model.locations.home) }
                        .buttonStyle(.glassProminent)
                        .tint(palette.end)
                        .controlSize(.extraLarge)
                }
                Button("Choose a folder…") { chooseFolder() }
                    .buttonStyle(.glass)
                    .controlSize(.extraLarge)
            }
        }
    }

    private var scanning: some View {
        VStack(spacing: 28) {
            ScanRing(palette: palette, mode: .working) {
                VStack(spacing: 4) {
                    BigBytes(bytes: lens.progress.bytesFound, size: 40)
                    Text("\(lens.progress.filesVisited.formatted()) files").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Text(lens.progress.currentPath)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 460)
            Button("Stop") { lens.cancel() }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
    }

    private func results(_ focus: FileNode) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                breadcrumbs
                Sunburst(focus: focus, hovered: $hovered, revision: lens.revision) { node in
                    if node === focus { lens.goUp() } else { lens.open(node) }
                }
                .padding(12)
                if let error = lens.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            ChildList(focus: focus, hovered: $hovered, revision: lens.revision, palette: palette)
                .frame(width: 330)
                .padding(.vertical, 20)
                .padding(.trailing, 20)
        }
    }

    private var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button("Back", systemImage: "chevron.left") { lens.goUp() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .disabled(lens.trail.count < 2)
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(Array(lens.trail.enumerated()), id: \.element.id) { index, node in
                        if index > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                        Button(index > 0 ? node.name : node.url.path == "/" ? node.label : node.url.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                            lens.goUp(to: index)
                        }
                        .buttonStyle(.borderless)
                        .fontWeight(index == lens.trail.count - 1 ? .semibold : .regular)
                    }
                }
            }
            .scrollIndicators(.hidden)
            Button("Rescan", systemImage: "arrow.clockwise") { if let root = lens.root { lens.scan(root.url) } }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
            Button("Choose a folder…", systemImage: "folder") { chooseFolder() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Map"
        if panel.runModal() == .OK, let url = panel.url { lens.scan(url) }
    }
}

private struct Sunburst: View {
    let focus: FileNode
    @Binding var hovered: FileNode?
    let revision: Int
    let onSelect: (FileNode) -> Void

    private let rings = 4

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let hole = side * 0.17
            let band = (side / 2 - hole) / CGFloat(rings)
            let segments = layout()
            ZStack {
                Canvas { context, _ in
                    for segment in segments {
                        let inner = hole + band * CGFloat(segment.depth - 1) + 1.5
                        let outer = inner + band - 3
                        var path = Path()
                        path.addArc(center: center, radius: outer, startAngle: segment.start, endAngle: segment.end, clockwise: false)
                        path.addArc(center: center, radius: inner, startAngle: segment.end, endAngle: segment.start, clockwise: true)
                        path.closeSubpath()
                        let isHovered = hovered === segment.node
                        let opacity = isHovered ? 1 : (hovered == nil ? 1 - Double(segment.depth - 1) * 0.16 : 0.42)
                        context.fill(path, with: .color(segment.color.opacity(opacity)))
                        if isHovered {
                            context.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: 2)
                        }
                    }
                }
                .shadow(color: .black.opacity(0.18), radius: 18, y: 6)

                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: hole * 2 - 8, height: hole * 2 - 8)
                    .overlay {
                        let shown = hovered ?? focus
                        VStack(spacing: 2) {
                            BigBytes(bytes: shown.size, size: hole * 0.32)
                            Text(shown.label)
                                .font(.system(size: max(10, hole * 0.11), weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: hole * 1.5)
                        }
                    }
                    .position(center)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = hit(point, center: center, hole: hole, band: band, segments: segments)
                case .ended: hovered = nil
                }
            }
            .onTapGesture { point in
                if hypot(point.x - center.x, point.y - center.y) < hole {
                    onSelect(focus)
                } else if let node = hit(point, center: center, hole: hole, band: band, segments: segments) {
                    hovered = nil
                    onSelect(node)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .id(revision)
    }

    private func layout() -> [Segment] {
        var segments: [Segment] = []
        func place(_ node: FileNode, depth: Int, start: Double, span: Double, color: Color?) {
            guard depth <= rings, node.size > 0 else { return }
            var cursor = start
            for (index, child) in node.children.enumerated() {
                let childSpan = span * Double(child.size) / Double(node.size)
                if childSpan < 0.006 { break }
                let childColor = color ?? segmentColors[index % segmentColors.count]
                segments.append(Segment(node: child, depth: depth, start: .radians(cursor - .pi / 2), end: .radians(cursor + childSpan - .pi / 2), color: childColor))
                place(child, depth: depth + 1, start: cursor, span: childSpan, color: childColor)
                cursor += childSpan
            }
        }
        place(focus, depth: 1, start: 0, span: 2 * .pi, color: nil)
        return segments
    }

    private func hit(_ point: CGPoint, center: CGPoint, hole: CGFloat, band: CGFloat, segments: [Segment]) -> FileNode? {
        let dx = point.x - center.x, dy = point.y - center.y
        let radius = hypot(dx, dy)
        guard radius >= hole else { return nil }
        let depth = Int((radius - hole) / band) + 1
        var angle = atan2(dy, dx)
        if angle < -.pi / 2 { angle += 2 * .pi }
        return segments.first { $0.depth == depth && $0.start.radians <= angle && angle < $0.end.radians }?.node
    }
}

private struct ChildList: View {
    let focus: FileNode
    @Binding var hovered: FileNode?
    let revision: Int
    let palette: Palette
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(focus.label).font(.title3.weight(.semibold)).lineLimit(1)
                Text("\(Bytes.string(focus.size)) in \(focus.children.count) items shown").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(focus.children.enumerated()), id: \.element.id) { index, child in
                        row(child, color: segmentColors[index % segmentColors.count])
                    }
                    if focus.otherSize > 0 {
                        HStack {
                            Image(systemName: "ellipsis.circle").frame(width: 24).foregroundStyle(.secondary)
                            Text("Smaller items").foregroundStyle(.secondary)
                            Spacer()
                            Text(Bytes.string(focus.otherSize)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    if let hidden = model.spaceLens.hiddenBytes, hidden > 0, focus === model.spaceLens.root {
                        HStack {
                            Image(systemName: "lock").frame(width: 24).foregroundStyle(.secondary)
                            Text("macOS volumes and unreadable folders").foregroundStyle(.secondary)
                            Spacer()
                            Text(Bytes.string(hidden)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .help("In use on the disk but not in this map: swap, recovery and startup volumes, snapshots, and folders macOS doesn't let Tidy read.")
                    }
                }
                .padding(.horizontal, 6)
            }
            .id(revision)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func row(_ node: FileNode, color: Color) -> some View {
        HStack(spacing: 10) {
            FileIcon(url: node.url, size: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Bytes.string(node.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                GeometryReader { proxy in
                    Capsule().fill(color.gradient)
                        .frame(width: max(3, proxy.size.width * Double(node.size) / Double(max(1, focus.size))))
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(hovered === node ? Color.primary.opacity(0.07) : .clear, in: .rect(cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? node : (hovered === node ? nil : hovered) }
        .onTapGesture { model.spaceLens.open(node) }
        .contextMenu {
            Button("Show in Finder") { revealInFinder(node.url) }
            Button("Move to Trash", role: .destructive) { model.spaceLens.moveToTrash(node, model.locations) }
        }
    }
}
