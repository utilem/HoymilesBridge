import Foundation
import Testing
@testable import HoymilesKit

// The hex test vectors below were generated with the Python library
// hoymiles-wifi 0.7.4, so these tests check byte-for-byte compatibility.
// The response vector contains the real values read from Uwe's HMS-W-2T.

private func bytes(_ hex: String) -> [UInt8] {
    var result: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        result.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return result
}

@Test func crc16ModbusCheckValue() {
    #expect(CRC16.modbus(Array("123456789".utf8)) == 0x4B37)
}

@Test func requestMatchesPythonLibrary() {
    var request = RealDataNewRequest(date: Date(timeIntervalSince1970: 1_795_873_200))
    request.timeString = "2026-11-28 14:40:00" // independent of the test machine's time zone
    let frame = Frame.encode(command: Command.realDataNew.rawValue, sequence: 1, payload: request.serialized())
    #expect(Array(frame) == bytes("484da31100013e4e00290a13323032362d31312d32382031343a34303a30302080e10128b0b3abd806"))
}

@Test func secondPageRequestMatchesPythonLibrary() {
    var request = RealDataNewRequest(date: Date(timeIntervalSince1970: 1_795_873_200), page: 1)
    request.timeString = "2026-11-28 14:40:00"
    let frame = Frame.encode(command: Command.realDataNew.rawValue, sequence: 2, payload: request.serialized())
    #expect(Array(frame) == bytes("484da31100027e23002b0a13323032362d31312d32382031343a34303a303010012080e10128b0b3abd806"))
}

private let responseHex =
    "484da2110001bb16008e0a0c343134333933333235383031109eb401180128014a270881b0c999a98205100118851220892728a2033812"
    + "40e707483e500258d8526001a001a280e4015a1e0881b0c999a98205100118ca02204328de0130e0b014388101408080a4185a1d0881"
    + "b0c999a98205100218cb02204228dc0130a18713387b408080801860a20368fc01"

@Test func decodesRealDataResponse() throws {
    let frame = try Frame.decode(bytes(responseHex))
    #expect(frame.command == 0xA211)
    #expect(Frame.announcedLength(bytes(responseHex)) == 142)

    let data = try RealDataNew(protobuf: frame.payload)
    #expect(data.deviceSerialNumber == "414393325801")
    #expect(data.pageCount == 1)
    #expect(data.power == 41.8)
    #expect(data.dtuDailyEnergy == 252)

    let inverter = try #require(data.inverters.first)
    #expect(inverter.serialNumber == 22_070_011_516_929)
    #expect(inverter.voltage == 230.9)
    #expect(inverter.frequency == 50.01)
    #expect(inverter.activePower == 41.8)
    #expect(inverter.temperature == 6.2)

    #expect(data.pvPorts.count == 2)
    let panel1 = data.pvPorts[0]
    #expect(panel1.port == 1)
    #expect(panel1.voltage == 33.0)
    #expect(panel1.current == 0.67)
    #expect(panel1.power == 22.2)
    #expect(panel1.energyDaily == 129)
    #expect(panel1.energyTotal == 333_920)
}

@Test func rejectsCorruptedFrame() {
    var corrupted = bytes(responseHex)
    corrupted[20] ^= 0xFF
    #expect(throws: FrameError.self) { try Frame.decode(corrupted) }
}

@Test func histPowerRequestMatchesPythonLibrary() {
    let date = Date(timeIntervalSince1970: 1_795_873_200)
    let first = Frame.encode(command: Command.appGetHistPower.rawValue, sequence: 1,
                             payload: HistPowerRequest(date: date).serialized())
    #expect(Array(first) == bytes("484da3150001740000141080e10118b0b3abd806"))

    let second = Frame.encode(command: Command.appGetHistPower.rawValue, sequence: 2,
                              payload: HistPowerRequest(date: date, page: 1).serialized())
    #expect(Array(second) == bytes("484da315000252f1001608011080e10118b0b3abd806"))
}

// Synthetic response serialized by the Python protobuf classes
// (power_array is packed, as proto3 does by default).
private let histPowerPayloadHex =
    "08e9b191de870c10012080e10128b0b3abd80630e0dba9d80640e0dba9d806483c50a20358c0e12860fc016a06000fe601a203"

