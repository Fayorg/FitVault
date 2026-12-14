import FitVaultLive
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var identifier: UUID?
var name: String?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--id":
        identifier = arguments.next().flatMap(UUID.init(uuidString:))
    case "--name":
        name = arguments.next()
    default:
        FileHandle.standardError.write(Data("Usage: fitvault-watch [--id UUID] [--name NAME]\nStreams heart rate from a Bluetooth heart rate broadcast as JSON lines until standard input closes.\n".utf8))
        exit(64)
    }
}

let monitor = HeartRateMonitor(identifier: identifier, name: name) { event in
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
