import SwiftUI

struct RemoteParametersView: View {
    @EnvironmentObject private var store: CameraStore
    var onDone: (() -> Void)? = nil
    @State private var selecting: RemoteProperty?
    private var lens: LensParameters { LensParameters(properties: store.remoteProperties) }
    private var otherProperties: [RemoteProperty] {
        let priority = [0x500e, 0x10001, 0xd0df, 0xd20d, 0xd21e, 0x500f, 0x5010, 0x5005, 0xd20f, 0x5013]
        let rest = store.remoteProperties.filter { !lens.propertyCodes.contains($0.code) }
        return priority.compactMap { code in rest.first { $0.code == code } } + rest.filter { !priority.contains($0.code) }
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "相机参数", subtitle: "镜头、曝光与照片传输", icon: "slider.horizontal.3", onDone: onDone)
            GeometryReader { geometry in
                ScrollView {
                    if geometry.size.width > 650 {
                        HStack(alignment: .top, spacing: 12) {
                            lensPanel.frame(width: max(280, geometry.size.width * 0.40))
                            cameraPanel.frame(maxWidth: .infinity)
                        }.padding(16)
                    } else {
                        VStack(spacing: 16) { lensPanel; cameraPanel }.padding(16)
                    }
                }
            }
        }.background(Studio.background).tint(Studio.accent)
            .sheet(item: $selecting) { property in
                parameterChoices(code: property.code)
            }
            .alert("操作提示", isPresented: Binding(get: { store.message != nil && selecting == nil }, set: { if !$0 { store.message = nil } })) {
                Button("知道了", role: .cancel) { store.message = nil }
            } message: { Text(store.message ?? "") }
    }

    private var lensPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "camera.aperture").font(.title2).foregroundColor(Studio.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("镜头与对焦").font(.headline)
                    Text("参数随当前镜头和焦段更新").font(.caption).foregroundColor(Studio.muted)
                }
            }
            HStack(spacing: 12) {
                lensMetric("当前光圈", value: lens.aperture.map { $0.label($0.current) } ?? "—")
                lensMetric("当前焦距", value: lens.focalLength.map { $0.label($0.current) } ?? "未报告")
            }
            if let aperture = lens.aperture {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("调节光圈").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(lens.apertureRange ?? "当前只读").font(.caption).foregroundColor(Studio.muted)
                    }
                    if !lens.apertureChoices.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 7)], spacing: 7) {
                            ForEach(lens.apertureChoices, id: \.self) { value in
                                Button { Task { await store.setRemoteProperty(aperture, value: value) } } label: {
                                    Text(aperture.label(value)).font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .foregroundColor(value == aperture.current ? Studio.accent : .white)
                                        .modifier(StudioSelectionSurface(selected: value == aperture.current))
                                }.buttonStyle(.plain).disabled(store.busy)
                                    .accessibilityLabel("光圈 \(aperture.label(value))")
                                    .accessibilityAddTraits(value == aperture.current ? [.isSelected] : [])
                            }
                        }
                    } else {
                        Text("当前机身模式未开放光圈调节。可切换到 A 或 M 模式后检查。").font(.caption).foregroundColor(Studio.muted)
                    }
                }
            } else {
                Text(store.isConnected ? "机身尚未返回光圈参数。" : "连接相机后，读取当前光圈与可调档位。").font(.footnote).foregroundColor(Studio.muted)
            }
            ForEach(lens.focus) { property in parameterRow(property) }
            Divider().overlay(Studio.raised)
            VStack(alignment: .leading, spacing: 6) {
                Text("腾龙 25–200mm F2.8–5.6").font(.subheadline.weight(.medium))
                Text("你的镜头配置参考；并非自动识别结果。光圈选项以机身当前允许值为准，变焦后自动刷新。焦距由镜头变焦环调整。").font(.caption).foregroundColor(Studio.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).studioCard()
    }

    private func lensMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundColor(Studio.muted)
            Text(value).font(.system(size: 24, weight: .medium, design: .rounded)).minimumScaleFactor(0.65).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Studio.raised.opacity(0.65)).clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var cameraPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                StudioSectionTitle(title: "曝光与机身", icon: "camera")
                if otherProperties.isEmpty {
                    Text("连接相机后显示机身返回的可用参数。").font(.footnote).foregroundColor(Studio.muted)
                }
                ForEach(otherProperties) { property in parameterRow(property) }
                Text("可调选项来自机身；修改后读取并核对结果。").font(.caption).foregroundColor(Studio.muted)
            }.padding(12).studioCard()
            if store.supportsOriginalSync {
                VStack(alignment: .leading, spacing: 12) {
                    StudioSectionTitle(title: "拍摄与传输", icon: "arrow.down.to.line")
                    Toggle("自动接收机身照片", isOn: $store.autoSyncCameraPhotos).font(.footnote)
                    Text(store.cameraSyncStatus).font(.caption).foregroundColor(Studio.muted)
                    Button("开启机身照片传输") { Task { await store.enableCameraPhotoTransfer() } }.disabled(store.busy)
                    HStack(spacing: 8) {
                        if store.busy { ProgressView().tint(Studio.accent) }
                        Text(store.notice).font(.footnote).foregroundColor(Studio.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Button { Task { await store.syncPending() } } label: {
                        Label("同步一张待传照片", systemImage: "arrow.down.to.line")
                    }.buttonStyle(StudioCompactButtonStyle()).disabled(store.busy)
                    if store.sessionInfo?.movie == true {
                        Button("切换相机录像") { Task { await store.toggleMovie() } }.frame(minHeight: 44).disabled(store.busy)
                    }
                    Text("选择“相机与手机”与“原尺寸”传输，保留存储卡副本。拍摄 RAW＋JPEG 时，将传输文件格式设为「RAW 与 JPEG」，自动接收会继续同步第二份原片。").font(.caption).foregroundColor(Studio.muted)
                }.padding(12).studioCard()
            }
        }
    }

    private func parameterRow(_ property: RemoteProperty) -> some View {
        HStack(spacing: 12) {
            Text(property.localizedName).font(.subheadline)
            Spacer(minLength: 4)
            if property.writable && !property.values.isEmpty {
                Button { selecting = property } label: {
                    HStack(spacing: 6) {
                        Text(property.label(property.current)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    }.font(.subheadline.weight(.medium)).foregroundColor(Studio.accent).frame(minHeight: 44)
                }.buttonStyle(.plain).disabled(store.busy)
                    .accessibilityLabel("\(property.localizedName)，当前\(property.label(property.current))，选择参数")
            } else {
                Text(property.label(property.current)).font(.subheadline).foregroundColor(Studio.muted).frame(minHeight: 44)
            }
        }.padding(.horizontal, 10).background(Studio.raised.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func parameterChoices(code: Int) -> some View {
        let property = store.remoteProperties.first { $0.code == code }
        return VStack(spacing: 0) {
            StudioPageHeader(title: property?.localizedName ?? "相机参数", subtitle: "选中后应用到相机，完成回读后更新", icon: "slider.horizontal.3", onDone: { selecting = nil })
            ScrollView {
                if let property {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("当前 · \(property.label(property.current))").foregroundColor(Studio.accent)
                            Spacer()
                            if store.busy { ProgressView() }
                        }.font(.subheadline.weight(.semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                            ForEach(Array(Set(property.values)).sorted(), id: \.self) { value in
                                Button { Task { await store.setRemoteProperty(property, value: value) } } label: {
                                    HStack(spacing: 6) {
                                        Text(property.label(value)).font(.system(size: 14, weight: .medium))
                                        if value == property.current { Image(systemName: "checkmark").font(.caption) }
                                    }.frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 8)
                                        .foregroundColor(value == property.current ? Studio.accent : .white)
                                        .modifier(StudioSelectionSurface(selected: value == property.current))
                                }.buttonStyle(.plain).disabled(store.busy || !property.writable)
                                    .accessibilityAddTraits(value == property.current ? [.isSelected] : [])
                            }
                        }
                        if let message = store.message {
                            Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundColor(Studio.accent)
                        }
                    }.padding(12).studioCard().padding(16)
                } else {
                    Text("相机已断开，重新连接后可继续调整。").foregroundColor(Studio.muted).padding(16)
                }
            }
        }.background(Studio.background).preferredColorScheme(.dark).tint(Studio.accent)
    }
}