@Test func decodesHistPowerResponse() throws {
    let history = try HistPower(protobuf: bytes(histPowerPayloadHex))
    #expect(history.serialNumber == 414_393_325_801)
    #expect(history.pageCount == 1)
    #expect(history.requestTime == 1_795_873_200)
    #expect(history.absoluteStart == 1_795_845_600)
    #expect(history.stepTime == 60)
    #expect(history.relativePower == 41.8)
    #expect(history.dailyEnergy == 252)
    #expect(history.totalEnergy == 667_840)
    #expect(history.powerArrayRaw == [0, 15, 230, 418])

    let samples = history.samples
    let start = Date(timeIntervalSince1970: 1_795_845_600)
    #expect(samples.map(\.date) == (0..<4).map { start.addingTimeInterval(Double($0) * 60) })
    #expect(samples.map(\.power) == [0, 1.5, 23, 41.8])
}

@Test func decodesUnpackedRepeatedInt32() throws {
    // Same values as separate varint fields 13 instead of one packed field.
    let history = try HistPower(protobuf: bytes("6800680f68e60168a203"))
    #expect(history.powerArrayRaw == [0, 15, 230, 418])
}

@Test func histPowerMergeAppendsCurveAndKeepsTimeAxis() throws {
    var first = try HistPower(protobuf: bytes(histPowerPayloadHex))
    var second = first
    second.absoluteStart = 0
    second.powerArrayRaw = [500]
    first.merge(second)
    #expect(first.powerArrayRaw == [0, 15, 230, 418, 500])
    #expect(first.samples.last?.date == Date(timeIntervalSince1970: 1_795_845_600 + 4 * 60))
}

@Test func informationRequestMatchesPythonLibrary() {
    var request = InformationRequest(date: Date(timeIntervalSince1970: 1_795_873_200))
    request.timeString = "2026-11-28 14:40:00"
    #expect(Array(request.serialized()) == bytes("0a13323032362d31312d32382031343a34303a30301080e10128b0b3abd806"))
}

// Synthetic response serialized by the Python protobuf classes, with the
// version numbers behind the strings hoymiles-wifi printed for the real device.
private let informationPayloadHex =
    "0a0c34313433393333323538303110b0b3abd806180120022801420a080110850218800248185a1308021081b0c999a9820518d20920984e308002"

@Test func decodesInformationResponse() throws {
    let info = try DeviceInformation(protobuf: bytes(informationPayloadHex))
    #expect(info.dtuSerialNumber == "414393325801")
    #expect(info.timestamp == 1_795_873_200)
    #expect(info.deviceCount == 1)
    #expect(info.pvCount == 2)
    #expect(info.dtu.softwareVersion == "V00.01.05")
    #expect(info.dtu.hardwareVersion == "H00.01.00")

    let inverter = try #require(info.inverters.first)
    #expect(info.inverters.count == 1)
    #expect(inverter.serialNumber == 22_070_011_516_929)
    #expect(inverter.serialNumberHex == "141293325801")
    #expect(inverter.bootloaderVersionRaw == 1234)
    #expect(inverter.softwareVersion == "V01.00.08")
    #expect(inverter.hardwareVersion == "H00.04.00")
}

@Test func versionStringsMatchPythonLibrary() {
    #expect(HoymilesVersion.dtu(0x1_2345) == "18.03.69")
    #expect(HoymilesVersion.inverterHardware(2048 + 5 * 64 + 7) == "01.05.07")
    #expect(HoymilesVersion.inverterSoftware(20_315) == "02.03.15")
}

@Test func pollingScheduleGoesOfflineAfterRepeatedFailures() {
    var schedule = PollingSchedule(interval: .seconds(35), offlineInterval: .seconds(300), failuresUntilOffline: 3)
    #expect(schedule.nextDelay == .seconds(35))

    let results = (0..<4).map { _ in schedule.recordFailure() }
    // Going offline is reported exactly once, on the third failure.
    #expect(results == [false, false, true, false])
    #expect(schedule.isOffline)
    #expect(schedule.nextDelay == .seconds(300))

    schedule.recordSuccess()
    #expect(!schedule.isOffline)
    #expect(schedule.nextDelay == .seconds(35))
}

