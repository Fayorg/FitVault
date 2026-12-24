import FitVaultLive
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

guard let options = WatchOptions(arguments: Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data("""
    Usage: fitvault-watch [--id UUID] [--name NAME] [--pair [--check-every SECONDS | --stay-connected [--pause-every SECONDS]]]
    Streams readings from a Bluetooth heart rate broadcast as JSON lines until standard input closes.
    With --pair, also reads more metrics from a paired Garmin watch, and reaches it without the broadcast while its phone is away:
      --check-every     connects for about a second at this interval, at least \(WatchSchedule.shortestCheckIn) (default 30)
      --stay-connected  keeps the connection
      --pause-every     lets go for \(WatchSchedule.pauseLength) seconds at this interval, at least \(WatchSchedule.shortestStay), so the phone can connect

    """.utf8))
    exit(64)
}

let monitor = WatchMonitor(options: options) { event in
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
