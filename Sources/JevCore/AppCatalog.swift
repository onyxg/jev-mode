import Foundation

public enum AppCatalog {
    public static func scan() -> [InstalledApp] {
        let manager = FileManager.default
        let roots = ["/Applications", "/System/Applications"]
        var apps: [String: InstalledApp] = [:]
        for root in roots {
            guard let enumerator = manager.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: url) else { continue }
                let id = bundle.bundleIdentifier ?? url.path
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
                if apps[id] == nil {
                    apps[id] = InstalledApp(id: id, name: name, path: url.path)
                }
            }
        }
        return apps.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
