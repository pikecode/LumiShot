import Foundation
import Darwin

/// 先写到同一目录中的独立文件，编码完成后再确定最终名称。
public struct CaptureOutput: Sendable {
    private let preferredURL: URL
    public let workingURL: URL

    public init(to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        preferredURL = url
        workingURL = dir.appendingPathComponent("LumiShot_\(UUID().uuidString)").appendingPathExtension(url.pathExtension)
    }

    public func finish() throws -> URL {
        var destination = preferredURL
        var index = 0
        // 排他改名使并发写入也不会覆盖先完成的文件。
        while renamex_np(workingURL.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == ENOTSUP { return workingURL }
            guard code == EEXIST else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            index += 1
            let stem = preferredURL.deletingPathExtension().lastPathComponent
            destination = preferredURL.deletingLastPathComponent()
                .appendingPathComponent("\(stem)_\(index)").appendingPathExtension(preferredURL.pathExtension)
        }
        return destination
    }

    public static func write(_ data: Data, to url: URL) throws -> URL {
        let output = try CaptureOutput(to: url)
        try data.write(to: output.workingURL, options: .withoutOverwriting)
        do {
            return try output.finish()
        } catch {
            try? FileManager.default.removeItem(at: output.workingURL)
            throw error
        }
    }
}
