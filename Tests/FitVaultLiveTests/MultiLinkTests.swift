import Foundation
import Testing
@testable import FitVaultLive

@Suite("Multi-Link")
struct MultiLinkTests {
    let otherClient: [UInt8] = [0x01, 0, 0, 0, 0, 0, 0, 0]
    let ourClient: [UInt8] = [0x02, 0, 0, 0, 0, 0, 0, 0]

    @Test("Register and close requests use client 2")
    func requests() {
        #expect([UInt8](MultiLink.register(.stress)) == [0x00, 0x00] + ourClient + [0x0D, 0x00, 0x00])
        #expect([UInt8](MultiLink.close(.bodyBattery, handle: 0x2A)) == [0x00, 0x02] + ourClient + [0x14, 0x00, 0x2A])
    }

    @Test("A successful registration gives the handle")
    func registered() {
        let reply = Data([0x00, 0x01] + ourClient + [0x06, 0x00, 0x00, 0x31, 0x00, 0x00])
        #expect(MultiLink.Message(reply) == .registered(.heartRate, handle: 0x31))
    }

    @Test("A refused registration keeps its status")
    func refused() {
        let reply = Data([0x00, 0x01] + ourClient + [0x13, 0x00, 0x02])
        #expect(MultiLink.Message(reply) == .refused(service: 19, status: 2))
    }

    @Test("Replies for other clients are ignored")
    func otherClients() {
        let reply = Data([0x00, 0x01] + otherClient + [0x06, 0x00, 0x00, 0x31, 0x00])
        #expect(MultiLink.Message(reply) == .ignored)
    }

    @Test("Close replies give the handle")
    func closed() {
        let reply = Data([0x00, 0x03] + ourClient + [0x06, 0x00, 0x31, 0x00])
        #expect(MultiLink.Message(reply) == .closed(handle: 0x31))
    }

    @Test("Anything not starting with zero is data for a handle")
    func data() {
        #expect(MultiLink.Message(Data([0x31, 0x03, 0x50])) == .data(handle: 0x31, payload: [0x03, 0x50]))
        #expect(MultiLink.Message(Data()) == .ignored)
    }

    @Test("Payloads become readings", arguments: [
        (MultiLink.Service.heartRate, [UInt8]([0x03, 0x50, 0x30, 0xFF, 0xFF]), [WatchReading(.heartRate, 80), WatchReading(.restingHeartRate, 48)]),
        (.steps, [0x10, 0x27, 0, 0, 0x70, 0x17, 0, 0], [WatchReading(.steps, 10_000), WatchReading(.stepGoal, 6_000)]),
        (.calories, [0xD0, 0x07, 0, 0, 0xC8, 0, 0, 0], [WatchReading(.calories, 2_000), WatchReading(.activeCalories, 200)]),
        (.floors, [0x07, 0x00, 0x02, 0x00, 0x0A, 0x00], [WatchReading(.floorsClimbed, 7)]),
        (.stress, [0x21, 0x00, 0x10, 0x00], [WatchReading(.stress, 33)]),
        (.bodyBattery, [0x4B], [WatchReading(.bodyBattery, 75)]),
        (.respiration, [0x11], [WatchReading(.respiration, 17)]),
    ])
    func readings(service: MultiLink.Service, payload: [UInt8], expected: [WatchReading]) {
        #expect(MultiLink.readings(service, payload: payload) == expected)
    }

    @Test("Unavailable values are dropped", arguments: [
        (MultiLink.Service.heartRate, [UInt8]([0x03, 0xFF, 0xFF])),
        (.stress, [0xFF, 0xFF, 0x00, 0x00]),
        (.bodyBattery, [0x7F]),
        (.respiration, [0xFE]),
        (.steps, [0x01]),
    ])
    func unavailable(service: MultiLink.Service, payload: [UInt8]) {
        #expect(MultiLink.readings(service, payload: payload).isEmpty)
    }
}
