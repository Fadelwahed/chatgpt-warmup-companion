import Foundation

// F0b C: Settings › Advanced › "Install command line tool". A symbolic link to the app's
// `Contents/Helpers/warmctl` in the first writable of /opt/homebrew/bin and /usr/local/bin, else in
// ~/.local/bin (created 700). No administrator password. It never overwrites anything: "ours" means
// exactly a symbolic link whose target is this app's helper. Pattern: CodexBar's Install CLI (MIT).

public enum CommandInstall {
    /// What is at a link path now.
    public enum Entry: Sendable, Equatable {
        case none
        /// A symbolic link whose target is exactly this app's helper.
        case ours
        /// A symbolic link to anywhere else whose target exists.
        case otherLink(String)
        /// A symbolic link whose target does not exist.
        case dangling(String)
        /// A regular file, folder or anything that is not a link.
        case other
    }

    public enum Plan: Sendable, Equatable {
        /// Make the link at `link`; `createFolder` when the fallback folder is missing; `pathLine` to show.
        case install(link: String, createFolder: Bool, pathLine: String?)
        case installed(link: String)
        case blocked(link: String, entry: Entry)
        case noFolder
    }

    /// The folders tried in order, writable ones first; the last is the fallback.
    public static let systemFolders = ["/opt/homebrew/bin", "/usr/local/bin"]

    public static func fallbackFolder(home: String) -> String { home + "/.local/bin" }

    /// The one line to add the fallback folder to the PATH.
    public static let pathLine = #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc"#

    /// The helper inside an app bundle.
    public static func helperPath(appBundle: String) -> String { appBundle + "/Contents/Helpers/" + CommandName.binary }

    /// Reads the entry at `path` itself. A link's target is only looked up to tell a working link from a
    /// broken one.
    public static func entry(at path: String, helper: String) -> Entry {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .none }
        guard (info.st_mode & S_IFMT) == S_IFLNK else { return .other }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return .other }
        if target == helper { return .ours }
        var resolved = stat()
        return stat(path, &resolved) == 0 ? .otherLink(target) : .dangling(target)
    }

    public static func isWritableFolder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            && access(path, W_OK) == 0
    }

    /// Our link in any candidate folder is reported first; otherwise the first writable system folder,
    /// else the fallback. An entry already at the chosen path stops it.
    public static func plan(
        helper: String, home: String, folders: [String] = Self.systemFolders,
        writable: (String) -> Bool = Self.isWritableFolder, entry: ((String) -> Entry)? = nil
    ) -> Plan {
        let look = entry ?? { Self.entry(at: $0, helper: helper) }
        let fallback = Self.fallbackFolder(home: home)
        for folder in folders + [fallback] {
            let link = folder + "/" + CommandName.binary
            if look(link) == .ours { return .installed(link: link) }
        }
        let folder = folders.first(where: writable)
        let chosen = folder ?? fallback
        let link = chosen + "/" + CommandName.binary
        let current = look(link)
        guard current == .none else { return .blocked(link: link, entry: current) }
        if folder != nil { return .install(link: link, createFolder: false, pathLine: nil) }
        let exists = FileManager.default.fileExists(atPath: fallback)
        guard !exists || writable(fallback) else { return .noFolder }
        return .install(link: link, createFolder: !exists, pathLine: Self.pathLine)
    }

    /// Our link as it is on disk now, nil when there is none. Settings asks this for its Remove button, so the
    /// button does not depend on what was pressed before.
    public static func installedLink(
        helper: String, home: String, folders: [String] = Self.systemFolders
    ) -> String? {
        guard case let .installed(link) = Self.plan(helper: helper, home: home, folders: folders) else { return nil }
        return link
    }

    public enum Outcome: Sendable, Equatable {
        case installed(link: String, pathLine: String?)
        case alreadyInstalled(link: String)
        case removed(link: String)
        case refused(String)

        public var message: String {
            switch self {
            case let .installed(link, pathLine):
                let base = "Installed at \(link)."
                return pathLine.map { base + " Add the folder to your PATH with: \($0)" } ?? base
            case let .alreadyInstalled(link): return "Installed at \(link)"
            case let .removed(link): return "Removed \(link)."
            case let .refused(text): return text
            }
        }
    }

    static func inTheWay(_ link: String, entry: Entry) -> String {
        let what: String
        switch entry {
        case let .otherLink(target): what = "a link to \(target)"
        case let .dangling(target): what = "a link to \(target), which is missing"
        default: what = "a file"
        }
        return "Not installed: \(link) is already there (\(what)). Nothing was changed."
    }

    /// Carries out the plan. Never replaces an entry; a link that appears in between stops it.
    public static func install(helper: String, home: String, folders: [String] = Self.systemFolders) -> Outcome {
        switch Self.plan(helper: helper, home: home, folders: folders) {
        case let .installed(link): return .alreadyInstalled(link: link)
        case let .blocked(link, entry): return .refused(Self.inTheWay(link, entry: entry))
        case .noFolder: return .refused("Not installed: no folder could be used. Nothing was changed.")
        case let .install(link, createFolder, pathLine):
            let folder = (link as NSString).deletingLastPathComponent
            if createFolder {
                do {
                    try FileManager.default.createDirectory(
                        atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                } catch {
                    return .refused("Not installed: \(folder) could not be made. Nothing was changed.")
                }
            }
            guard symlink(helper, link) == 0 else {
                let entry = Self.entry(at: link, helper: helper)
                if entry == .ours { return .alreadyInstalled(link: link) }
                return .refused(
                    entry == .none ? "Not installed: \(link) could not be made." : Self.inTheWay(link, entry: entry))
            }
            return .installed(link: link, pathLine: pathLine)
        }
    }

    /// Removes our link only. A name can change hands between a check and a delete, so the entry is first
    /// moved to a name only this call knows, checked there, and deleted only when it is ours. Anything else
    /// goes back, never over a newer entry. `afterCheck` lets a test change the entry at the worst moment.
    public static func remove(link: String, helper: String, afterCheck: () -> Void = {}) -> Outcome {
        let notOurs = "Not removed: \(link) is not Warm-up's link."
        guard Self.entry(at: link, helper: helper) == .ours else { return .refused(notOurs + " Nothing was changed.") }
        afterCheck()
        let folder = (link as NSString).deletingLastPathComponent
        let aside = folder + "/.\(CommandName.binary)-remove-\(UUID().uuidString)"
        guard Self.move(link, to: aside) else { return .refused("Not removed: \(link) could not be removed.") }
        let ours = Self.entry(at: aside, helper: helper) == .ours
        if ours, unlink(aside) == 0 { return .removed(link: link) }
        guard Self.move(aside, to: link) else { return .refused("\(notOurs) It is now at \(aside).") }
        return .refused(ours ? "Not removed: \(link) could not be removed." : notOurs + " Nothing was changed.")
    }

    /// Renames in one step and never replaces an entry already at `to`.
    static func move(_ from: String, to: String) -> Bool { renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 }
}
