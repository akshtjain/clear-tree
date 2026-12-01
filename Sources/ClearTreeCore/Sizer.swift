import Foundation

public enum Sizer {
    /// Disk space a folder (or file) really uses. Symlinks are not followed, other volumes are not
    /// entered, and anything unreadable is skipped instead of failing the whole count.
    public static func allocatedBytes(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                      .isSymbolicLinkKey, .isDirectoryKey, .volumeIdentifierKey]
        let rootValues = try? url.resourceValues(forKeys: Set(keys))
        if rootValues?.isSymbolicLink == true { return 0 }
        func size(_ v: URLResourceValues?) -> Int64 {
            Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        guard rootValues?.isDirectory == true else { return size(rootValues) }
        let rootVolume = rootValues?.volumeIdentifier as? NSObject
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            guard let v = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true {
                if let rootVolume, let vol = v.volumeIdentifier as? NSObject, vol != rootVolume {
                    walker.skipDescendants()
                    continue
                }
                total += size(v)
                continue
            }
            total += size(v)
        }
        return total + size(rootValues)
    }
}
