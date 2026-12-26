import Darwin
import Foundation

/// Operations anchored to directories opened without following symbolic links.
enum RunnerDirectoryFiles {
    static func openDirectory(_ url: URL) -> Int32 {
        let path = url.path(percentEncoded: false)
        guard url.isFileURL, path.hasPrefix("/") else { return -1 }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        for component in path.split(separator: "/") {
            guard component != ".", component != ".." else { close(fd); return -1 }
            let child = openChild(String(component), in: fd)
            close(fd)
            guard child >= 0 else { return -1 }
            fd = child
        }
        return fd
    }

    static func openChild(_ name: String, in directory: Int32) -> Int32 {
        openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    static func info(_ name: String, in directory: Int32) -> stat? {
        var info = stat()
        return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
    }

    static func info(of directory: Int32) -> stat? {
        var info = stat()
        return fstat(directory, &info) == 0 ? info : nil
    }

    static func names(in directory: Int32) throws -> [String] {
        let fd = openChild(".", in: directory)
        guard fd >= 0 else { throw fileError() }
        guard let stream = fdopendir(fd) else {
            let error = fileError()
            close(fd)
            throw error
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw fileError() }
                return names
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    @discardableResult
    static func remove(_ name: String, in parent: Int32, expected: stat) throws -> Bool {
        guard sameFile(info(name, in: parent), as: expected) else { return false }
        let isDirectory = expected.st_mode & S_IFMT == S_IFDIR
        if isDirectory {
            let directory = openChild(name, in: parent)
            guard directory >= 0 else { return false }
            defer { close(directory) }
            guard sameFile(info(of: directory), as: expected) else { return false }
            for child in try names(in: directory) {
                guard let info = info(child, in: directory) else { continue }
                // Another device means a mounted volume. Its files are not ours to delete.
                guard info.st_dev == expected.st_dev else { throw POSIXError(.EXDEV) }
                try remove(child, in: directory, expected: info)
            }
        }
        guard sameFile(info(name, in: parent), as: expected) else { return false }
        guard unlinkat(parent, name, isDirectory ? AT_REMOVEDIR : 0) == 0 else { throw fileError() }
        return true
    }

    static func sameFile(_ info: stat?, as expected: stat) -> Bool {
        info?.st_ino == expected.st_ino && info?.st_dev == expected.st_dev
    }

    private static func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
