import SwiftUI

struct AssistToolsView: View {
    @EnvironmentObject private var store: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var showingGallery = false
    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "监看工具", subtitle: "示波器、对焦与曝光辅助", icon: "waveform.path")
            Form {
                Section(header: Text("曝光与对焦辅助"), footer: Text("分析手机收到的预览图像，数值会受相机图像处理和 LUT 影响。峰值显示的是图像边缘，不代表相机已合焦。")) {
                    Toggle("亮度直方图", isOn: $store.monitorOptions.histogram)
                    Toggle("亮度波形", isOn: $store.monitorOptions.waveform)
                    Toggle("矢量示波图", isOn: $store.monitorOptions.vectorscope)
                    Toggle("斑马纹", isOn: $store.monitorOptions.zebra)
                    HStack { Text("斑马阈值"); Slider(value: $store.monitorOptions.zebraThreshold, in: 0.5...1); Text("\(Int(store.monitorOptions.zebraThreshold * 100))%").monospacedDigit() }
                    Toggle("假色", isOn: $store.monitorOptions.falseColor)
                    Toggle("边缘峰值", isOn: $store.monitorOptions.peaking)
                    HStack { Text("峰值阈值"); Slider(value: $store.monitorOptions.peakingThreshold, in: 0.04...0.5) }
                }
                Section(header: Text("构图与显示")) {
                    Picker("画幅参考线", selection: $store.monitorOptions.guide) {
                        Text("关闭").tag(0.0); Text("16:9").tag(16.0/9.0); Text("2.35:1").tag(2.35); Text("1:1").tag(1.0)
                    }
                    Picker("变形宽银幕还原", selection: $store.monitorOptions.desqueeze) { ForEach([1.0, 1.33, 1.5, 1.8, 2.0], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) } }
                    Picker("预览放大", selection: $store.monitorOptions.zoom) { ForEach([1.0, 2.0, 4.0], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) } }
                    Toggle("水平镜像", isOn: $store.monitorOptions.mirror)
                    Toggle("垂直翻转", isOn: $store.monitorOptions.flip)
                }
                Section(header: Text("拍摄")) {
                    Toggle("监看视频使用 LUT 直出", isOn: $store.bakeLUTIntoVideos)
                        .disabled(store.startingPreview || store.recordingPreview || store.finishingPreview)
                    Button {
                        Task {
                            if store.recordingPreview || store.startingPreview { await store.stopPreviewRecording() }
                            else { await store.startPreviewRecording() }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if store.startingPreview || store.finishingPreview { ProgressView() }
                            else { Image(systemName: store.recordingPreview ? "stop.circle.fill" : "record.circle") }
                            Text(store.startingPreview ? "取消开始录制" : (store.finishingPreview ? "正在保存视频…" : (store.recordingPreview ? "停止并保存监看视频" : "录制手机监看（无声）")))
                        }.frame(minHeight: 44)
                    }
                    .tint(store.recordingPreview ? .red : Studio.accent)
                    .disabled(store.finishingPreview || (!store.recordingPreview && !store.startingPreview && store.frame == nil))
                    Text("开启直出并启用 LUT 后，按开录时的滤镜与强度录制。视频最长边不超过 1280，无声，不含辅助叠加；这是手机监看录制，与相机内部录像独立。").font(.footnote).foregroundColor(Studio.muted)
                    Toggle("录制结束后自动保存系统相册", isOn: $store.autoSave)
                    Text(store.notice).font(.footnote).foregroundColor(Studio.accent)
                    Button { showingGallery = true } label: {
                        Label("查看已保存照片与视频", systemImage: "photo.on.rectangle").frame(minHeight: 44)
                    }.disabled(store.startingPreview || store.recordingPreview || store.finishingPreview)
                    Picker("快门倒计时", selection: $store.shutterDelay) { Text("关闭").tag(0); Text("2 秒").tag(2); Text("5 秒").tag(5); Text("10 秒").tag(10) }
                    Button("锁定触控并返回监看") {
                        store.monitorOptions.locked = true
                        dismiss()
                    }.tint(Studio.accent).frame(minHeight: 44)
                        .accessibilityIdentifier("monitor.lock")
                }
            }.studioForm().font(.system(size: 13)).tint(Studio.accent)
        }.background(Studio.background).onChange(of: store.monitorOptions) { _ in store.updatePreview() }
            .sheet(isPresented: $showingGallery) { GalleryView(library: store.library).environmentObject(store) }
    }
}

struct ScopesOverlay: View {
    let analysis: MonitorAnalysis
    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !analysis.histogram.isEmpty {
                HistogramShape(values: analysis.histogram).fill(Studio.accent.opacity(0.85)).frame(width: 105, height: 44).padding(6).background(.black.opacity(0.65)).cornerRadius(5)
            }
            if let wave = analysis.waveform { Image(uiImage: wave).resizable().frame(width: 110, height: 55).background(.black.opacity(0.7)).cornerRadius(5) }
            if let vector = analysis.vectorscope {
                Image(uiImage: vector).resizable().frame(width: 55, height: 55).background(.black.opacity(0.7))
                    .overlay(Circle().stroke(.white.opacity(0.25))).cornerRadius(5)
            }
        }.allowsHitTesting(false)
    }
}
struct HistogramShape: Shape {
    let values: [Double]
    func path(in rect: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: 0, y: rect.height))
        for (i, value) in values.enumerated() { p.addLine(to: CGPoint(x: Double(i) / Double(max(1, values.count - 1)) * rect.width, y: rect.height * (1 - value))) }
        p.addLine(to: CGPoint(x: rect.width, y: rect.height)); p.closeSubpath(); return p
    }
}
