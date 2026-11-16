import SwiftUI

enum CameraWorkspace: String, CaseIterable {
    case photo = "拍照", video = "摄像", monitor = "监看"
}

private struct CameraWorkspaceActionKey: EnvironmentKey {
    static let defaultValue: ((CameraWorkspace) -> Void)? = nil
}

extension EnvironmentValues {
    var switchCameraWorkspace: ((CameraWorkspace) -> Void)? {
        get { self[CameraWorkspaceActionKey.self] }
        set { self[CameraWorkspaceActionKey.self] = newValue }
    }
}

struct CameraWorkspacePicker: View {
    var selection: CameraWorkspace?
    var identifierPrefix = "workspace"
    let select: (CameraWorkspace) -> Void
    let grading: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CameraWorkspace.allCases, id: \.self) { mode in
                workspaceButton(mode.rawValue, selected: selection == mode) { select(mode) }
            }
            workspaceButton("调色", selected: selection == nil, action: grading)
        }.padding(.horizontal, 3).background { Capsule().fill(Studio.panel.opacity(0.86)).frame(height: 36) }
    }

    private func workspaceButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .frame(width: 44, height: 30)
                .foregroundColor(selected ? .black : .white)
                .background(selected ? ReferenceStyle.green : .clear, in: Capsule())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("切换到\(title)模式")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("\(identifierPrefix).\(title)")
    }
}

/// Chrome measured from the supplied camera and grading references.
enum ReferenceStyle {
    static let green = Color(red: 0.72, green: 0.90, blue: 0.20)
    static let background = Color(red: 0.018, green: 0.034, blue: 0.035)
    static let track = Color.white.opacity(0.23)
}

struct ReferenceGlass: ViewModifier {
    var radius: CGFloat = 100
    var tint = Color(red: 0.035, green: 0.05, blue: 0.07).opacity(0.42)
    func body(content: Content) -> some View {
        content
            .background(tint)
            .background(.ultraThinMaterial)
            .overlay(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(LinearGradient(colors: [.white.opacity(0.29), .white.opacity(0.07), .white.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.7).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
    }
}

struct ReferenceNeon: ViewModifier {
    var radius: CGFloat = 100
    func body(content: Content) -> some View {
        content
            .background(LinearGradient(colors: [Color(red: 0.82, green: 1, blue: 0.32), ReferenceStyle.green], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(.white.opacity(0.22), lineWidth: 0.7).allowsHitTesting(false))
            .shadow(color: ReferenceStyle.green.opacity(0.3), radius: 10, y: 2)
    }
}

struct ReferenceCorners: Shape {
    var length: CGFloat = 28
    var radius: CGFloat = 7
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (x, y, dx, dy) in [(r.minX, r.minY, CGFloat(1), CGFloat(1)), (r.maxX, r.minY, -1, 1), (r.minX, r.maxY, 1, -1), (r.maxX, r.maxY, -1, -1)] {
            p.move(to: CGPoint(x: x + dx * length, y: y))
            p.addLine(to: CGPoint(x: x + dx * radius, y: y))
            p.addQuadCurve(to: CGPoint(x: x, y: y + dy * radius), control: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x, y: y + dy * length))
        }
        return p
    }
}

struct CameraLandingView: View {
    let workspace: CameraWorkspace
    let selectWorkspace: (CameraWorkspace) -> Void
    let connect: () -> Void
    let demo: () -> Void
    let grading: () -> Void
    let parameters: () -> Void
    let filters: () -> Void
    let gallery: () -> Void
    let settings: () -> Void
    let record: () -> Void
    let capture: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Image("StudioMountain").resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .overlay(Color.black.opacity(0.48)).allowsHitTesting(false)
                ReferenceCorners(length: 22, radius: 8).stroke(.white.opacity(0.25), lineWidth: 1)
                    .padding(.horizontal, 32).padding(.vertical, 64).allowsHitTesting(false)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button(action: connect) {
                            HStack(spacing: 6) {
                                Circle().fill(Studio.muted).frame(width: 5, height: 5)
                                Image(systemName: "camera").font(.system(size: 14))
                            }.padding(.horizontal, 12).frame(height: 30).modifier(ReferenceGlass(radius: 10))
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("打开相机连接")
                        Spacer(minLength: 0)
                        CameraWorkspacePicker(selection: workspace, select: selectWorkspace, grading: grading)
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            chromeButton("slider.horizontal.3", label: "曝光与镜头参数", action: parameters)
                            chromeButton("camera.filters", label: "LUT 与照片风格", action: filters)
                            chromeButton("photo.on.rectangle", label: "已保存照片与视频", action: gallery)
                            chromeButton("ellipsis", label: "设置", action: settings)
                            Rectangle().fill(.white.opacity(0.15)).frame(width: 0.5, height: 14)
                            chromeButton("record.circle", label: "录制监看视频", color: .red, action: record)
                            chromeButton("circle.inset.filled", label: "遥控拍照", action: capture)
                        }.padding(.horizontal, 2).background { RoundedRectangle(cornerRadius: 12).fill(Studio.panel.opacity(0.8)).frame(height: 36) }
                    }
                    Spacer(minLength: 12)
                    VStack(spacing: 10) {
                        Image(systemName: "viewfinder").font(.system(size: 30, weight: .ultraLight))
                            .foregroundColor(Studio.accent).padding(.bottom, 2)
                        Text("让画面占据整个视野").font(.system(size: 24, weight: .medium))
                        Text("连接 A7C II，开启实时监看与遥控拍摄")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.65))
                        HStack(spacing: 12) {
                            Button(action: connect) { Label("连接相机", systemImage: "link") }
                                .buttonStyle(StudioCompactButtonStyle(prominent: true))
                            Button(action: demo) { Label("体验演示", systemImage: "play") }
                                .buttonStyle(StudioCompactButtonStyle())
                        }.padding(.top, 4)
                    }
                    Spacer(minLength: 12)
                    HStack {
                        Label("未连接相机", systemImage: "link").foregroundColor(Studio.muted)
                        Spacer()
                        Text("连接相机，开始创作。").foregroundColor(.white.opacity(0.55))
                    }.font(.system(size: 10)).frame(height: 24)
                }.padding(.horizontal, 14).padding(.vertical, 4)
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }.background(Color.black).statusBar(hidden: true)
    }

    private func chromeButton(_ symbol: String, label: String, color: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .regular))
                .foregroundColor(color.opacity(0.85)).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct TransparencyGrid: View {
    var body: some View {
        Canvas { context,size in
            let step: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero,size: size)),with: .color(.white.opacity(0.12)))
            for y in 0...Int(size.height/step) { for x in 0...Int(size.width/step) where (x+y)%2 == 0 {
                context.fill(Path(CGRect(x: CGFloat(x)*step,y: CGFloat(y)*step,width: step,height: step)),with: .color(.white.opacity(0.16)))
            } }
        }.allowsHitTesting(false)
    }
}

