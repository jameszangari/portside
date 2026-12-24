import Foundation
import os.log

/// Daily reference rates from the European Central Bank, for `100 usd in
/// eur`. The request carries nothing about you or what you typed: the whole
/// table is fetched and the sum is done here.
@MainActor
final class CurrencyRates {
    struct Table: Codable, Equatable, Sendable {
        /// The bank's date, "2026-12-23".
        var date: String
        /// Units per euro.
        var perEuro: [String: Double]
        var fetched: Date
    }

    static let source = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
    static let maxAge: TimeInterval = 12 * 3600

    private(set) var table: Table?
    var isActive = false
    private var fetching = false
    private let url: URL?
    private let fetch: @Sendable () async -> Data?
    private let now: () -> Date
    private let logger = Logger(subsystem: "com.james.portside", category: "CommandCenter")

    init(url: URL?, fetch: @escaping @Sendable () async -> Data? = { await CurrencyRates.download() }, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.fetch = fetch
        self.now = now
        if let url, let data = try? Data(contentsOf: url) { table = try? JSONDecoder().decode(Table.self, from: data) }
    }

    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.james.portside").appendingPathComponent("currency-rates.json")
    }

    nonisolated static func download() async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: source), (response as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000 else { return nil }
        return data
    }

    /// Fetches when on and the table is old. Called when the panel opens.
    func refreshIfOld(changed: @escaping @MainActor () -> Void = {}) {
        guard isActive, !fetching else { return }
        if let table, now().timeIntervalSince(table.fetched) < Self.maxAge { return }
        fetching = true
        Task { [weak self, fetch] in
            let data = await fetch()
            guard let self else { return }
            self.fetching = false
            guard self.isActive, let data, let table = Self.parse(data, fetched: self.now()) else { return }
            self.table = table
            self.save()
            changed()
        }
    }

    nonisolated static func parse(_ data: Data, fetched: Date) -> Table? {
        let text = String(decoding: data, as: UTF8.self)
        var rates = ["EUR": 1.0]
        for match in text.matches(of: #/currency=['"]([A-Z]{3})['"]\s+rate=['"]([0-9.]+)['"]/#) {
            if let rate = Double(match.output.2), rate > 0 { rates[String(match.output.1)] = rate }
        }
        guard rates.count > 1, let date = text.firstMatch(of: #/time=['"](\d{4}-\d{2}-\d{2})['"]/#)?.output.1 else { return nil }
        return Table(date: String(date), perEuro: rates, fetched: fetched)
    }

    func rate(_ from: String, _ to: String) -> Result<Double, CommandFailure> {
        guard isActive else { return .failure(CommandFailure(reason: "Turn on Currency Rates in Settings > Command Center.")) }
        guard let table else { return .failure(CommandFailure(reason: "Rates have not arrived yet. Check your connection.")) }
        guard let source = table.perEuro[from], let target = table.perEuro[to] else { return .failure(CommandFailure(reason: "There is no rate for that currency.")) }
        return .success(target / source)
    }

    private func save() {
        guard let url, let table else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(table).write(to: url, options: .atomic)
        } catch {
            logger.error("currency rates not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The optional `currencyRates` module. Off by default: it uses the network.
@MainActor
final class CurrencyRatesModule: PortsideModule {
    static let moduleID = ModuleID("currencyRates")!

    let id = CurrencyRatesModule.moduleID
    let title = "Currency Rates"
    let summary = "Convert money: 100 usd in eur. Gets the day's rates from the European Central Bank."
    let fallback = "Lengths, weights, temperatures and the rest convert without it."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID)]
    private let rates: CurrencyRates

    init(rates: CurrencyRates) { self.rates = rates }

    func start(_ context: ModuleContext) throws {
        rates.isActive = true
        rates.refreshIfOld()
        context.onStop { [rates] in MainActor.assumeIsolated { rates.isActive = false } }
    }
}

/// No rows of its own: opening the panel is when an old table is refreshed.
extension CurrencyRates: CommandCenterProvider {
    func items(query: String, registry: CommandRegistry) -> [CommandCenterItem] { [] }
    func opened(changed: @escaping @MainActor () -> Void) { refreshIfOld(changed: changed) }
}
