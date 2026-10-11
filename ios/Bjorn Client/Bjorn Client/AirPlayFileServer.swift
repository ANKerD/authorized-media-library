import Foundation
import FlyingFox
import FlyingSocks
import Darwin

@MainActor final class AirPlayFileServer {
    private var task: Task<Void, Error>?
    private var speedStream: AirPlaySpeedStream?

    func stop() {
        task?.cancel()
        task = nil
        if let speedStream { Task { await speedStream.stop() } }
        speedStream = nil
    }

    func update(position: Double) {
        if let speedStream { Task { await speedStream.update(position: position) } }
    }

    func serve(_ stream: AirPlaySpeedStream) async throws -> URL {
        guard let address = Self.wifiAddress() else { throw URLError(.notConnectedToInternet) }
        let server = HTTPServer(address: try .inet(ip4: address, port: 0))
        let root = "/\(UUID().uuidString)"
        await server.appendRoute(HTTPRoute("GET,HEAD \(root)/media.m3u8")) { request in
            let data = await stream.masterPlaylist()
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "application/vnd.apple.mpegurl", .contentLength: String(data.count)]), body: request.method == .HEAD ? Data() : data)
        }
        await server.appendRoute(HTTPRoute("GET,HEAD \(root)/:rendition/media.m3u8")) { request in
            guard let rendition = request.routeParameters["rendition"], let data = try? await stream.playlist(rendition) else { return HTTPResponse(statusCode: .notFound) }
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "application/vnd.apple.mpegurl", .contentLength: String(data.count)]), body: request.method == .HEAD ? Data() : data)
        }
        await server.appendRoute(HTTPRoute("GET,HEAD \(root)/:rendition/:kind/:file")) { request in
            guard let kind = request.routeParameters["kind"], ["init", "segment"].contains(kind),
                  let rendition = request.routeParameters["rendition"],
                  let file = request.routeParameters["file"], let name = file.split(separator: ".").first, let index = Int(name) else { return HTTPResponse(statusCode: .notFound) }
            do {
                let data = try await stream.segment(index, rendition: rendition, initialization: kind == "init")
                return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: rendition.hasPrefix("text") ? "text/vtt" : "video/mp4", .contentLength: String(data.count)]), body: request.method == .HEAD ? Data() : data)
            } catch {
                print("Bjorn AirPlay segment failed: \(index) \(error)")
                return HTTPResponse(statusCode: .serviceUnavailable)
            }
        }
        let url = try await listen(server, address: address, path: root + "/media.m3u8")
        speedStream = stream
        return url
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
        return try await listen(server, address: address, path: path)
    }

    private func listen(_ server: HTTPServer, address: String, path: String) async throws -> URL {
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
