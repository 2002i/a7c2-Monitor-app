import SwiftUI

import ImageIO

import AVKit



struct GalleryView: View {

    @EnvironmentObject private var store: CameraStore

    @Environment(\.dismiss) private var dismiss

    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject var library: PhotoLibrary

    @State private var sharing: ShareItem?

    @State private var error: String?

    @State private var showCameraFiles = false

    @State private var playing: ShareItem?

    @State private var viewing: ShareItem?

    @State private var isSelecting = false

    @State private var selectedIDs: Set<UUID> = []

    @State private var pendingDeletion: Set<UUID> = []

    @State private var isSaving = false

    @State private var operationStatus = ""



    private var allIDs: Set<UUID> { Set(library.photos.map(\.id)) }

    private var allSelected: Bool { !allIDs.isEmpty && selectedIDs == allIDs }

    private var selectedUnsavedIDs: Set<UUID> {

        Set(library.photos.filter { selectedIDs.contains($0.id) && library.requiresSave($0) }.map(\.id))

    }

    private var selectionIsBusy: Bool { !selectedIDs.isDisjoint(with: library.busyIDs) }



    private struct GalleryMiniSelectStyle: ButtonStyle {



        func makeBody(configuration: Configuration) -> some View {

            configuration.label

                .font(.system(size: 11, weight: .medium))

                .foregroundColor(Studio.accent)

                .padding(.horizontal, 10)

                .frame(height: 28)

                .background(

                    Studio.accent.opacity(0.10),

                    in: Capsule()

                )

                .overlay {

                    Capsule()

                        .stroke(

                            Studio.accent.opacity(0.30),

                            lineWidth: 0.7

                        )

                }

                .opacity(configuration.isPressed ? 0.65 : 1)

                .frame(minHeight: 44)

                .contentShape(Rectangle())

        }

    }



