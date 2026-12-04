import Foundation
import os

let log = AppLog(logger: Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.put", category: "app"))

struct AppLog: Sendable {
    let logger: Logger

    func verbose(_ message: @autoclosure () -> Any) { write(.debug, message) }
    func debug(_ message: @autoclosure () -> Any) { write(.debug, message) }
    func info(_ message: @autoclosure () -> Any) { write(.info, message) }
    func warning(_ message: @autoclosure () -> Any) { write(.default, message) }
    func error(_ message: @autoclosure () -> Any) { write(.error, message) }

    private func write(_ level: OSLogType, _ message: () -> Any) {
        withoutActuallyEscaping(message) { message in
            logger.log(level: level, "\(String(describing: message()), privacy: .private)")
        }
    }
}
