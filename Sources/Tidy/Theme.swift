import SwiftUI

enum Look: String, CaseIterable, Identifiable {
    /// Always dark: a deep indigo window lit by the current module's colour.
    case midnight
    /// Follows the system light or dark setting, with a softer glow.
    case system

    var id: String { rawValue }
    var title: String { self == .midnight ? "Midnight" : "System" }
    var colorScheme: ColorScheme? { self == .midnight ? .dark : nil }
}

struct Palette {
    let start: Color
    let end: Color

    var gradient: LinearGradient { LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing) }
    var angular: AngularGradient { AngularGradient(colors: [start, end, start], center: .center) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let midnight = Color(hex: 0x14163A)
    static let midnightDeep = Color(hex: 0x0C0D26)
}

/// The window background behind every module: a base colour with the module's glow in the top corner.
struct ModuleBackground: View {
    let palette: Palette
    @AppStorage("look") private var look: Look = .system
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if look == .midnight {
                LinearGradient(colors: [.midnight, .midnightDeep], startPoint: .top, endPoint: .bottom)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
            GeometryReader { proxy in
                let size = max(proxy.size.width, proxy.size.height)
                ZStack {
                    Circle().fill(palette.start).frame(width: size * 0.7).offset(x: -size * 0.18, y: -size * 0.38)
                    Circle().fill(palette.end).frame(width: size * 0.55).offset(x: size * 0.42, y: -size * 0.32)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .blur(radius: 120)
                .opacity(glowOpacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: palette.start)
    }

    private var glowOpacity: Double {
        switch (look, colorScheme) {
        case (.midnight, _): 0.55
        case (.system, .dark): 0.35
        default: 0.22
        }
    }
}

enum Bytes {
    static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Splits "12.4 GB" into its number and unit so the number can be set large.
    static func parts(_ bytes: Int64) -> (value: String, unit: String) {
        let text = string(bytes)
        guard let space = text.lastIndex(of: " ") ?? text.lastIndex(of: "\u{00A0}") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }
}

struct BigBytes: View {
    let bytes: Int64
    var size: CGFloat = 56

    var body: some View {
        let parts = Bytes.parts(bytes)
        HStack(alignment: .firstTextBaseline, spacing: size * 0.08) {
            Text(parts.value)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .contentTransition(.numericText())
            Text(parts.unit)
                .font(.system(size: size * 0.36, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }
}

/// A rounded square with the module's gradient, like the icons in System Settings.
struct ModuleIcon: View {
    let module: Module
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(module.palette.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: module.symbol)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: module.palette.end.opacity(0.35), radius: size * 0.12, y: size * 0.05)
    }
}
