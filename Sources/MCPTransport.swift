import Darwin
import Foundation

struct MCPFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

final class MCPLineReader {
    private let descriptor: Int32
    private var buffer = Data()
    private let limit: Int

    init(_ descriptor: Int32, limit: Int = 4 * 1024 * 1024) {
        self.descriptor = descriptor
        self.limit = limit
    }

    func next() throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        var scanned = 0
        while true {
            let start = buffer.index(buffer.startIndex, offsetBy: scanned)
            if let end = buffer[start...].firstIndex(of: 10) {
                guard buffer.distance(from: buffer.startIndex, to: end) <= limit else { throw MCPFailure("MCP 消息超过大小上限。") }
                let message = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                return message
            }
            guard buffer.count <= limit else { throw MCPFailure("MCP 消息超过大小上限。") }
            scanned = buffer.count
            let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 { buffer.append(contentsOf: chunk.prefix(count)); continue }
            if count < 0 && errno == EINTR { continue }
            if count == 0 && buffer.isEmpty { return nil }
            throw MCPFailure("MCP 连接已关闭或读取超时。")
        }
    }

    static func send(_ object: MapObject, to descriptor: Int32) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(descriptor, start + sent, bytes.count - sent)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw MCPFailure("MCP 连接已关闭或写入超时。") }
                sent += count
            }
        }
    }
}

private struct MCPSocket {
    let path: String

    init() throws {
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard size > 0 else { throw MCPFailure("无法找到用户的临时文件夹。") }
        var directory = [CChar](repeating: 0, count: size)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &directory, size) == size else {
            throw MCPFailure("无法获取本地 MCP 地址。")
        }
        var name = "mozhi-mcp-v2"
        #if MOZHI_VERIFY
        if let instance = ProcessInfo.processInfo.environment["MOZHI_MCP_TEST_INSTANCE"],
           !instance.isEmpty, instance.utf8.count <= 12,
           instance.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) {
            name = "mozhi-test-" + instance
        } else {
            name = "mozhi-test"
        }
        #endif
        let folder = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(name, isDirectory: true).path
        guard mkdir(folder, 0o700) == 0 || errno == EEXIST else { throw MCPFailure("无法创建墨枝的本地连接目录。") }
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw MCPFailure("墨枝的本地连接目录权限无效。")
        }
        path = folder + "/s"
    }

    func address() throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw MCPFailure("墨枝的本地连接路径过长。")
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        return address
    }

    static func configure(_ descriptor: Int32, timeout: Int = 30) {
        var flag: Int32 = 1
        var time = timeval(tv_sec: timeout, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag)))
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout.size(ofValue: time)))
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout.size(ofValue: time)))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    static func sameUser(_ descriptor: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 && user == geteuid()
    }

    func connect() throws -> Int32? {
        var target = try address()
        let length = socklen_t(target.sun_len)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw MCPFailure("无法打开本地 MCP 连接。") }
        Self.configure(descriptor)
        let status = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, length)
            }
        }
        if status == 0, Self.sameUser(descriptor) { return descriptor }
        let code = errno
        close(descriptor)
        if status != 0 && (code == ENOENT || code == ECONNREFUSED) { return nil }
        throw MCPFailure("无法连接同一用户下的墨枝进程。")
    }
}

final class MCPListener {
    typealias Handler = (MapObject, @escaping (MapObject) -> Void) -> Void
    private final class Reply: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var result: MapObject?

        func finish(_ result: MapObject) {
            self.result = result
            ready.signal()
        }

