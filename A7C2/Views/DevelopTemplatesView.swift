import SwiftUI
import UniformTypeIdentifiers

struct DevelopTemplatesView: View {
    @Binding var recipe: PhotoDevelopRecipe
    let thumbnail: UIImage?
    let onLoad: () -> Void
    @StateObject private var library = DevelopTemplates()
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var importing = false
    @State private var sharing: ShareItem?
    @State private var errorText: String?
    @State private var deleting: DevelopTemplate?
    @State private var renaming: DevelopTemplate?
    @State private var status = ""
    var body: some View {
        VStack(spacing: 8) {
            StudioPageHeader(title: "调色模板",subtitle: "保存完整配方、图层、蒙版与 LUT，随时复用",icon: "square.stack")
            HStack {
                TextField("为当前调色命名",text: $name).textFieldStyle(.roundedBorder)
                Button(renaming == nil ? "保存模板" : "重命名") {
                    do {
                        if let renaming { try library.rename(renaming,name: name); status = "模板已重命名" }
                        else { _ = try library.save(recipe,name: name,thumbnail: thumbnail); status = "已保存当前调色模板" }
                        name = ""; renaming = nil
                    }
                    catch { errorText = error.localizedDescription }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if renaming != nil {
                    Button("取消") { renaming = nil; name = "" }.accessibilityLabel("取消重命名")
                }
                Button("导入模板") { importing = true }
            }.font(.system(size: 12)).buttonStyle(.bordered).controlSize(.small)
                .frame(minHeight: 44).padding(.horizontal,16)
            if !status.isEmpty {
                Text(status).font(.system(size: 11)).foregroundColor(Studio.accent)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal,16)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185))],spacing: 12) {
                    ForEach(library.items) { item in
                        VStack(alignment: .leading,spacing: 8) {
                            if let image = UIImage(contentsOfFile: item.preview.path) { Image(uiImage: image).resizable().scaledToFill().frame(height: 100).clipped() }
                            Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).padding(.horizontal,12)
                            HStack {
                                Button("应用") {
                                    do { recipe = try library.load(item.url); onLoad(); dismiss() }
                                    catch { errorText = error.localizedDescription }
                                }.buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
                                Button { do { sharing = ShareItem(url: try library.export(item)) } catch { errorText = error.localizedDescription } } label: { Image(systemName: "square.and.arrow.up").frame(width: 32,height: 32).frame(width: 44,height: 44).contentShape(Rectangle()) }
                                Spacer()
                                Button(role: .destructive) { deleting = item } label: { Image(systemName: "trash").frame(width: 32,height: 32).frame(width: 44,height: 44).contentShape(Rectangle()) }
                            }.font(.system(size: 12)).padding(.horizontal,8).padding(.bottom,4)
                        }.studioCard().contextMenu {
                            Button("重命名") { renaming = item; name = item.name }
                            Button("复制模板") { do { try library.duplicate(item) } catch { errorText = error.localizedDescription } }
                        }
                    }
                }.padding(16)
                if library.items.isEmpty { Text("保存当前调色后，模板会出现在这里。").foregroundColor(Studio.muted).padding(30) }
            }
        }.background(Studio.background).tint(Studio.accent).preferredColorScheme(.dark)
            .fileImporter(isPresented: $importing,allowedContentTypes: [UTType(importedAs: "com.dong.a7c2.look",conformingTo: .package),.folder],allowsMultipleSelection: false) { result in
                do { if let url = try result.get().first { _ = try library.importTemplate(url); status = "模板已导入，可点击应用" } } catch { if !isDevelopImportCancellation(error) { errorText = error.localizedDescription } }
            }
            .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
            .alert("调色模板",isPresented: Binding(get: { errorText != nil },set: { if !$0 { errorText = nil } })) {
                Button("知道了",role: .cancel) { errorText = nil }
            } message: { Text(errorText ?? "") }
            .confirmationDialog("删除这个模板？",isPresented: Binding(get: { deleting != nil },set: { if !$0 { deleting = nil } }),titleVisibility: .visible) {
                Button("删除模板",role: .destructive) { do { if let deleting { try library.remove(deleting) }; deleting = nil } catch { errorText = error.localizedDescription } }
            } message: { Text("只删除模板，已经保存的照片不受影响。") }
    }
}
