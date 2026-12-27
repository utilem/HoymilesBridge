import SolarStore
import SolarUI
import SwiftUI

/// One everyday comparison of the lifetime yield, e.g. "≈ 3,800 km by electric car".
private struct Equivalent: Identifiable {
    let id: String
    let systemImage: String
    let text: Text
    /// The counted quantity; comparisons below 1 (e.g. 0.01 trees on a winter day) are left out.
    let magnitude: Double

    /// The figures are rough, so two significant digits are enough: 43,160 becomes 43,000.
    static func approximate(_ value: Double) -> String {
        "≈ " + value.formatted(.number.precision(.significantDigits(1...2)))
    }

    static func all(for equivalents: EnergyEquivalents) -> [Equivalent] {
        [
            Equivalent(id: "car", systemImage: "car.side",
                       text: Text("\(approximate(equivalents.electricCarKilometres)) km by electric car"),
                       magnitude: equivalents.electricCarKilometres),
            Equivalent(id: "phone", systemImage: "iphone",
                       text: Text("\(approximate(equivalents.phoneCharges)) iPhone charges"),
                       magnitude: equivalents.phoneCharges),
            Equivalent(id: "laundry", systemImage: "washer",
                       text: Text("\(approximate(equivalents.washingCycles)) loads of laundry at 40 °C"),
                       magnitude: equivalents.washingCycles),
            Equivalent(id: "kettle", systemImage: "cup.and.heat.waves",
                       text: Text("\(approximate(equivalents.kettleLitres)) litres of water boiled"),
                       magnitude: equivalents.kettleLitres),
            Equivalent(id: "household", systemImage: "house",
                       text: Text("\(equivalents.householdShare.formatted(.percent.precision(.fractionLength(0)))) of a two-person household's yearly use"),
                       magnitude: equivalents.householdShare * 100),
            Equivalent(id: "trees", systemImage: "tree",
                       text: Text("as much CO₂ as \(approximate(equivalents.treeYears)) trees bind in a year"),
                       magnitude: equivalents.treeYears),
        ]
        .filter { $0.magnitude >= 1 }
    }
}

private var currencyCode: String { ElectricityPrice.currencyCode }

/// Equivalent icons differ in width; a fixed frame keeps the texts aligned.
private func equivalentLabel(_ equivalent: Equivalent) -> some View {
    Label {
        equivalent.text
    } icon: {
        Image(systemName: equivalent.systemImage)
            .frame(width: 28)
    }
}

/// CO₂ and savings side by side, styled like the PV string tiles of the live section.
private struct ImpactFigures: View {
    let equivalents: EnergyEquivalents
    let price: Double

    var body: some View {
        Grid(horizontalSpacing: 16) {
            GridRow {
                figure(title: Text("CO₂ avoided"), systemImage: "leaf.fill", color: .green,
                       value: Equivalent.approximate(equivalents.co2Kilograms) + " kg",
                       detail: Text("German electricity mix"))
                if price > 0 {
                    figure(title: Text("Saved"), systemImage: "banknote.fill", color: .orange,
                           value: ElectricityPrice.formatted(savings: equivalents.savings(pricePerKWh: price)),
                           detail: Text("at \(price.formatted(.currency(code: currencyCode).precision(.fractionLength(2...6))))/kWh"))
                } else {
                    figure(title: Text("Saved"), systemImage: "banknote.fill", color: .orange,
                           value: "–", detail: Text("Enter price").foregroundStyle(.orange))
                }
            }
        }
        .monospacedDigit()
    }

    private func figure(title: Text, systemImage: String, color: Color, value: String, detail: Text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label { title } icon: { Image(systemName: systemImage).foregroundStyle(color) }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
            detail
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Which yield the impact figures are based on.
enum ImpactScope: String {
    case today, lifetime
}

/// Section for the Today view: the figures open `ImpactView`, tapping the comparison shows the next one.
struct ImpactSection: View {
    let todayKWh: Double
    /// `nil` until the inverter reported its lifetime energy; only today is offered then.
    let lifetimeKWh: Double?
    @AppStorage("impactScope") private var storedScope = ImpactScope.lifetime
    @AppStorage(ElectricityPrice.key) private var price = 0.0
    @State private var shown = Int.random(in: 0..<6)

    private var scope: ImpactScope { lifetimeKWh == nil ? .today : storedScope }

    var body: some View {
        let equivalents = EnergyEquivalents(kWh: scope == .today ? todayKWh : lifetimeKWh ?? 0)
        let all = Equivalent.all(for: equivalents)
        Section {
            NavigationLink {
                ImpactView(equivalents: equivalents, scope: scope)
            } label: {
                ImpactFigures(equivalents: equivalents, price: price)
                    .padding(.vertical, 4)
            }
            if !all.isEmpty {
                Button {
                    withAnimation { shown += 1 }
                } label: {
                    equivalentLabel(all[shown % all.count])
                        .id(shown)
                        .transition(.opacity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityHint(Text("Shows the next comparison"))
            }
        } header: {
            HStack {
                Text("Impact")
                Spacer()
                if lifetimeKWh != nil {
                    Picker("Period", selection: $storedScope.animation()) {
                        Text("Today").tag(ImpactScope.today)
                        Text("Total").tag(ImpactScope.lifetime)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .textCase(nil)
        } footer: {
            let energy = SolarFormat.format(equivalents.kWh, digits: scope == .today ? 2 : 1, unit: "kWh")
            if scope == .today {
                Text("Based on \(energy) today")
            } else {
                Text("Based on \(energy) lifetime yield")
            }
        }
        .task {
            // The price may have been entered on another device.
            if price == 0, let stored = ElectricityPrice.stored { price = stored }
        }
    }
}

/// All comparisons of the chosen yield, the electricity price and the sources.
struct ImpactView: View {
    let equivalents: EnergyEquivalents
    let scope: ImpactScope
    @AppStorage(ElectricityPrice.key) private var price = 0.0

    var body: some View {
        Form {
            Section {
                ImpactFigures(equivalents: equivalents, price: price)
                    .padding(.vertical, 4)
                LabeledContent(scope == .today ? "Today" : "Lifetime",
                               value: SolarFormat.format(equivalents.kWh, digits: scope == .today ? 2 : 1, unit: "kWh"))
                    .monospacedDigit()
            }
            Section {
                LabeledContent("Price per kWh") {
                    // Tariffs often have more than two decimals (e.g. 0.30537 €/kWh); the default currency style would round them.
                    TextField("Price per kWh", value: $price,
                              format: .currency(code: currencyCode).precision(.fractionLength(2...6)))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
            } header: {
                Text("Savings")
            } footer: {
                Text("Assumes that every kilowatt-hour replaces grid electricity, as with a meter that runs backwards. Feed-in without compensation saves less.")
            }
            Section {
                ForEach(Equivalent.all(for: equivalents)) { equivalent in
                    equivalentLabel(equivalent)
                }
            } header: {
                Text("That is about")
            } footer: {
                Text("Rough averages: CO₂ with the German electricity mix 2025 (Umweltbundesamt, 0.344 kg/kWh), a tree binds about 12.5 kg CO₂ a year, an electric car uses 17 kWh per 100 km, an iPhone charge 15 Wh, a 40 °C wash 0.9 kWh, a two-person household 2,500 kWh a year, boiling a litre of water 0.11 kWh.")
            }
            .monospacedDigit()
        }
        .navigationTitle("Impact")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: price) { _, newValue in
            ElectricityPrice.store(newValue)
        }
    }
}
