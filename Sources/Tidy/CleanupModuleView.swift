import SwiftUI
import TidyCore

struct CleanupModuleView: View {
    let module: Module
    @Bindable var session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            switch session.phase {
            case .idle:
                IdleHero(module: module, session: session)
                    .transition(.opacity)
            case .scanning:
                ScanningHero(module: module, session: session)
                    .transition(.opacity)
            case .review(let groups) where groups.isEmpty:
                EmptyResult(module: module, session: session)
                    .transition(.opacity)
            case .review(let groups):
                ReviewList(module: module, session: session, groups: groups)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            case .cleaning:
                CleaningHero(module: module, session: session)
                    .transition(.opacity)
            case .done(let report):
                DoneHero(module: module, session: session, report: report)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if model.autoScan, case .idle = session.phase { session.scan(model.locations) }
        }
        .onChange(of: session.isReviewing) {
            if model.autoClean, session.isReviewing, !session.selection.isEmpty { session.clean(model.locations) }
        }
    }
}

private struct HeroText: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text(detail)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
    }
}

private struct IdleHero: View {
    let module: Module
    let session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 28) {
            ScanRing(palette: module.palette, mode: .resting) {
                Image(systemName: module.symbol)
                    .font(.system(size: 64, weight: .medium))
                    .foregroundStyle(module.palette.gradient)
            }
            HeroText(title: module.title, detail: module.blurb)
            Button(session.kind.scanLabel) { session.scan(model.locations) }
                .buttonStyle(.glassProminent)
                .tint(module.palette.end)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
        }
        .padding(40)
    }
}

private struct ScanningHero: View {
    let module: Module
    let session: CleanupSession

