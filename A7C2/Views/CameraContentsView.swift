import SwiftUI

struct CameraContentsView: View {
    @EnvironmentObject private var store: CameraStore
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var refreshToken = UUID()
    @State private var autoRefresh = true
    @State private var pageCount = 1
    @State private var filter: FileFilter = .all
    @State private var refreshing = false
    @State private var activeFileID: String?
    @State private var actionTask: Task<Void, Never>?
    @State private var paginationTask: Task<Void, Never>?
    @State private var reviewing: CapturedPhoto?
    @State private var sharing: ShareItem?
    @State private var error: String?
    @State private var actionStatus = ""

    private enum FileFilter: String, CaseIterable, Identifiable {
        case all = "全部", photos = "照片", videos = "视频", raw = "RAW"
        var id: String { rawValue }
        func includes(_ file: CameraMediaFile) -> Bool {
            switch self {
            case .all: return true
            case .photos: return file.isPhoto && !file.isRAW
            case .videos: return file.isVideo
            case .raw: return file.isRAW
            }
        }
    }
    private enum FileAction { case download, preview, export }
    private var visibleFiles: [CameraMediaFile] { store.cameraFiles.filter(filter.includes) }
    private var interacting: Bool { activeFileID != nil || reviewing != nil || sharing != nil }

    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "相机存储卡", subtitle: "照片 · 视频 · RAW 原文件", icon: "sdcard")
            HStack(spacing: 14) {
                Text(store.contentsStatus).font(.system(size: 12)).foregroundColor(Studio.muted).lineLimit(2)
                Spacer(minLength: 8)
                if refreshing { ProgressView() }
                Toggle("自动刷新", isOn: $autoRefresh).font(.system(size: 12)).fixedSize()
                Button("刷新") { refreshToken = UUID() }
                    .frame(minHeight: 44).disabled(interacting || !store.isConnected)
            }.padding(.horizontal, 16)
            Picker("文件类型", selection: $filter) {
                ForEach(FileFilter.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 10)
            if activeFileID != nil { transferStatus }
            if !actionStatus.isEmpty {
                Text(actionStatus).font(.system(size: 12)).foregroundColor(Studio.accent)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
            }
            List {
                ForEach(visibleFiles) { file in fileRow(file) }
                if store.contentsCursor > 0 {
                    Button("继续读取较新的文件") {
                        guard paginationTask == nil else { return }
                        paginationTask = Task { @MainActor in
                            defer { paginationTask = nil }
                            guard !Task.isCancelled, activeFileID == nil, !store.busy else { return }
                            guard await store.loadContents(next: true), !Task.isCancelled else { return }
                            pageCount += 1
                            await loadThumbnails()
                        }
                    }.frame(minHeight: 44).disabled(store.busy || interacting)
                }
                if visibleFiles.isEmpty {
                    Text(refreshing ? "正在读取机身文件…" : "当前列表没有\(filter == .all ? "文件" : filter.rawValue)，可刷新或继续读取。")
                        .font(.subheadline).foregroundColor(Studio.muted).padding(.vertical, 20)
                }
            }.listStyle(.plain)
            Text("点击文件先下载再预览。下载与导出保留相机原文件，不应用 LUT 或转码；设备不支持的格式仍可导出。")
                .font(.system(size: 12)).foregroundColor(Studio.muted).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Studio.background).tint(Studio.accent).preferredColorScheme(.dark)
        .overlay(alignment: .bottom) { MessageBanner().environmentObject(store) }
        .sheet(item: $reviewing) { LocalMediaReviewView(photo: $0, library: store.library) }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .alert("原文件操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .task(id: refreshToken.uuidString + String(autoRefresh)) {
            await refreshContents()
            while autoRefresh && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                guard store.isConnected else { return }
                if !interacting { await refreshContents() }
            }
        }
        .onDisappear {
            paginationTask?.cancel()
            actionTask?.cancel()
            if activeFileID != nil { store.cancelCameraTransfer() }
        }
    }

    private func fileRow(_ file: CameraMediaFile) -> some View {
        let local = store.localCameraFile(for: file)
        return HStack(spacing: 12) {
            Button { perform(.preview, for: file) } label: {
                HStack(spacing: 12) {
                    Group {
                        if let image = thumbnails[file.key] { Image(uiImage: image).resizable().scaledToFit() }
                        else { Image(systemName: file.isVideo ? "video" : (file.isRAW ? "doc.richtext" : "photo")).foregroundColor(Studio.muted) }
                    }.frame(width: 80, height: 54).background(Studio.raised).cornerRadius(8)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(file.filename).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(2)
                        Text("\(file.typeLabel) · \(ByteCountFormatter.string(fromByteCount: Int64(min(file.size, UInt64(Int64.max))), countStyle: .file))")
                            .font(.system(size: 12)).foregroundColor(Studio.muted)
                        if !file.created.isEmpty { Text(file.created).font(.system(size: 11)).foregroundColor(Studio.muted) }
                        if local != nil { Label("已下载 · 点击预览", systemImage: "checkmark.circle").font(.system(size: 11)).foregroundColor(Studio.accent) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(activeFileID != nil || (!file.downloadable && local == nil))
                .accessibilityLabel("\(local == nil ? "下载并预览" : "预览")\(file.filename)")
            Button { perform(.download, for: file) } label: {
                Image(systemName: local == nil ? "arrow.down.to.line" : "checkmark.circle")
                    .frame(width: 44, height: 44)
            }.buttonStyle(.borderless).disabled(activeFileID != nil || !file.downloadable || local != nil)
                .accessibilityLabel("下载原文件 \(file.filename)")
            Button { perform(.export, for: file) } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }.buttonStyle(.borderless).disabled(activeFileID != nil || (!file.downloadable && local == nil))
                .accessibilityLabel("导出原文件 \(file.filename)")
        }.padding(.vertical, 6)
    }

    private var transferStatus: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(store.transferringFileID == nil ? "等待当前相机操作完成…" : "正在下载原文件")
                    if let progress = store.transferProgress { Text("\(Int(max(0, min(1, progress)) * 100))%").monospacedDigit() }
                }.font(.system(size: 12))
                if let progress = store.transferProgress { ProgressView(value: progress, total: 1) }
                else { ProgressView().tint(Studio.accent) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("取消") {
                actionTask?.cancel()
                store.cancelCameraTransfer()
            }.frame(minHeight: 44)
        }.padding(12).studioCard().padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func perform(_ action: FileAction, for file: CameraMediaFile) {
        guard activeFileID == nil else { return }
        // Claim user intent before waiting. Background pagination/thumbnails yield
        // after the current request instead of repeatedly taking the camera lock.
        activeFileID = file.key
        actionStatus = ""
        actionTask = Task { @MainActor in
            defer { activeFileID = nil; actionTask = nil }
            do {
                try Task.checkCancellation()
                let photo: CapturedPhoto
                if let existing = store.localCameraFile(for: file) { photo = existing }
                else {
                    // Opening or exporting an existing local file does not need the camera lock.
                    while store.busy {
                        try Task.checkCancellation()
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    try Task.checkCancellation()
                    guard store.isConnected else { throw CameraError.disconnected }
                    guard let received = await store.downloadCameraFile(file) else {
                        if Task.isCancelled { actionStatus = "已取消下载" }
                        return
                    }
                    photo = received
                }
                if Task.isCancelled {
                    actionStatus = "原文件已保存在图库，已取消后续打开或导出。"
                    return
                }
                switch action {
                case .download: actionStatus = "已保存原文件：\(file.filename)"
                case .preview: reviewing = photo
                case .export: sharing = ShareItem(url: try store.library.exportURL(for: photo, original: true))
                }
            } catch is CancellationError { actionStatus = "已取消下载" }
            catch { self.error = error.localizedDescription }
        }
    }

    private func refreshContents() async {
        guard !interacting, store.isConnected, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        while store.busy {
            guard !Task.isCancelled, !interacting else { return }
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
        }
        guard !Task.isCancelled, !interacting, await store.loadContents() else { return }
        for _ in 1..<max(1, pageCount) {
            guard !Task.isCancelled, !interacting, store.contentsCursor > 0 else { break }
            guard await store.loadContents(next: true) else { break }
        }
        guard !interacting else { return }
        await loadThumbnails()
    }

    private func loadThumbnails() async {
        for file in visibleFiles.prefix(24) where thumbnails[file.key] == nil {
            guard !Task.isCancelled, !interacting, !store.busy, store.isConnected else { return }
            do {
                let image = try await store.cameraThumbnail(for: file)
                guard !Task.isCancelled else { return }
                if thumbnails.count >= 100 { thumbnails.removeAll() }
                thumbnails[file.key] = image
            } catch { return }
        }
    }
}
