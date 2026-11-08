import SwiftUI

// Shared, restrained surfaces for controls placed over the camera preview.
struct LUTAcrylicBackground: View {
    var body: some View { Studio.background.ignoresSafeArea() }
}

struct LUTAcrylicSurface: ViewModifier {
    var radius: CGFloat = 16
    var glow: Bool = false
    var tint: Color = Studio.accent

    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Studio.panel.opacity(0.78), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(glow ? tint.opacity(0.4) : Color.white.opacity(0.14), lineWidth: 1))
    }
}

struct LUTNeonButtonSurface: ViewModifier {
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content.background(Studio.accent, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct LUTSelectedSurface: ViewModifier {
    var selected: Bool
    func body(content: Content) -> some View {
        content.modifier(StudioSelectionSurface(selected: selected))
    }
}

// MARK: - Preview Frame Guides

struct LUTPreviewFrameGuides: Shape {

    func path(in rect: CGRect) -> Path {

        var path = Path()

        let inset: CGFloat = 10
        let length: CGFloat = 30

        // Top left
        path.move(to: CGPoint(x: inset, y: inset + length))
        path.addLine(to: CGPoint(x: inset, y: inset))
        path.addLine(to: CGPoint(x: inset + length, y: inset))

        // Top right
        path.move(
            to: CGPoint(x: rect.maxX - inset - length, y: inset)
        )
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: inset))
        path.addLine(
            to: CGPoint(x: rect.maxX - inset, y: inset + length)
        )

        // Bottom left
        path.move(
            to: CGPoint(x: inset, y: rect.maxY - inset - length)
        )
        path.addLine(to: CGPoint(x: inset, y: rect.maxY - inset))
        path.addLine(
            to: CGPoint(x: inset + length, y: rect.maxY - inset)
        )

        // Bottom right
        path.move(
            to: CGPoint(
                x: rect.maxX - inset - length,
                y: rect.maxY - inset
            )
        )
        path.addLine(
            to: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset)
        )
        path.addLine(
            to: CGPoint(
                x: rect.maxX - inset,
                y: rect.maxY - inset - length
            )
        )

        return path
    }
}
