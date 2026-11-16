import SwiftUI

enum Studio {
    static let background = Color(red: 0.025, green: 0.040, blue: 0.047)
    static let panel = Color(red: 0.065, green: 0.085, blue: 0.095)
    static let raised = Color(red: 0.13, green: 0.15, blue: 0.17)
    static let accent = ReferenceStyle.green
    static let muted = Color(red: 0.61, green: 0.66, blue: 0.68)
}

/// Shared visual language for camera parameters, LUTs and the local library.
struct StudioPageHeader: View {
    let title: String
    let subtitle: String
    let icon: String
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium)).foregroundColor(Studio.accent)
                .frame(width: 30, height: 30)
                .background(Studio.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 10)).foregroundColor(Studio.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button { if let onDone { onDone() } else { dismiss() } } label: {
                HStack(spacing: 4) {
                    Text("完成")
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                }
            }.buttonStyle(StudioCompactButtonStyle())
                .accessibilityLabel("完成并关闭")
                .accessibilityIdentifier("panel.close")
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(Studio.panel.opacity(0.92))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 0.5).allowsHitTesting(false) }
    }
}

/// A smaller visible control with a full touch target, shared by all panels.
struct StudioCompactButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let tint: Color = configuration.role == .destructive ? .red : Studio.accent
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .foregroundColor(prominent ? Studio.background : tint)
            .padding(.horizontal, 12).frame(height: 30)
            .background(prominent ? tint : tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(prominent ? 0 : 0.18), lineWidth: 0.5).allowsHitTesting(false))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.35)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct StudioCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Studio.panel.opacity(0.78))
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(
                LinearGradient(colors: [.white.opacity(0.19), .white.opacity(0.035), .white.opacity(0.09)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

extension View {
    func studioCard() -> some View { modifier(StudioCardSurface()) }
    @ViewBuilder func studioForm() -> some View {
        if #available(iOS 16.0, *) { scrollContentBackground(.hidden).background(Studio.background) }
        else { background(Studio.background) }
    }
}

struct StudioSelectionSurface: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content.background(selected ? Studio.accent.opacity(0.12) : Studio.raised.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? Studio.accent : Color.white.opacity(0.08), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: selected ? Studio.accent.opacity(0.14) : .clear, radius: 8)
    }
}

struct StudioSectionTitle: View {
    let title: String
    let icon: String
    var body: some View {
        Label(title, systemImage: icon).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
    }
}

struct ToolButton: View {
    let icon: String
    let label: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundColor(active ? Studio.accent : .white.opacity(0.8))
                .background(active ? Studio.raised : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

struct SectionCaption: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(2).foregroundColor(Studio.muted)
    }
}

struct SheetHeader: View {
    let title: String
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer()
            Button("完成") {
                if let onDone { onDone() }
                else { dismiss() }
            }
            .buttonStyle(StudioCompactButtonStyle())
            .accessibilityLabel("完成并关闭")
        }.padding(.horizontal, 14).padding(.top, 4)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    final class Coordinator {
        let urls: [URL]
        init(items: [Any]) { urls = items.compactMap { $0 as? URL } }
        func cleanExports() { urls.forEach { PhotoLibrary.removeExportCopy(at: $0) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(items: items) }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { _, _, _, _ in coordinator.cleanExports() }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
    static func dismantleUIViewController(_ uiViewController: UIActivityViewController, coordinator: Coordinator) {
        coordinator.cleanExports()
    }
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct MessageBanner: View {
    @EnvironmentObject private var store: CameraStore
    var body: some View {
        if let message = store.message {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle").foregroundColor(Studio.accent)
                Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { store.message = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.tint(.white).accessibilityLabel("关闭提示")
            }.padding(.horizontal, 12).padding(.vertical, 4).background(Studio.raised).clipShape(RoundedRectangle(cornerRadius: 12)).padding(12)
        }
    }
}

/// In-place actions avoid nested menu/popover presentation during mode changes.
struct StudioActionPanel<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.28).contentShape(Rectangle()).onTapGesture(perform: close)
                    .accessibilityLabel("关闭更多操作")
                VStack(spacing: 0) {
                    StudioPageHeader(title: title, subtitle: "", icon: "ellipsis", onDone: close)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4, content: content)
                            .font(.system(size: 13)).buttonStyle(StudioCompactButtonStyle())
                            .padding(.horizontal, 14).padding(.bottom, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(width: min(320, proxy.size.width - 16), height: min(460, proxy.size.height - 16))
                    .background(Studio.background).clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 8).padding(8)
            }
        }
    }
}
