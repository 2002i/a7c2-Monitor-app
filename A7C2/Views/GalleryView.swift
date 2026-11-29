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
    @State private var developing = false

    @State private var reviewing: CapturedPhoto?

    @State private var isSelecting = false

    @State private var selectedIDs: Set<UUID> = []

    @State private var pendingDeletion: Set<UUID> = []

    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var showingDeleteOptions = false
    @State private var pullRefreshArmed = false

    private struct DeletionRequest {
        let ids: Set<UUID>
        let scope: MediaDeletionScope
    }

    private var isWorking: Bool { isSaving || isDeleting || library.refreshing }
    private var systemCopyCount: Int {
        library.photos.filter { pendingDeletion.contains($0.id) && ($0.savedToPhotos || $0.systemAssetIdentifier != nil) }.count
    }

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

            StudioPageHeader(title: "照片与视频", subtitle: "\(library.photos.count) 项 · 本机保存", icon: "photo.on.rectangle", onDone: { dismiss() }).disabled(isDeleting)

            selectionToolbar
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3").foregroundColor(Studio.accent)
                Text("原片调色").font(.system(size: 13, weight: .semibold))
                Text("LUT · HSL · 曲线 · 全分辨率导出").font(.system(size: 11)).foregroundColor(Studio.muted)
                Spacer()
                Button("打开工作台") { developing = true }
                    .buttonStyle(StudioCompactButtonStyle()).disabled(isDeleting)
            }.padding(.horizontal, 12).studioCard().padding(.horizontal, 16).padding(.bottom, 8)

            ScrollView {

                VStack(spacing: 16) {
                    // iOS 15 ScrollView does not install the native refresh control.
                    Color.clear.frame(height: 0).background(GeometryReader { proxy in
                        Color.clear.preference(key: GalleryPullOffsetKey.self,
                                               value: proxy.frame(in: .named("galleryScroll")).minY)
                    })

                    saveSettings

                    if store.supportsOriginalSync { cameraTransfer }

                    if library.photos.isEmpty { emptyState }

                    else {

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 12)], spacing: 12) {

                            ForEach(library.photos) { photo in photoCard(photo) }

                        }

                    }

                }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 20)

            }
            .coordinateSpace(name: "galleryScroll")
            .refreshable { await refresh(showStatus: true) }
            .onPreferenceChange(GalleryPullOffsetKey.self) { offset in
                if #available(iOS 16.0, *) { } else if offset > 70 { pullRefreshArmed = true }
            }
            .simultaneousGesture(DragGesture().onEnded { _ in
                if #available(iOS 16.0, *) { return }
                let shouldRefresh = pullRefreshArmed
                pullRefreshArmed = false
                if shouldRefresh { Task { await refresh(showStatus: true) } }
            })

            if isSelecting { selectionActions }

        }

        .background(Studio.background)

        .tint(Studio.accent)

        .preferredColorScheme(.dark)

        .task { await refresh(showStatus: false) }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await refresh(showStatus: false) } }
        }
        .interactiveDismissDisabled(isDeleting)

        .onChange(of: library.photos.map(\.id)) { _ in

            selectedIDs.formIntersection(allIDs)

            pendingDeletion.formIntersection(allIDs)

            if allIDs.isEmpty { isSelecting = false }

        }

        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }

        .sheet(isPresented: $showCameraFiles) { CameraContentsView().environmentObject(store) }

        .fullScreenCover(item: $reviewing) { LocalMediaReviewView(photo: $0, library: library) }
        .fullScreenCover(isPresented: $developing) { PhotoDevelopView(library: library) }

        .confirmationDialog("删除 \(pendingDeletion.count) 项照片或视频", isPresented: $showingDeleteOptions, titleVisibility: .visible) {
            Button("仅删除 App 内文件", role: .destructive) { deletePending(scope: .appOnly) }
            Button("仅删除系统相册副本", role: .destructive) { deletePending(scope: .systemOnly) }
                .disabled(systemCopyCount == 0)
            Button("App 与系统相册都删除", role: .destructive) { deletePending(scope: .everywhere) }
            Button("取消", role: .cancel) { pendingDeletion = [] }
        } message: {
            Text("仅 App：删除本机文件及原片，保留系统相册。仅系统相册：删除已关联的 \(systemCopyCount) 项副本，保留 App 文件。两处都删：删除以上两处文件。相机存储卡始终保留；未另存的本机文件无法恢复。系统相册删除还需 iOS 确认，取消后 App 文件保留。")
        }

        .alert("图库操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {

            if library.needsPhotoPermission || library.needsLibraryPermission { Button("打开设置") { openPhotoSettings() } }

            Button("知道了", role: .cancel) { error = nil }

        } message: { Text(error ?? "") }

    }



    // Compact, left-aligned selection tools. No control floats above the gallery.
    private var selectionToolbar: some View {
        HStack(spacing: 8) {
            Text(isSelecting ? "已选 \(selectedIDs.count) 项" : "照片、视频与 RAW")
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
            .disabled(isWorking || (!isSelecting && allIDs.isEmpty))

            if isSelecting {
                Button(allSelected ? "取消全选" : "全选") {
                    selectedIDs = allSelected ? [] : allIDs
                }
                .buttonStyle(GalleryMiniSelectStyle())
                .disabled(isWorking || allIDs.isEmpty)
            }

            Spacer(minLength: 0)
            Button {
                Task { await refresh(showStatus: true) }
            } label: {
                HStack(spacing: 5) {
                    if library.refreshing { ProgressView().tint(Studio.accent) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(library.refreshing ? "刷新中" : "刷新")
                }
            }
            .buttonStyle(GalleryMiniSelectStyle())
            .disabled(isWorking || !library.busyIDs.isEmpty)
            .accessibilityLabel("刷新照片与视频保存状态")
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
                .disabled(isWorking || !library.busyIDs.isEmpty || library.unsavedCount == 0)
                .accessibilityLabel("补存 \(library.unsavedCount) 项照片或视频到系统相册")
            }

            if !operationStatus.isEmpty {
                HStack(spacing: 6) {
                    if isDeleting { ProgressView().tint(Studio.accent) }
                    Text(operationStatus)
                        .font(.system(size: 11))
                        .foregroundColor(Studio.accent)
                }
            }

            if library.needsPhotoPermission || library.needsLibraryPermission {
                Button("前往设置，管理照片访问权限") { openPhotoSettings() }
                    .font(.system(size: 11))
                    .frame(minHeight: 44)
            }

            if let failure = library.loadError {
                Text("本地媒体索引读取失败：\(failure)")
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

            if store.supportsCameraFiles { Button("存储卡") { showCameraFiles = true }.frame(minHeight: 44) }

        }.font(.subheadline).padding(12).studioCard()

    }



    private var emptyState: some View {

        VStack(spacing: 12) {

            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36)).foregroundColor(Studio.accent)

            Text("还没有照片或视频").font(.headline)

            Text("拍摄照片、录制监看视频或从相机接收照片后，会显示在这里。")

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

                else { reviewing = photo }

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

            .disabled(isDeleting || (isWorking && isSelecting))

            .accessibilityLabel(isSelecting ? "\(selected ? "取消选择" : "选择")\(photoTitle(photo))" : "预览\(photoTitle(photo))")

            .accessibilityAddTraits(selected ? [.isSelected] : [])

            HStack {

                Text(photoTitle(photo)).font(.system(size: 13, weight: .semibold)).lineLimit(1)

                    .foregroundColor(photo.lutName != nil || photo.isDemo ? Studio.accent : .white)

                Spacer(minLength: 4)

                Text(photo.createdAt, style: .time).font(.system(size: 13)).foregroundColor(Studio.muted)

            }

            if let sourceName = photo.sourceFilename {
                Text(sourceName).font(.system(size: 11)).foregroundColor(Studio.muted).lineLimit(1)
            }
            if isSelecting {

                Label(busy ? "处理中…" : (needsRecordUpdate ? "已存相册 · 待更新记录" : (photo.savedToPhotos ? "已存入系统相册" : "仅保存在本机")), systemImage: busy ? "clock" : (photo.savedToPhotos ? "checkmark.circle" : "internaldrive"))

                    .font(.system(size: 13)).foregroundColor(Studio.muted).frame(minHeight: 44)

            } else {

                HStack(spacing: 4) {

                    Button { save(ids: [photo.id]) } label: {

                        Label(busy ? "处理中…" : (needsRecordUpdate ? "更新保存记录" : (photo.savedToPhotos ? "已存相册" : "存入相册")), systemImage: photo.savedToPhotos ? "checkmark" : "square.and.arrow.down")

                            .frame(minHeight: 44)

                    }.disabled(!library.requiresSave(photo) || busy || isWorking)

                    Spacer(minLength: 0)

                    Button { share(photo) } label: {

                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)

                    }.accessibilityLabel("分享\(photoTitle(photo))").disabled(busy)

                }.font(.system(size: 13))

            }

        }

        .padding(12).studioCard()

        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Studio.accent : Color.clear, lineWidth: 1).allowsHitTesting(false))

        .contentShape(RoundedRectangle(cornerRadius: 12))

        .contextMenu {

            Button { isSelecting = true; selectedIDs.insert(photo.id) } label: { Label("选择", systemImage: "checkmark.circle") }

                .disabled(isWorking)

            Button { save(ids: [photo.id]) } label: { Label(needsRecordUpdate ? "更新保存记录" : "存入系统相册", systemImage: "square.and.arrow.down") }

                .disabled(!library.requiresSave(photo) || busy || isWorking)

            Button { share(photo) } label: { Label(photo.lutName == nil ? "导出原文件" : "导出 LUT 版本", systemImage: "square.and.arrow.up") }

                .disabled(busy)

            if library.originalURL(for: photo) != nil {
                Button { share(photo, original: true) } label: { Label("导出原片", systemImage: "photo") }.disabled(busy)
            }

            Button(role: .destructive) { beginDeletion(ids: [photo.id]) } label: { Label("删除…", systemImage: "trash") }

                .disabled(busy || isWorking)

        }

    }



    private var selectionActions: some View {

        HStack(spacing: 16) {

            Text(selectionIsBusy ? "所选文件正在处理中" : "长按项目可分享或选择删除范围")

                .font(.system(size: 13)).foregroundColor(Studio.muted)

            Spacer(minLength: 8)

            Button { save(ids: selectedUnsavedIDs) } label: {

                Label(isSaving ? "保存中…" : "保存所选", systemImage: "square.and.arrow.down")

            }.buttonStyle(StudioCompactButtonStyle(prominent: true))

                .disabled(selectedUnsavedIDs.isEmpty || isWorking || selectionIsBusy)

            Button(role: .destructive) { beginDeletion(ids: selectedIDs) } label: {
                HStack(spacing: 6) {
                    if isDeleting { ProgressView().tint(.red) }
                    else { Image(systemName: "trash") }
                    Text(isDeleting ? "删除中…" : "删除…")
                }
            }.buttonStyle(StudioCompactButtonStyle()).tint(.red)

                .disabled(selectedIDs.isEmpty || isWorking || selectionIsBusy)

        }

        .font(.subheadline.weight(.semibold))

        .padding(.horizontal, 16).padding(.vertical, 8)

        .background(Studio.panel)

    }



    private func photoTitle(_ photo: CapturedPhoto) -> String {

        if photo.isVideo {
            return photo.lutName.map { "LUT 视频 · " + $0 } ?? (photo.sourceCameraKey == nil ? "监看视频" : "相机源视频")
        }
        if photo.isRAW { return "RAW 原文件" }
        if let rendition = photo.rendition, photo.lutName == nil { return rendition }
        return photo.lutName.map { "LUT 照片 · " + $0 } ?? (photo.isDemo ? "演示照片" : (photo.sourceCameraKey == nil ? "照片原片" : "相机原片"))

    }



    private func share(_ photo: CapturedPhoto, original: Bool = false) {
        do { sharing = ShareItem(url: try library.exportURL(for: photo, original: original)) }
        catch { self.error = error.localizedDescription }
    }

    private func toggleSelection(_ id: UUID) {

        if selectedIDs.contains(id) { selectedIDs.remove(id) }

        else { selectedIDs.insert(id) }

    }



    private func save(ids: Set<UUID>) {

        guard !isWorking, !ids.isEmpty else { return }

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



    private func beginDeletion(ids: Set<UUID>) {
        guard !isWorking, !ids.isEmpty, ids.isDisjoint(with: library.busyIDs) else { return }
        pendingDeletion = ids.intersection(allIDs)
        showingDeleteOptions = !pendingDeletion.isEmpty
    }

    private func deletePending(scope: MediaDeletionScope) {
        let ids = pendingDeletion.intersection(allIDs)
        pendingDeletion = []
        guard !ids.isEmpty else { return }
        // The scope dialog is the destructive confirmation. Do not present another
        // alert while it dismisses: iOS 15 can drop that competing presentation.
        delete(DeletionRequest(ids: ids, scope: scope))
    }

    private func delete(_ request: DeletionRequest) {
        guard !isWorking, !request.ids.isEmpty else { return }
        isDeleting = true
        operationStatus = request.scope == .appOnly ? "正在删除 App 内文件…" : "正在删除，请完成系统确认…"
        Task { @MainActor in
            defer { isDeleting = false }
            do {
                let count = try await library.deleteMedia(ids: request.ids, scope: request.scope)
                selectedIDs.formIntersection(allIDs)
                if allIDs.isEmpty { isSelecting = false }
                operationStatus = "已完成 \(count) 项的\(request.scope.title)。"
                do { try await library.refresh() }
                catch { self.error = "删除已完成，但刷新失败：\(error.localizedDescription)" }
            } catch {
                if PhotoLibrary.isDeletionCancellation(error) {
                    operationStatus = "已取消删除，文件保持不变。"
                } else {
                    operationStatus = "删除未完成，请查看提示。"
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func refresh(showStatus: Bool) async {
        guard !isSaving, !isDeleting, !library.refreshing, library.busyIDs.isEmpty else { return }
        do {
            try await library.refresh()
            selectedIDs.formIntersection(allIDs)
            if showStatus { operationStatus = "图库已刷新。" }
        } catch {
            if showStatus { self.error = error.localizedDescription }
        }
    }

    private func openPhotoSettings() {

        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }

        UIApplication.shared.open(url)

    }

}



private struct GalleryPullOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct PhotoThumbnail: View {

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



/// The same viewer is used by the local gallery and downloaded camera originals.
struct LocalMediaReviewView: View {
    let photo: CapturedPhoto
    @ObservedObject var library: PhotoLibrary

    var body: some View {
        Group {
            if photo.isVideo {
                VideoReviewView(url: library.url(for: photo), title: photo.sourceFilename ?? "视频预览",
                                exportURL: { try library.exportURL(for: photo) })
            } else {
                PhotoDevelopView(library: library, photo: photo)
            }
        }
    }
}

struct VideoReviewView: View {
    let url: URL
    var title = "视频预览"
    var exportURL: (() throws -> URL)? = nil
    @State private var player: AVPlayer?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var loading = true
    @State private var playbackError: String?
    @State private var sharing: ShareItem?
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SheetHeader(title: title)
                Button { share() } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                }.padding(.trailing, 16).accessibilityLabel("导出当前视频文件")
            }
            if let playbackError {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash").font(.largeTitle)
                    Text(playbackError).multilineTextAlignment(.center)
                    Text("原文件仍可导出，不会自动转码或替换。").font(.subheadline).foregroundColor(Studio.muted)
                    Button("导出文件") { share() }.buttonStyle(StudioCompactButtonStyle()).frame(minHeight: 44)
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loading {
                ProgressView("正在检查视频格式…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { VideoPlayer(player: player) }
        }
        .background(Color.black).tint(Studio.accent)
        .task(id: url) {
            loading = true
            playbackError = nil
            let asset = AVURLAsset(url: url)
            do {
                let fileURL = url
                let playable = try await Task.detached(priority: .userInitiated) {
                    try await AVURLAsset(url: fileURL).load(.isPlayable)
                }.value
                guard !Task.isCancelled else { return }
                guard playable else {
                    playbackError = "此设备暂不支持播放这个视频的编码或封装格式。"
                    loading = false
                    return
                }
                guard !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: asset)
                statusObservation = item.observe(\.status, options: [.new]) { item, _ in
                    if item.status == .failed {
                        Task { @MainActor in
                            playbackError = "视频无法播放，编码可能不受支持或文件无法解码。"
                            player?.pause()
                        }
                    }
                }
                player = AVPlayer(playerItem: item)
                loading = false
                player?.play()
            } catch {
                guard !Task.isCancelled else { return }
                playbackError = "无法读取视频格式：\(error.localizedDescription)"
                loading = false
            }
        }
        .onDisappear { statusObservation?.invalidate(); statusObservation = nil; player?.pause(); player = nil }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .alert("导出文件", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("知道了", role: .cancel) { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private func share() {
        do { sharing = ShareItem(url: try exportURL?() ?? url) }
        catch { exportError = error.localizedDescription }
    }
}
