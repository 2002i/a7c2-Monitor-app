import SwiftUI

enum Studio {
    static let background = Color(red: 0.055, green: 0.065, blue: 0.065)
    static let panel = Color(red: 0.09, green: 0.105, blue: 0.105)
    static let raised = Color(red: 0.14, green: 0.16, blue: 0.16)
    static let accent = Color(red: 0.79, green: 0.93, blue: 0.45)
    static let muted = Color(red: 0.65, green: 0.70, blue: 0.69)
}

/// Shared visual language for camera parameters, LUTs and the local library.
struct StudioPageHeader: View {
    let title: String
    let subtitle: String
    let icon: String
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium)).foregroundColor(Studio.accent)
                .frame(width: 44, height: 44).background(Studio.accent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 20, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(subtitle).font(.system(size: 12)).foregroundColor(Studio.muted).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button { if let onDone { onDone() } else { dismiss() } } label: {
                Text("完成").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Studio.background).padding(.horizontal, 18).frame(minHeight: 44)
                    .background(Studio.accent).clipShape(Capsule())
            }.buttonStyle(.plain).accessibilityLabel("完成并关闭")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Studio.background)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }
}

struct StudioCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Studio.panel)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

extension View {
    func studioCard() -> some View { modifier(StudioCardSurface()) }
}

struct StudioSelectionSurface: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content.background(selected ? Studio.accent.opacity(0.12) : Studio.raised.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? Studio.accent : Color.white.opacity(0.08), lineWidth: 1))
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
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .frame(minWidth: 44, minHeight: 44)
                .foregroundColor(active ? Studio.accent : .white.opacity(0.8))
                .background(active ? Studio.raised : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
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
            Text(title).font(.title3.bold())
            Spacer()
            Button("完成") {
                if let onDone { onDone() }
                else { dismiss() }
            }
            .tint(Studio.accent)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("完成并关闭")
        }.padding(.horizontal, 24).padding(.top, 12)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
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
            }.padding(12).background(Studio.raised).clipShape(RoundedRectangle(cornerRadius: 12)).padding(16)
        }
    }
}