        func wait(until deadline: DispatchTime) -> MapObject? {
            guard ready.wait(timeout: deadline) == .success else { return nil }
            return result
        }
    }

    private var source: DispatchSourceRead?

    init(handler: @escaping Handler) throws {
        let endpoint = try MCPSocket()
        let lock = Darwin.open(endpoint.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw MCPFailure("无法锁定墨枝的本地连接。") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            throw MCPFailure("另一个墨枝窗口进程正在提供本地 MCP。")
        }
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        var bound = false
        var listening = false
        defer {
            if !listening {
                if bound { unlink(endpoint.path) }
                if server >= 0 { close(server) }
                close(lock)
            }
        }
        guard server >= 0 else { throw MCPFailure("无法创建墨枝的本地连接。") }
        MCPSocket.configure(server)
        var target = try endpoint.address()
        let length = socklen_t(target.sun_len)
        var old = stat()
        if lstat(endpoint.path, &old) == 0 {
            guard old.st_uid == geteuid(), old.st_mode & S_IFMT == S_IFSOCK,
                  unlink(endpoint.path) == 0 else { throw MCPFailure("墨枝的本地连接地址被占用。") }
        }
        let status = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, length)
            }
        }
        guard status == 0 else { throw MCPFailure("无法绑定墨枝的本地连接地址。") }
        bound = true
        guard chmod(endpoint.path, 0o600) == 0, listen(server, 8) == 0 else {
            throw MCPFailure("无法启动墨枝的本地连接。")
        }
        _ = fcntl(server, F_SETFL, O_NONBLOCK)
        listening = true
        let queue = DispatchQueue(label: "local.qingmo.mozhi.mcp")
        let source = DispatchSource.makeReadSource(fileDescriptor: server, queue: queue)
        source.setEventHandler {
            let client = accept(server, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            guard MCPSocket.sameUser(client) else { return }
            _ = fcntl(client, F_SETFL, 0)
            MCPSocket.configure(client, timeout: 25)
            guard let data = try? MCPLineReader(client).next(),
                  let request = (try? JSONSerialization.jsonObject(with: data)) as? MapObject else { return }
            let reply = Reply()
            let deadline = DispatchTime.now() + 23
            DispatchQueue.main.async {
                guard DispatchTime.now() < deadline else { return }
                handler(request, reply.finish)
            }
            if let response = reply.wait(until: deadline) { try? MCPLineReader.send(response, to: client) }
        }
        source.setCancelHandler {
            unlink(endpoint.path)
            close(server)
            close(lock)
        }
        self.source = source
        source.resume()
    }

    func stop() { source?.cancel(); source = nil }
    deinit { stop() }

    static func request(tool: MozhiMCPTool, arguments: MapObject) throws -> MapObject {
        let endpoint = try MCPSocket()
        let connected = try endpoint.connect()
        if connected == nil, tool == .list { return ["result": ["documents": [] as [MapObject]]] }
        guard let client = try connected ?? (tool.canStartApp ? launchAndConnect(endpoint) : nil) else {
            throw MCPFailure("墨枝当前没有后台会话。请先新建或打开一份导图。")
        }
        defer { close(client) }
        try MCPLineReader.send(["tool": tool.rawValue, "arguments": arguments], to: client)
        guard let data = try MCPLineReader(client, limit: 12 * 1024 * 1024).next(),
              let response = try JSONSerialization.jsonObject(with: data) as? MapObject else {
            throw MCPFailure("墨枝未返回操作结果。请先检查导图内容，再决定是否重试。")
        }
        return response
    }

    private static func launchAndConnect(_ endpoint: MCPSocket) throws -> Int32 {
        let lock = Darwin.open(endpoint.path + ".launch", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw MCPFailure("无法锁定墨枝的后台启动。") }
        defer { close(lock) }
        let deadline = DispatchTime.now() + 7
        var launched = false
        repeat {
            if let client = try endpoint.connect() { return client }
            if !launched, flock(lock, LOCK_EX | LOCK_NB) == 0 {
                if let client = try endpoint.connect() { return client }
                let launch = Process()
                launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                launch.arguments = ["-g", "-n", "-a", Bundle.main.bundleURL.path, "--args", "--mcp-app"]
                launch.standardInput = FileHandle.nullDevice
                launch.standardOutput = FileHandle.nullDevice
                launch.standardError = FileHandle.nullDevice
                try launch.run()
                launched = true
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while DispatchTime.now() < deadline
        throw MCPFailure("无法启动墨枝的后台连接。请检查 MCP 配置中的墨枝应用路径。")
    }
}