@Test func configRequestMatchesPythonLibrary() {
    let request = ConfigRequest(date: Date(timeIntervalSince1970: 1_795_873_200))
    let frame = Frame.encode(command: Command.getConfig.rawValue, sequence: 1, payload: request.serialized())
    #expect(Array(frame) == bytes("484da3090001438100140880e10110b0b3abd806"))
}

// Synthetic GetConfig response serialized by the Python protobuf classes
// (made-up SSIDs, passwords and addresses; negative RSSI included).
private let configPayloadHex =
    "0880e10110b0b3abd80618d209200528a00640014806500f58c3ffffffffffffffff0160e14e6a05636d6e65748201064f6c644e6574"
    + "8a01096f6c647365637265749201136461746165752e686f796d696c65732e636f6d980101a2010c343134333933333235383031a801"
    + "02b00124b8016fc00128c80101d00101d801c001e001a801e801b201f00128f801ff018002ff018802ff019802c001a002a801a802b2"
    + "01b00201ba020178c2020361706eca020561706e7077d00201d80203e002c001e802a801f002b201f802018003c0018803a8019003b2"
    + "01980329a00302a80303b00324b8036fc00328c8030ad0030bd8030ce20304696d6569ea031244545542492d343134333933333235"
    + "383031f20306617070617373"

@Test func decodesConfigResponse() throws {
    let config = try DTUConfiguration(protobuf: bytes(configPayloadHex))
    #expect(config.networkMode == .wifi)
    #expect(config.wifiSSID == "OldNet")
    #expect(config.wifiRSSI == -61)
    #expect(config.dhcpEnabled)
    #expect(config.ipAddress == "192.168.178.40")
    #expect(config.subnetMask == "255.255.255.0")
    #expect(config.defaultGateway == "192.168.178.1")
    #expect(config.wifiIPAddress == "192.168.178.41")
    #expect(config.macAddress == "24:6F:28:01:02:03")
    #expect(config.wifiMACAddress == "24:6F:28:0A:0B:0C")
    #expect(config.serverDomainName == "dataeu.hoymiles.com")
    #expect(config.serverPort == 10081)
    #expect(config.dtuSerialNumber == "414393325801")
    #expect(config.accessPointSSID == "DTUBI-414393325801")
}

@Test func setWiFiRequestMatchesPythonLibrary() throws {
    let config = try DTUConfiguration(protobuf: bytes(configPayloadHex))
        .joiningWiFi(ssid: "MyHome", password: "pä55 word", accessPointPassword: "appass")
    let request = SetConfigRequest(configuration: config, date: Date(timeIntervalSince1970: 1_795_873_200))
    let frame = Frame.encode(command: Command.setConfig.rawValue, sequence: 2, payload: request.serialized())
    #expect(Array(frame) == bytes(
        "484da310000253cb00ef0880e10110b0b3abd80618d209200528a00640014806500f58e14e6205636d6e65747a064d79486f6d65"
        + "82010a70c3a4353520776f72648a01136461746165752e686f796d696c65732e636f6d9001019a010c34313433393333323538"
        + "3031a00102a80124b0016fb80128c00101c80101d001c001d801a801e001b201e80128f001ff01f801ff018002ff019002c00198"
        + "02a801a002b201a80201b2020361706eba020561706e7077c00201c80203d002c001d802a801e002b201e80201f00202f80203"
        + "82031244545542492d3431343339333332353830318a0306617070617373900301"))
}

@Test func setWiFiWritesGivenAccessPointPasswordNotTheReadOne() throws {
    let config = try DTUConfiguration(protobuf: bytes(configPayloadHex))
    #expect(config.secrets.accessPointPassword == Array("appass".utf8))
    let joined = config.joiningWiFi(ssid: "MyHome", password: "secret", accessPointPassword: "label123")
    #expect(joined.secrets.accessPointPassword == Array("label123".utf8))
}

@Test func decodesSetConfigResult() throws {
    #expect(try SetConfigResult(protobuf: bytes("0880e10110b1b3abd806")).errorCode == 0)
    #expect(try SetConfigResult(protobuf: bytes("0880e10110b1b3abd8061803")).errorCode == 3)
}
