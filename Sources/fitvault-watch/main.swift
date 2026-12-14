import FitVaultLive
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var identifier: UUID?
var name: String?
var pairing = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--id":
        identifier = arguments.next().flatMap(UUID.init(uuidString:))
    case "--name":
        name = arguments.next()
    case "--pair":
        pairing = true
    default:
        FileHandle.standardError.write(Data("""
        Usage: fitvault-watch [--id UUID] [--name NAME] [--pair]
        Streams readings from a Bluetooth heart rate broadcast as JSON lines until standard input closes.
        With --pair, also reads more metrics from a paired Garmin watch, and briefly every 30 seconds while its phone is away.

        """.utf8))
        exit(64)
    }
}

let monitor = WatchMonitor(identifier: identifier, name: name, pairing: pairing) { event in
    if let line = try? event.line() {
        print(line)
    }
}
monitor.start()

Thread.detachNewThread {
    while readLine() != nil {}
    exit(0)
}

RunLoop.main.run()
