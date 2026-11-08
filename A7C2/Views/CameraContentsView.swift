import SwiftUI

struct CameraContentsView: View {
    @EnvironmentObject private var store: CameraStore
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var refreshToken = UUID()
    @State private var autoRefresh = true
    @State private var pageCount = 1
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "相机存储卡")
            HStack {
                Text(store.contentsStatus).font(.footnote).foregroundColor(Studio.muted)
                Spacer()
                if store.busy { ProgressView() }
                Toggle("自动刷新", isOn: $autoRefresh).font(.caption).fixedSize()
                Button("重新读取") { refreshToken = UUID() }.disabled(store.busy || !store.isConnected)
            }.padding(.horizontal, 24).padding(.vertical, 12)
            List {
                ForEach(store.cameraFiles) { file in
                    HStack {
                        Group {
                            if let image = thumbnails[file.key] { Image(uiImage: image).resizable().scaledToFit() }
                            else { Image(systemName: file.downloadable ? "photo" : "doc").foregroundColor(Studio.muted) }
                        }.frame(width: 80, height: 54).background(Studio.raised).cornerRadius(6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.filename)
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(min(file.size, UInt64(Int64.max))), countStyle: .file)) · \(file.created)").font(.caption).foregroundColor(Studio.muted)
                        }
                        Spacer()
                        Button(file.downloadable ? "下载照片" : "暂不支持") { Task { await store.downloadCameraFile(file) } }
                            .disabled(!file.downloadable || store.busy).buttonStyle(.bordered).tint(Studio.accent)
                    }
                }
                if store.contentsCursor > 0 {
                    Button("继续读取较新的文件") {
                        Task { if await store.loadContents(next: true) { pageCount += 1; await loadThumbnails() } }
                    }.disabled(store.busy)
                }
                if store.cameraFiles.isEmpty { Text(store.busy ? "正在读取机身文件…" : "暂无已读取的文件，请查看上方读取结果。 ").foregroundColor(Studio.muted) }
            }.listStyle(.plain)
            Text("机身存储卡与手机相册分别显示。自动读取列表，支持时显示机身缩略图；下载后才会保存到 A7C2。每页最多 100 次拍摄。")
                .font(.footnote).foregroundColor(Studio.muted).padding(16)
        }.background(Studio.background)
            .overlay(alignment: .bottom) { MessageBanner().environmentObject(store) }
            .task(id: refreshToken.uuidString + String(autoRefresh)) {
                repeat {
                    while store.busy && !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
                    guard !Task.isCancelled, store.isConnected else { return }
                    guard await store.loadContents() else { return }
                    for _ in 1..<max(1, pageCount) {
                        guard !Task.isCancelled, store.contentsCursor > 0 else { break }
                        guard await store.loadContents(next: true) else { break }
                    }
                    await loadThumbnails()
                    guard autoRefresh else { return }
                    do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                } while !Task.isCancelled
            }
    }
    private func loadThumbnails() async {
        for file in store.cameraFiles.prefix(24) where thumbnails[file.key] == nil {
            guard !Task.isCancelled, !store.busy, store.isConnected else { return }
            do {
                let image = try await store.cameraThumbnail(for: file)
                guard !Task.isCancelled else { return }
                if thumbnails.count >= 100 { thumbnails.removeAll() }
                thumbnails[file.key] = image
            } catch { return } // Unsupported thumbnails must not stop card browsing.
        }
    }
}
