import Foundation
import FlyingFox
import FlyingSocks
import Darwin

@MainActor final class AirPlayFileServer {
    private var task: Task<Void, Error>?

    func stop() {
        task?.cancel()
        task = nil
    }

    func serve(_ file: URL) async throws -> URL {
        guard file.isFileURL, FileManager.default.isReadableFile(atPath: file.path),
              let address = Self.wifiAddress() else { throw URLError(.notConnectedToInternet) }
        let server = HTTPServer(address: try .inet(ip4: address, port: 0))
        let path = "/\(UUID().uuidString)/media.\(file.pathExtension)"
        let handler = FileHTTPHandler(path: file, contentType: file.pathExtension == "m4a" ? "audio/mp4" : "video/mp4")
        await server.appendRoute(HTTPRoute("GET,HEAD \(path)")) { request in
            let response = try await handler.handleRequest(request)
            print("Bjorn AirPlay HTTP: \(request.method) range=\(request.headers[.range] ?? "none") status=\(response.statusCode)")
            return response
        }
        let next = Task { try await server.run() }
        do {
            try await server.waitUntilListening()
            try Task.checkCancellation()
            guard let listening = await server.listeningAddress,
                  case .ip4(_, let port) = listening else { throw URLError(.cannotConnectToHost) }
            stop()
            task = next
            print("Bjorn AirPlay HTTP: listening on \(address):\(port)")
            return URL(string: "http://\(address):\(port)\(path)")!
        } catch {
            next.cancel()
            throw error
        }
    }

    private static func wifiAddress() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }
        var current = interfaces
        while let interface = current {
            defer { current = interface.pointee.ifa_next }
            guard String(cString: interface.pointee.ifa_name) == "en0",
                  let address = interface.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(cString: host)
        }
        return nil
    }

    deinit { task?.cancel() }
}