    var body: some View {

        VStack(spacing: 0) {

            StudioPageHeader(title: "照片图库", subtitle: "\(library.photos.count) 项 · 本机保存", icon: "photo.on.rectangle", onDone: { dismiss() })

            selectionToolbar

            ScrollView {

                VStack(spacing: 16) {

                    saveSettings

                    if store.isConnected { cameraTransfer }

                    if library.photos.isEmpty { emptyState }

                    else {

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14)], spacing: 14) {

                            ForEach(library.photos) { photo in photoCard(photo) }

                        }

                    }

                }.padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 20)

            }

            if isSelecting { selectionActions }

        }

        .background(Studio.background)

        .tint(Studio.accent)

        .preferredColorScheme(.dark)

        .onAppear { library.refreshAuthorizationState() }

        .onChange(of: scenePhase) { if $0 == .active { library.refreshAuthorizationState() } }

        .onChange(of: library.photos.map(\.id)) { _ in

            selectedIDs.formIntersection(allIDs)

            pendingDeletion.formIntersection(allIDs)

            if allIDs.isEmpty { isSelecting = false }

        }

        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }

        .sheet(isPresented: $showCameraFiles) { CameraContentsView().environmentObject(store) }

        .sheet(item: $playing) { VideoReviewView(url: $0.url) }

        .sheet(item: $viewing) { StillPhotoReviewView(url: $0.url) }

        .confirmationDialog("删除 \(pendingDeletion.count) 项本地文件？", isPresented: Binding(

            get: { !pendingDeletion.isEmpty },

            set: { if !$0 { pendingDeletion = [] } }

        ), titleVisibility: .visible) {

            Button("删除本地文件", role: .destructive) { deletePending() }

            Button("取消", role: .cancel) { pendingDeletion = [] }

        } message: {

            Text("将删除 App 内的照片或视频，包括保留的原片。系统相册和相机存储卡中的文件不受影响；未存入系统相册的文件删除后无法恢复。")

        }

        .alert("图库操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {

            if library.needsPhotoPermission { Button("打开设置") { openPhotoSettings() } }

            Button("知道了", role: .cancel) { error = nil }

        } message: { Text(error ?? "") }

    }



    // Compact, left-aligned selection tools. No control floats above the gallery.
    private var selectionToolbar: some View {
        HStack(spacing: 8) {
            Text(isSelecting ? "已选 \(selectedIDs.count) 项" : "照片与监看视频")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(isSelecting ? Studio.accent : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            // Keep the compact selection button beside the title.
            // With zero items it remains visible but disabled.
            Button {
                isSelecting.toggle()
                selectedIDs = []
            } label: {
                Label(isSelecting ? "完成" : "选择",
                      systemImage: isSelecting ? "checkmark" : "checkmark.circle")
            }
            .buttonStyle(GalleryMiniSelectStyle())
            .disabled(isSaving || (!isSelecting && allIDs.isEmpty))

            if isSelecting {
                Button(allSelected ? "取消全选" : "全选") {
                    selectedIDs = allSelected ? [] : allIDs
                }
                .buttonStyle(GalleryMiniSelectStyle())
                .disabled(isSaving || allIDs.isEmpty)
            }

            Spacer(minLength: 0)
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.horizontal, 16)
    }

    // Compact save settings: keep the switch on its own line and move
    // the small "补存" action beside the explanatory status text.
    private var saveSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("拍照后存入系统相册", isOn: $store.autoSave)
                .font(.system(size: 13, weight: .medium))
                .tint(Studio.accent)

            HStack(alignment: .center, spacing: 10) {
                Text(!library.saveStatus.isEmpty
                     ? library.saveStatus
                     : (store.autoSave
                        ? "接收的照片先保存在本机，再同步到系统相册。"
                        : "自动保存已关闭，照片保留在 App 内，可随时补存。"))
                    .font(.system(size: 11))
                    .foregroundColor(Studio.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    save(ids: Set(library.photos.filter { library.requiresSave($0) }.map(\.id)))
                } label: {
                    HStack(spacing: 4) {
                        if isSaving {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Studio.accent)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(isSaving ? "保存中" : "补存 \(library.unsavedCount)")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Studio.accent)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Studio.accent.opacity(0.09), in: Capsule())
                    .overlay(Capsule().stroke(Studio.accent.opacity(0.25), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .disabled(isSaving || !library.busyIDs.isEmpty || library.unsavedCount == 0)
                .accessibilityLabel("补存 \(library.unsavedCount) 项照片到系统相册")
            }

            if !operationStatus.isEmpty {
                Text(operationStatus)
                    .font(.system(size: 11))
                    .foregroundColor(Studio.accent)
            }

            if library.needsPhotoPermission {
                Button("前往设置，允许添加照片") { openPhotoSettings() }
                    .font(.system(size: 11))
                    .frame(minHeight: 44)
            }

            if let failure = library.loadError {
                Text("本地照片索引读取失败：\(failure)")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .studioCard()
    }


    private var cameraTransfer: some View {

        HStack(spacing: 16) {

            VStack(alignment: .leading, spacing: 6) {

                Toggle("自动接收机身照片", isOn: $store.autoSyncCameraPhotos).font(.subheadline)

                Text(store.cameraSyncStatus).font(.subheadline).foregroundColor(Studio.muted)

            }.frame(maxWidth: .infinity)

            Menu {

                Button("开启机身传输（相机与手机）") { Task { await store.enableCameraPhotoTransfer() } }

                Button("重新接收待传照片") { Task { await store.syncPending() } }

            } label: { Label("传输", systemImage: "arrow.down.circle").frame(minHeight: 44) }

                .disabled(store.busy)

            Button("存储卡") { showCameraFiles = true }.frame(minHeight: 44)

        }.font(.subheadline).padding(16).studioCard()

    }



    private var emptyState: some View {

        VStack(spacing: 12) {

            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36)).foregroundColor(Studio.accent)

            Text("还没有照片").font(.headline)

            Text("按下快门或从相机接收照片后，会显示在这里。")

                .font(.subheadline).foregroundColor(Studio.muted)

        }.frame(maxWidth: .infinity, minHeight: 180)

    }



    private func photoCard(_ photo: CapturedPhoto) -> some View {

        let selected = selectedIDs.contains(photo.id)

        let busy = library.busyIDs.contains(photo.id)

        let needsRecordUpdate = photo.savedToPhotos && library.requiresSave(photo)

        return VStack(alignment: .leading, spacing: 8) {

            Button {

                if isSelecting { toggleSelection(photo.id) }

                else if photo.isVideo { playing = ShareItem(url: library.url(for: photo)) }

                else { viewing = ShareItem(url: library.url(for: photo)) }

            } label: {

                PhotoThumbnail(url: library.url(for: photo), isVideo: photo.isVideo)

                    .frame(height: 135).clipped()

                    .overlay {

                        if photo.isVideo && !isSelecting {

                            Image(systemName: "play.circle.fill").font(.largeTitle).foregroundColor(.white)

                        }

                    }

                    .overlay(alignment: .topTrailing) {

                        if isSelecting {

                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")

                                .font(.system(size: 26, weight: .medium))

                                .foregroundColor(selected ? Studio.accent : .white)

                                .padding(10).background(Color.black.opacity(0.35), in: Circle()).padding(5)

                        }

                    }

                    .clipShape(RoundedRectangle(cornerRadius: 10))

            }

            .buttonStyle(.plain)

            .disabled(isSaving && isSelecting)

            .accessibilityLabel(isSelecting ? "\(selected ? "取消选择" : "选择")\(photoTitle(photo))" : "预览\(photoTitle(photo))")

            .accessibilityAddTraits(selected ? [.isSelected] : [])

            HStack {

                Text(photoTitle(photo)).font(.system(size: 13, weight: .semibold)).lineLimit(1)

                    .foregroundColor(photo.lutName != nil || photo.isDemo ? Studio.accent : .white)

                Spacer(minLength: 4)

                Text(photo.createdAt, style: .time).font(.system(size: 13)).foregroundColor(Studio.muted)

            }

            if isSelecting {

                Label(busy ? "处理中…" : (needsRecordUpdate ? "已存相册 · 待更新记录" : (photo.savedToPhotos ? "已存入系统相册" : "仅保存在本机")), systemImage: busy ? "clock" : (photo.savedToPhotos ? "checkmark.circle" : "internaldrive"))

                    .font(.system(size: 13)).foregroundColor(Studio.muted).frame(minHeight: 44)

            } else {

                HStack(spacing: 4) {

                    Button { save(ids: [photo.id]) } label: {

                        Label(busy ? "处理中…" : (needsRecordUpdate ? "更新保存记录" : (photo.savedToPhotos ? "已存相册" : "存入相册")), systemImage: photo.savedToPhotos ? "checkmark" : "square.and.arrow.down")

                            .frame(minHeight: 44)

                    }.disabled(!library.requiresSave(photo) || busy || isSaving)

                    Spacer(minLength: 0)

                    Button { sharing = ShareItem(url: library.url(for: photo)) } label: {

                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)

                    }.accessibilityLabel("分享\(photoTitle(photo))").disabled(busy)

                }.font(.system(size: 13))

            }

        }

        .padding(12).studioCard()

        .overlay(RoundedRectangle(cornerRadius: 16).stroke(selected ? Studio.accent : Color.clear, lineWidth: 2))

        .contentShape(RoundedRectangle(cornerRadius: 16))

        .contextMenu {

            Button { isSelecting = true; selectedIDs.insert(photo.id) } label: { Label("选择", systemImage: "checkmark.circle") }

                .disabled(isSaving)

            Button { save(ids: [photo.id]) } label: { Label(needsRecordUpdate ? "更新保存记录" : "存入系统相册", systemImage: "square.and.arrow.down") }

                .disabled(!library.requiresSave(photo) || busy || isSaving)

            Button { sharing = ShareItem(url: library.url(for: photo)) } label: { Label("分享", systemImage: "square.and.arrow.up") }

                .disabled(busy)

            if let original = library.originalURL(for: photo) {

                Button { sharing = ShareItem(url: original) } label: { Label("分享原片", systemImage: "photo") }.disabled(busy)

            }

            Button(role: .destructive) { pendingDeletion = [photo.id] } label: { Label("删除本地文件", systemImage: "trash") }

                .disabled(busy || isSaving)

        }

    }



    private var selectionActions: some View {

        HStack(spacing: 16) {

            Text(selectionIsBusy ? "所选文件正在处理中" : "长按照片也可分享或删除")

                .font(.system(size: 13)).foregroundColor(Studio.muted)

            Spacer(minLength: 8)

            Button { save(ids: selectedUnsavedIDs) } label: {

                Label(isSaving ? "保存中…" : "保存所选", systemImage: "square.and.arrow.down").frame(minHeight: 44)

            }.buttonStyle(.borderedProminent).foregroundColor(.black)

                .disabled(selectedUnsavedIDs.isEmpty || isSaving || selectionIsBusy)

            Button(role: .destructive) { pendingDeletion = selectedIDs } label: {

                Label("删除", systemImage: "trash").frame(minHeight: 44)

            }.buttonStyle(.bordered).tint(.red)

                .disabled(selectedIDs.isEmpty || isSaving || selectionIsBusy)

        }

        .font(.subheadline.weight(.semibold))

        .padding(.horizontal, 24).padding(.vertical, 8)

        .background(Studio.panel)

    }



    private func photoTitle(_ photo: CapturedPhoto) -> String {

        photo.lutName.map { "LUT · " + $0 } ?? (photo.isVideo ? "监看视频" : (photo.isDemo ? "演示照片" : (photo.filename.lowercased().hasSuffix(".heic") ? "HEIF" : "JPEG")))

    }



    private func toggleSelection(_ id: UUID) {

        if selectedIDs.contains(id) { selectedIDs.remove(id) }

        else { selectedIDs.insert(id) }

    }



    private func save(ids: Set<UUID>) {

        guard !isSaving, !ids.isEmpty else { return }

        isSaving = true

        operationStatus = ""

        Task { @MainActor in

            defer { isSaving = false }

            do {

                let count = try await library.saveToSystem(ids: ids)

                operationStatus = count == 0 ? "所选文件已存入系统相册。" : "已完成 \(count) 项保存。"

            } catch { self.error = error.localizedDescription }

        }

    }



    private func deletePending() {

        let ids = pendingDeletion

        pendingDeletion = []

        guard !ids.isEmpty, !isSaving else { return }

        do {

            let count = try library.deletePhotos(ids: ids)

            selectedIDs.formIntersection(allIDs)

            operationStatus = "已删除 \(count) 项本地文件。"

            if allIDs.isEmpty { isSelecting = false }

        } catch { self.error = error.localizedDescription }

    }



    private func openPhotoSettings() {

        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }

        UIApplication.shared.open(url)

    }

}



