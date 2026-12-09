import SwiftUI
import TidyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    private static let openWindowRequest = Notification.Name("dev.tidy.Tidy.openWindow")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Registering the login agent starts it straight away, so a second copy can appear. Only one may run,
        // because each would run its own scheduled clean.
        if let identifier = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: { $0 != .current }) {
            if !model.isBackgroundLaunch {
                DistributedNotificationCenter.default().postNotificationName(Self.openWindowRequest, object: nil, deliverImmediately: true)
                other.activate()
            }
            exit(0)
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.openWindowRequest, object: nil, queue: .main) { [model] _ in
            MainActor.assumeIsolated { model.openMainWindow?() }
        }
        if model.locations.isRealHome, !model.autoScan, !UserDefaults.standard.bool(forKey: "loginItemSetUp"), LoginItem.set(true) {
            UserDefaults.standard.set(true, forKey: "loginItemSetUp")
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { model.openMainWindow?() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct TidyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }
    @AppStorage("look") private var look: Look = .system

    var body: some Scene {
        Window("Tidy", id: "main") {
            ContentView()
                .environment(model)
                .preferredColorScheme(look.colorScheme)
                .frame(minWidth: 940, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .defaultLaunchBehavior(model.isBackgroundLaunch ? .suppressed : .presented)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .preferredColorScheme(look.colorScheme)
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model

    @State private var columns: NavigationSplitViewVisibility = .detailOnly

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(selection: $model.selection)
                .navigationSplitViewColumnWidth(min: 210, ideal: 228, max: 260)
        } detail: {
            ZStack {
                ModuleBackground(palette: model.selection.palette)
                detail
                    .id(model.selection)
                    .transition(.opacity)
            }
            .animation(.smooth(duration: 0.25), value: model.selection)
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
        .onChange(of: model.selection, initial: true) {
            withAnimation(.smooth) { columns = model.selection == .dashboard ? .detailOnly : .all }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .dashboard: DashboardView()
        case .uninstaller: UninstallerView()
        case .startup: StartupItemsView()
        case .spaceLens: SpaceLensView()
        case .junk, .trash, .largeFiles, .duplicates, .developer:
            if let session = model.session(for: model.selection) {
                CleanupModuleView(module: model.selection, session: session)
            }
        }
    }
}

struct Sidebar: View {
    @Binding var selection: Module
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $selection) {
            ForEach(Module.Section.allCases, id: \.self) { section in
                Section(section.rawValue) {
                    ForEach(Module.allCases.filter { $0.section == section }) { module in
                        Label {
                            HStack {
                                Text(module.title)
                                Spacer()
                                if let bytes = foundBytes(module) {
                                    Text(Bytes.string(bytes))
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            ModuleIcon(module: module)
                        }
                        .tag(module)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { diskSummary }
    }

    private func foundBytes(_ module: Module) -> Int64? {
        guard module.section == .cleanup, let session = model.session(for: module), session.foundBytes > 0 else { return nil }
        return session.foundBytes
    }

    private var diskSummary: some View {
        let reading = model.health.reading
        let fraction = reading.diskTotal > 0 ? Double(reading.diskUsed) / Double(reading.diskTotal) : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Macintosh HD")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("\(Bytes.string(reading.diskFree)) free")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
                .tint(fraction > 0.9 ? .red : Module.spaceLens.palette.end)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .padding(10)
    }
}
