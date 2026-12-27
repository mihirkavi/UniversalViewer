import Foundation

public struct FolderItem: Sendable {
    public let url: URL
    public let name: String
    public let isFolder: Bool
}

public enum FolderListing {
    /// One level only, folders first, in Finder's name order.
    public static func items(in folder: URL, showHidden: Bool = false) throws -> [FolderItem] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                    options: showHidden ? [] : [.skipsHiddenFiles])
            .map { url in
                let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return FolderItem(url: url, name: url.lastPathComponent,
                                  isFolder: v?.isDirectory == true && v?.isPackage != true)
            }
            .sorted { a, b in
                a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}