    var body: some View {
        VStack(spacing: 28) {
            ScanRing(palette: module.palette, mode: .working) {
                VStack(spacing: 4) {
                    BigBytes(bytes: session.progress.bytesFound, size: 44)
                    Text("found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 8) {
                Text("Scanning…")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                Text(session.progress.currentPath.isEmpty ? " " : session.progress.currentPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 460)
            }
            Button("Stop") { session.cancel() }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
        .padding(40)
    }
}

private struct CleaningHero: View {
    let module: Module
    let session: CleanupSession

    var body: some View {
        VStack(spacing: 28) {
            ScanRing(palette: module.palette, mode: .working) {
                Image(systemName: "sparkles")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(module.palette.gradient)
                    .symbolEffect(.pulse)
            }
            VStack(spacing: 8) {
                Text("Cleaning…")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                Text(session.cleaningDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

private struct EmptyResult: View {
    let module: Module
    let session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 28) {
            ScanRing(palette: module.palette, mode: .filled(1)) {
                Image(systemName: "checkmark")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(module.palette.gradient)
            }
            if model.hasFullDiskAccess {
                HeroText(title: "All clear", detail: session.kind.emptyMessage)
            } else {
                HeroText(title: "Nothing found yet", detail: "macOS hides some folders, such as the Trash, until Tidy has Full Disk Access.")
            }
            Button("Scan again") { session.scan(model.locations) }
                .buttonStyle(.glass)
                .controlSize(.large)
            FullDiskAccessBanner()
                .frame(maxWidth: 560)
        }
    }
}

private struct DoneHero: View {
    let module: Module
    let session: CleanupSession
    let report: DisposalReport
    @Environment(AppModel.self) private var model
    @State private var showFailures = false

    var body: some View {
        VStack(spacing: 28) {
            ScanRing(palette: module.palette, mode: .filled(1)) {
                VStack(spacing: 4) {
                    BigBytes(bytes: report.freedBytes + report.trashedBytes, size: 48)
                    Text(session.kind.doneLabel.lowercased())
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HeroText(
                title: "\(session.kind.doneLabel) \(report.removed.count) \(report.removed.count == 1 ? "item" : "items")",
                detail: [
                    report.trashedBytes > 0 ? "Empty the Trash to free the space." : "That space is free now.",
                    report.failures.isEmpty ? nil : "\(report.failures.count) couldn't be removed. Their details are below.",
                ].compactMap { $0 }.joined(separator: " ")
            )
            if !report.failures.isEmpty {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(report.failures.prefix(6)) { failure in
                            HStack(alignment: .top, spacing: 10) {
                                FileIcon(url: failure.url, size: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(failure.url.lastPathComponent).font(.callout.weight(.medium))
                                    Text(failure.reason).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Show", systemImage: "magnifyingglass") { revealInFinder(failure.url) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .frame(maxWidth: 520)
            }
            Button("Scan again") { session.scan(model.locations) }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
        .padding(40)
    }
}

struct ReviewList: View {
    let module: Module
    @Bindable var session: CleanupSession
    let groups: [CleanupGroup]
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<String> = []
    @State private var onlyOld = false

    private var visibleGroups: [CleanupGroup] {
        guard onlyOld else { return groups }
        let cutoff = Calendar.current.date(byAdding: .year, value: -1, to: .now)!
        return groups.compactMap { group in
            let old = group.items.filter { ($0.date ?? .distantPast) < cutoff }
            return old.isEmpty ? nil : CleanupGroup(id: group.id, title: group.title, summary: group.summary, symbol: group.symbol, disposal: group.disposal, items: old)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                FullDiskAccessBanner()
                if module == .largeFiles {
                    Toggle("Only files not opened in the last year", isOn: $onlyOld)
                        .toggleStyle(.switch)
                        .onChange(of: onlyOld) {
                            session.selection.formIntersection(visibleGroups.flatMap(\.items).map(\.url))
                        }
                }
                LazyVStack(spacing: 12) {
                    ForEach(visibleGroups) { group in
                        GroupCard(group: group, palette: module.palette, session: session, isExpanded: expandedBinding(group.id), showsDates: module != .duplicates)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 110)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .overlay(alignment: .bottom) { actionBar }
    }

    private var header: some View {
        HStack(spacing: 24) {
            ScanRing(palette: module.palette, mode: .filled(session.foundBytes > 0 ? Double(session.selectedBytes) / Double(session.foundBytes) : 0), diameter: 104) {
                Image(systemName: module.symbol)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(module.palette.gradient)
            }
            .animation(.smooth, value: session.selectedBytes)
            VStack(alignment: .leading, spacing: 6) {
                Text(module == .dashboard ? "Smart Scan" : module.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                BigBytes(bytes: session.foundBytes, size: 48)
                Text(summaryLine)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var summaryLine: String {
        let count = groups.reduce(0) { $0 + $1.items.count }
        return module == .duplicates
            ? "\(groups.count) sets of identical files. Tidy keeps the oldest copy of each."
            : "\(count) items in \(groups.count) \(groups.count == 1 ? "group" : "groups")"
    }

    private var actionBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(session.selectedBytes == 0 ? "Nothing" : Bytes.string(session.selectedBytes))
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .animation(.smooth, value: session.selectedBytes)
            Button(session.kind.actionLabel) { session.clean(model.locations) }
                .keyboardShortcut(.return, modifiers: .command)
                .help("\(session.kind.actionLabel) (Command-Return)")
                .buttonStyle(.glassProminent)
                .tint(module.palette.end)
                .controlSize(.large)
                .disabled(session.selection.isEmpty)
            Button("Rescan", systemImage: "arrow.clockwise") { session.scan(model.locations) }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .controlSize(.large)
        }
        .padding(.leading, 22)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, 22)
    }

    private func expandedBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } }
        )
    }
}

private struct GroupCard: View {
    let group: CleanupGroup
    let palette: Palette
    @Bindable var session: CleanupSession
    @Binding var isExpanded: Bool
    let showsDates: Bool

    private var markState: SelectionMark.State {
        let selected = group.items.filter { session.selection.contains($0.url) }.count
        return selected == 0 ? .none : selected == group.items.count ? .all : .some
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { session.toggle(group) } label: { SelectionMark(state: markState, palette: palette) }
                    .buttonStyle(.plain)
                Image(systemName: group.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(palette.gradient)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(group.summary.isEmpty ? "\(group.items.count) items" : group.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(Bytes.string(group.size))
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.smooth(duration: 0.3)) { isExpanded.toggle() } }

            if isExpanded {
                Divider().padding(.horizontal, 18)
                LazyVStack(spacing: 0) {
                    ForEach(group.items.prefix(500)) { item in
                        ItemRow(item: item, palette: palette, isSelected: session.selection.contains(item.url), showsDate: showsDates) {
                            if session.selection.contains(item.url) { session.selection.remove(item.url) } else { session.selection.insert(item.url) }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

private struct ItemRow: View {
    let item: CleanupItem
    let palette: Palette
    let isSelected: Bool
    let showsDate: Bool
    let toggle: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) { SelectionMark(state: isSelected ? .all : .none, palette: palette) }
                .buttonStyle(.plain)
            FileIcon(url: item.url, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = item.note {
                    Text([note, item.date.map { "last used \($0.relativeDescription)" }].compactMap { $0 }.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if showsDate, let date = item.date {
                    Text("Last used \(date.relativeDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !showsDate, let date = item.date {
                    Text("Created \(date.relativeDescription)\(item.isRecommended ? "" : ". Kept as the original")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Show in Finder", systemImage: "magnifyingglass") { revealInFinder(item.url) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .opacity(isHovering ? 1 : 0)
            Text(Bytes.string(item.size))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(isHovering ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: toggle)
    }
}
