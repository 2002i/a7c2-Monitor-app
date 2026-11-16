import Foundation
import UIKit

struct DevelopTemplateManifest: Codable {
    var version = 1
    let name: String
    let recipe: PhotoDevelopRecipe
}
struct DevelopTemplate: Identifiable {
    let id: String
    let name: String
    let url: URL
    let preview: URL
}

@MainActor final class DevelopTemplates: ObservableObject {
    @Published private(set) var items: [DevelopTemplate] = []
    let directory: URL
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0].appendingPathComponent("DevelopTemplates",isDirectory: true)
        try? reload()
    }
    func reload() throws {
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        items = try FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: [.isDirectoryKey],options: [.skipsHiddenFiles]).compactMap { url in
            guard url.pathExtension == "a7look", let manifest = try? read(url) else { return nil }
            return DevelopTemplate(id: url.lastPathComponent,name: manifest.name,url: url,preview: url.appendingPathComponent("preview.jpg"))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    @discardableResult func save(_ recipe: PhotoDevelopRecipe, name: String, thumbnail: UIImage?) throws -> DevelopTemplate {
        try recipe.validate()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80 else { throw CubeError.invalid("模板名称需为 1–80 个字符。") }
        let url = directory.appendingPathComponent(UUID().uuidString + ".a7look",isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url.appendingPathComponent("assets"),withIntermediateDirectories: true)
            for asset in assetNames(recipe) {
                try FileManager.default.copyItem(at: DevelopAssets.url(for: asset),to: url.appendingPathComponent("assets").appendingPathComponent(asset))
            }
            if let filename = recipe.lutFilename {
                guard filename == (filename as NSString).lastPathComponent, !filename.contains("\\") else { throw PhotoError.invalidSourceFile }
                let lut = LUTLibrary().files.first { $0.filename == filename }
                guard let lut else { throw CubeError.invalid("找不到模板的 LUT，请重新选择。") }
                try FileManager.default.copyItem(at: lut.url,to: url.appendingPathComponent("lookup.cube"))
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(DevelopTemplateManifest(name: title,recipe: recipe)).write(to: url.appendingPathComponent("manifest.json"),options: .atomic)
            if let thumbnail, let bytes = thumbnail.jpegData(compressionQuality: 0.8) { try bytes.write(to: url.appendingPathComponent("preview.jpg"),options: .atomic) }
            try reload(); guard let item = items.first(where: { $0.url == url }) else { throw PhotoError.missingFile }; return item
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }
    func load(_ url: URL) throws -> PhotoDevelopRecipe {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manifest = try read(url)
        var recipe = manifest.recipe, mapping: [String:String] = [:]
        let assetDirectory = url.appendingPathComponent("assets")
        if !assetNames(recipe).isEmpty {
            let attributes = try assetDirectory.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw PhotoError.invalidSourceFile }
        }
        for name in assetNames(recipe) {
            guard name == (name as NSString).lastPathComponent, !name.contains("\\"), name != ".", name != ".." else { throw PhotoError.invalidSourceFile }
            let source = url.appendingPathComponent("assets").appendingPathComponent(name)
            let props = try source.resourceValues(forKeys: [.isSymbolicLinkKey,.isRegularFileKey])
            guard props.isRegularFile == true, props.isSymbolicLink != true else { throw PhotoError.invalidSourceFile }
            mapping[name] = try DevelopAssets.importFile(source,requireImage: false)
        }
        if var effects = recipe.effects {
            for i in effects.indices {
                if let name = effects[i].asset { effects[i].asset = mapping[name] }
                if let name = effects[i].mask { effects[i].mask = mapping[name] }
                for key in Array(effects[i].inputs.keys) {
                    if let name = effects[i].inputs[key]?.asset { effects[i].inputs[key]?.asset = mapping[name] }
                }
            }; recipe.effects = effects
        }
        if recipe.lutFilename != nil { recipe.lutFilename = try LUTLibrary().importFile(url.appendingPathComponent("lookup.cube")).filename }
        try recipe.validate(); return recipe
    }
    @discardableResult func importTemplate(_ url: URL) throws -> DevelopTemplate {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manifest = try read(url); let recipe = try load(url)
        let image = UIImage(contentsOfFile: url.appendingPathComponent("preview.jpg").path)
        return try save(recipe,name: manifest.name,thumbnail: image)
    }
    func export(_ item: DevelopTemplate) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2Exports").appendingPathComponent(UUID().uuidString,isDirectory: true)
        try FileManager.default.createDirectory(at: folder,withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("A7C2-调色模板.a7look",isDirectory: true)
        try FileManager.default.copyItem(at: item.url,to: url); return url
    }
    func rename(_ item: DevelopTemplate, name: String) throws {
        guard item.url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else { throw PhotoError.invalidSourceFile }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80 else { throw CubeError.invalid("模板名称需为 1–80 个字符。") }
        let manifest = try read(item.url)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(DevelopTemplateManifest(name: title,recipe: manifest.recipe)).write(to: item.url.appendingPathComponent("manifest.json"),options: .atomic)
        try reload()
    }
    func duplicate(_ item: DevelopTemplate) throws {
        let url = directory.appendingPathComponent(UUID().uuidString + ".a7look")
        try FileManager.default.copyItem(at: item.url,to: url)
        let copy = DevelopTemplate(id: url.lastPathComponent,name: item.name,url: url,preview: url.appendingPathComponent("preview.jpg"))
        do { try rename(copy,name: String(item.name.prefix(75)) + " 副本") }
        catch { try? FileManager.default.removeItem(at: url); throw error }
    }
    func remove(_ item: DevelopTemplate) throws {
        guard item.url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else { throw PhotoError.invalidSourceFile }
        try FileManager.default.removeItem(at: item.url); try reload()
    }
    private func read(_ url: URL) throws -> DevelopTemplateManifest {
        let attributes = try url.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw PhotoError.invalidSourceFile }
        let file = url.appendingPathComponent("manifest.json")
        let props = try file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard props.isRegularFile == true, props.isSymbolicLink != true, (props.fileSize ?? 0) <= 4*1024*1024 else { throw PhotoError.invalidSourceFile }
        let manifest = try JSONDecoder().decode(DevelopTemplateManifest.self,from: Data(contentsOf: file))
        guard manifest.version == 1, !manifest.name.isEmpty, manifest.name.count <= 80, (manifest.recipe.effects?.count ?? 0) <= 128 else { throw CubeError.invalid("模板版本或效果数量不受支持。") }
        return manifest
    }
    private func assetNames(_ recipe: PhotoDevelopRecipe) -> Set<String> {
        Set((recipe.effects ?? []).flatMap { [$0.asset,$0.mask].compactMap { $0 } + $0.inputs.values.compactMap(\.asset) })
    }
}
