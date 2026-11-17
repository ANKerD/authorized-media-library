import Foundation
import Network
import Darwin

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let parent = Int32(CommandLine.arguments[2])!
if getppid() != parent { exit(0) }
let queue = DispatchQueue(label: "bjorn.poc.network")
let monitor = NWPathMonitor()
let timer = DispatchSource.makeTimerSource(queue: queue)
let parentExit = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)

func writeState() {
    let path = monitor.currentPath
    let state: [String: Any] = [
        "blocked": path.status != .satisfied || path.isExpensive || path.isConstrained,
        "updated": Date().timeIntervalSince1970,
    ]
    if let data = try? JSONSerialization.data(withJSONObject: state) {
        try? data.write(to: destination, options: .atomic)
    }
}

monitor.pathUpdateHandler = { _ in writeState() }
monitor.start(queue: queue)
timer.schedule(deadline: .now(), repeating: 1)
timer.setEventHandler(handler: writeState)
parentExit.setEventHandler { exit(0) }
parentExit.resume()
timer.resume()
dispatchMain()
