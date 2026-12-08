import Foundation
import HoymilesKit

// Usage:
//   swift run hoymiles <dtu-ip>                one reading
//   swift run hoymiles <dtu-ip> --watch        every 35 s until Ctrl-C
//   swift run hoymiles <dtu-ip> --watch 60
//   swift run hoymiles <dtu-ip> info           serial numbers and firmware versions
//   swift run hoymiles <dtu-ip> history        today's power curve
//   swift run hoymiles <dtu-ip> history 2      passes requested_day = 2 (last 2 days + today)
//   swift run hoymiles <dtu-ip> history 2 --pages  raw header of every page

let arguments = Array(CommandLine.arguments.dropFirst())

guard let host = arguments.first, !host.hasPrefix("-") else {
    print("Usage: hoymiles <DTU IP address> [--watch [seconds] | info | history [requested day] [--pages]]")
    exit(64)
}

let client = DTUClient(host: host)

func showHistory(_ history: HistPower) {
    let samples = history.samples
    print("── Power curve  inverter \(history.serialNumber) ─────────────────────")
    if let first = samples.first, let last = samples.last {
        print("Range             \(first.date.formatted(date: .abbreviated, time: .shortened))"
              + " – \(last.date.formatted(date: .omitted, time: .shortened))")
    }
    print("Samples           \(samples.count) × \(history.stepTime) s  (\(history.pageCount) page(s))")
    print(String(format: "Current power     %7.1f W", history.relativePower))
    print(String(format: "Peak power        %7.1f W", samples.map(\.power).max() ?? 0))
    print(String(format: "Yield today       %7ld Wh", Int(history.dailyEnergy)))
    print(String(format: "Yield total       %7.1f kWh", Double(history.totalEnergy) / 1000))
    let powerSum = samples.map(\.power).reduce(0, +)
    print(String(format: "Integrated        %7.0f Wh at %d s, %.0f Wh at 30 s",
                 powerSum * Double(history.stepTime) / 3600, Int(history.stepTime), powerSum * 30 / 3600))
    print()
    for sample in samples {
        print(sample.date.formatted(date: .omitted, time: .shortened) + String(format: "  %7.1f W", sample.power))
    }
}

func showPages(requestedDay: UInt32) async throws {
    var page: Int32 = 0
    var pageCount: Int32 = 1
    while page < pageCount {
        let result = try await client.histPowerPage(page, requestedDay: requestedDay)
        pageCount = result.pageCount
        let raw = result.powerArrayRaw
        let peak = raw.enumerated().max { $0.element < $1.element }
        print("Page \(result.page)/\(result.pageCount): \(raw.count) values"
              + "  absoluteStart \(result.absoluteStart)  startTime \(result.startTime)"
              + "  longTermStart \(result.longTermStart)  stepTime \(result.stepTime)"
              + "  requestTime \(result.requestTime)  offset \(result.offset)")
        print("  first \(raw.prefix(5).map(String.init))  last \(raw.suffix(5).map(String.init))"
              + "  peak \(peak.map { "\($0.element) @ index \($0.offset)" } ?? "–")")
        page += 1
    }
}

func showInformation(_ info: DeviceInformation) {
    print("── Device information ─────────────────────")
    print("DTU serial        \(info.dtuSerialNumber)")
    print("DTU firmware      \(info.dtu.softwareVersion)  hardware \(info.dtu.hardwareVersion)")
    print("Devices           \(info.deviceCount) inverter(s), \(info.pvCount) PV port(s)")
    for inverter in info.inverters {
        print("Inverter serial   \(inverter.serialNumberHex)  (\(inverter.serialNumber))")
        print("Inverter firmware \(inverter.softwareVersion)  hardware \(inverter.hardwareVersion)"
              + "  bootloader \(inverter.bootloaderVersionRaw)")
        print("Grid profile      code \(inverter.gridProfileCode)  version \(inverter.gridProfileVersion)")
    }
}

if arguments.dropFirst().first == "info" {
    do {
        showInformation(try await client.information())
        exit(0)
    } catch {
        print("Error: \(error)")
        exit(1)
    }
}

if arguments.dropFirst().first == "history" {
    let requestedDay = arguments.dropFirst(2).first.flatMap { UInt32($0) } ?? 0
    if arguments.contains("--pages") {
        do {
            try await showPages(requestedDay: requestedDay)
            exit(0)
        } catch {
            print("Error: \(error)")
            exit(1)
        }
    }
    do {
        showHistory(try await client.histPower(requestedDay: requestedDay))
        exit(0)
    } catch {
        print("Error: \(error)")
        exit(1)
    }
}

var watchInterval: Int?
if let index = arguments.firstIndex(of: "--watch") {
    let next = arguments.indices.contains(index + 1) ? Int(arguments[index + 1]) : nil
    watchInterval = max(next ?? 35, 30) // the firmware dislikes faster polling
}

func show(_ data: RealDataNew) {
    let time = Date().formatted(date: .omitted, time: .standard)
    print("── \(time)  DTU \(data.deviceSerialNumber) ─────────────────────")
    print(String(format: "Total power       %7.1f W", data.power))
    print(String(format: "Yield today       %7ld Wh", Int(data.dtuDailyEnergy)))

    for inverter in data.inverters {
        print(String(format: "Grid              %7.1f V  %5.2f Hz  %4.2f A  cos φ %.3f",
                     inverter.voltage, inverter.frequency, inverter.current, inverter.powerFactor))
        print(String(format: "Temperature       %7.1f °C", inverter.temperature))
    }

    for pv in data.pvPorts.sorted(by: { $0.port < $1.port }) {
        print(String(format: "Panel %d           %7.1f W  %5.1f V  %4.2f A  today %4d Wh  total %7.1f kWh",
                     pv.port, pv.power, pv.voltage, pv.current,
                     pv.energyDaily, Double(pv.energyTotal) / 1000))
    }
}

repeat {
    do {
        show(try await client.realData())
    } catch {
        print("Error: \(error)")
        if watchInterval == nil { exit(1) }
    }
    if let seconds = watchInterval {
        try await Task.sleep(for: .seconds(seconds))
    }
} while watchInterval != nil