private struct PhotoThumbnail: View {

    let url: URL

    let isVideo: Bool

    @State private var image: UIImage?

    @State private var failed = false

    var body: some View {

        Group {

            if let image { Image(uiImage: image).resizable().scaledToFill() }

            else {

                Rectangle().fill(Studio.raised).overlay {

                    if failed {

                        VStack(spacing: 6) {

                            Image(systemName: "photo")

                            Text("无法读取预览").font(.system(size: 13))

                        }.foregroundColor(Studio.muted)

                    } else { ProgressView() }

                }

            }

        }.task(id: url) {

            image = nil

            failed = false

            let file = url

            let video = isVideo

            let decoded = await Task.detached(priority: .utility) { () -> UIImage? in

                if video {

                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))

                    generator.appliesPreferredTrackTransform = true

                    generator.maximumSize = CGSize(width: 600, height: 400)

                    return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }

                }

                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600, kCGImageSourceCreateThumbnailWithTransform: true]

                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),

                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

                return UIImage(cgImage: cg)

            }.value

            guard !Task.isCancelled else { return }

            image = decoded

            failed = decoded == nil

        }

    }

}



private struct VideoReviewView: View {

    let url: URL

    @State private var player: AVPlayer?

    var body: some View {

        VStack { SheetHeader(title: "监看视频"); VideoPlayer(player: player) }

            .background(Color.black)

            .onAppear { player = AVPlayer(url: url); player?.play() }

            .onDisappear { player?.pause(); player = nil }

    }

}
