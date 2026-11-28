import Foundation

/// A library-local dependency check. An incomplete scan is not permission
/// to delete footage; privacy retention remains active for independent media.
public enum MediaDependencies {
    public static func canRemove(bundle: ProjectBundle) -> Bool {
        let root = bundle.url.resolvingSymlinksInPath().standardizedFileURL
        let library = root.deletingLastPathComponent()
        guard let siblings = try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil) else {
            return false
        }
        for sibling in siblings where sibling.pathExtension == "lumen" {
            let other = sibling.resolvingSymlinksInPath().standardizedFileURL
            if other == root { continue }
            let project = ProjectBundle(url: other)
            guard let generation = try? project.loadGeneration(), !generation.recovered else { return false }
            let t = generation.file.timeline
            let paths = t.clips.map(\.path) + t.audio.lanes.compactMap(\.path)
                + [t.audio.musicPath, t.style.backgroundImagePath, t.webcam?.backdropImagePath].compactMap { $0 }
            for path in paths where path.hasPrefix("/") {
                let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                if canonical == root.path || canonical.hasPrefix(root.path + "/") { return false }
            }
        }
        return true
    }
}
