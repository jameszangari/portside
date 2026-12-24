import CoreServices
import Foundation

/// One worked-out answer: what was read, the answer, and what Return copies.
struct WorkedAnswer: Equatable {
    var input: String
    var output: String
    var copy: String
    /// "Conversion", "Date", "Time".
    var kind: String
    /// Why there is no answer yet ("Turn on Currency rates…").
    var problem: String?
}

/// `10 km in miles`, `72 f to c`, `1.5 gb in mb`, `100 usd in eur`. The
/// amount may be a sum. Units come from Foundation; currency from the last
/// rates Portside fetched, when that is on.
enum UnitConverter {
    struct Unit {
        let dimension: Dimension
        let label: String
    }

    private static let table: [(names: String, unit: Dimension, label: String)] = [
        ("mm millimeter millimeters millimetre millimetres", UnitLength.millimeters, "mm"),
        ("cm centimeter centimeters centimetre centimetres", UnitLength.centimeters, "cm"),
        ("m meter meters metre metres", UnitLength.meters, "m"),
        ("km kilometer kilometers kilometre kilometres", UnitLength.kilometers, "km"),
        ("in inch inches \"", UnitLength.inches, "in"), ("ft foot feet '", UnitLength.feet, "ft"),
        ("yd yard yards", UnitLength.yards, "yd"), ("mi mile miles", UnitLength.miles, "mi"), ("nmi", UnitLength.nauticalMiles, "nmi"),
        ("mg milligram milligrams", UnitMass.milligrams, "mg"), ("g gram grams", UnitMass.grams, "g"),
        ("kg kilo kilos kilogram kilograms", UnitMass.kilograms, "kg"), ("t tonne tonnes", UnitMass.metricTons, "t"),
        ("oz ounce ounces", UnitMass.ounces, "oz"), ("lb lbs pound pounds", UnitMass.pounds, "lb"), ("st stone stones", UnitMass.stones, "st"),
        ("c °c celsius", UnitTemperature.celsius, "°C"), ("f °f fahrenheit", UnitTemperature.fahrenheit, "°F"), ("k kelvin", UnitTemperature.kelvin, "K"),
        ("ml milliliter milliliters millilitre millilitres", UnitVolume.milliliters, "ml"), ("l liter liters litre litres", UnitVolume.liters, "l"),
        ("tsp teaspoon teaspoons", UnitVolume.teaspoons, "tsp"), ("tbsp tablespoon tablespoons", UnitVolume.tablespoons, "tbsp"),
        ("floz", UnitVolume.fluidOunces, "fl oz"), ("cup cups", UnitVolume.cups, "cups"), ("pt pint pints", UnitVolume.pints, "pt"),
        ("qt quart quarts", UnitVolume.quarts, "qt"), ("gal gallon gallons", UnitVolume.gallons, "gal"),
        ("mph", UnitSpeed.milesPerHour, "mph"), ("kmh km/h kph", UnitSpeed.kilometersPerHour, "km/h"), ("m/s mps", UnitSpeed.metersPerSecond, "m/s"),
        ("knot knots kn", UnitSpeed.knots, "kn"),
        ("ms millisecond milliseconds", UnitDuration.milliseconds, "ms"), ("s sec secs second seconds", UnitDuration.seconds, "s"),
        ("min mins minute minutes", UnitDuration.minutes, "min"), ("h hr hrs hour hours", UnitDuration.hours, "h"),
        ("day days", UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400)), "days"),
        ("week weeks", UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800)), "weeks"),
        ("bit bits", UnitInformationStorage.bits, "bits"), ("b byte bytes", UnitInformationStorage.bytes, "B"),
        ("kb kilobyte kilobytes", UnitInformationStorage.kilobytes, "KB"), ("mb megabyte megabytes", UnitInformationStorage.megabytes, "MB"),
        ("gb gigabyte gigabytes", UnitInformationStorage.gigabytes, "GB"), ("tb terabyte terabytes", UnitInformationStorage.terabytes, "TB"),
        ("kib", UnitInformationStorage.kibibytes, "KiB"), ("mib", UnitInformationStorage.mebibytes, "MiB"),
        ("gib", UnitInformationStorage.gibibytes, "GiB"), ("tib", UnitInformationStorage.tebibytes, "TiB"),
        ("sqm m2 m²", UnitArea.squareMeters, "m²"), ("sqft ft2 ft²", UnitArea.squareFeet, "ft²"), ("km2 km²", UnitArea.squareKilometers, "km²"),
        ("mi2 mi²", UnitArea.squareMiles, "mi²"), ("acre acres", UnitArea.acres, "acres"), ("ha hectare hectares", UnitArea.hectares, "ha"),
        ("j joule joules", UnitEnergy.joules, "J"), ("kj", UnitEnergy.kilojoules, "kJ"), ("kcal calorie calories", UnitEnergy.kilocalories, "kcal"),
        ("kwh", UnitEnergy.kilowattHours, "kWh"),
        ("deg degree degrees °", UnitAngle.degrees, "°"), ("rad radian radians", UnitAngle.radians, "rad"),
        ("psi", UnitPressure.poundsForcePerSquareInch, "psi"), ("bar bars", UnitPressure.bars, "bar"), ("kpa", UnitPressure.kilopascals, "kPa"),
        ("w watt watts", UnitPower.watts, "W"), ("kw", UnitPower.kilowatts, "kW"), ("hp horsepower", UnitPower.horsepower, "hp"),
    ]

    private static let units: [String: Unit] = {
        var found: [String: Unit] = [:]
        for row in table {
            for name in row.names.split(separator: " ") { found[String(name)] = Unit(dimension: row.unit, label: row.label) }
        }
        return found
    }()

    static let currencySymbols: [String: String] = ["$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "₩": "KRW", "₺": "TRY", "฿": "THB"]
    private static let currencyNames: [String: String] = [
        "dollar": "USD", "dollars": "USD", "bucks": "USD", "euro": "EUR", "euros": "EUR", "quid": "GBP", "sterling": "GBP", "yen": "JPY",
        "rupee": "INR", "rupees": "INR", "franc": "CHF", "francs": "CHF", "yuan": "CNY", "won": "KRW", "peso": "MXN", "pesos": "MXN", "real": "BRL", "reais": "BRL",
    ]
    /// What the daily reference rates cover, plus the euro.
    static let currencies: Set<String> = [
        "EUR", "USD", "JPY", "BGN", "CZK", "DKK", "GBP", "HUF", "PLN", "RON", "SEK", "CHF", "ISK", "NOK", "TRY", "AUD", "BRL", "CAD",
        "CNY", "HKD", "IDR", "ILS", "INR", "KRW", "MXN", "MYR", "NZD", "PHP", "SGD", "THB", "ZAR",
    ]

    static func currency(_ text: String) -> String? {
        if let code = currencySymbols[text] ?? currencyNames[text.lowercased()] { return code }
        let code = text.uppercased()
        return currencies.contains(code) ? code : nil
    }

    static func unit(_ text: String) -> Unit? { units[text.lowercased()] }

    /// `rate(from, to)` answers what one unit of `from` is in `to`, or why not.
    static func answer(_ query: String, locale: Locale = .current, rate: (String, String) -> Result<Double, CommandFailure>) -> WorkedAnswer? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= ArithmeticCalculator.maxLength, text.contains(where: \.isNumber),
              let (left, target) = halves(text), let (amountText, source) = amount(left) else { return nil }
        guard case .success(let amount) = ArithmeticCalculator.evaluate(amountText, locale: locale) else { return nil }
        if let from = currency(source), let to = currency(target) {
            let input = "\(ArithmeticCalculator.format(amount.value, locale: locale).display) \(from)"
            switch rate(from, to) {
            case .failure(let failure):
                return WorkedAnswer(input: input, output: "\(from) to \(to)", copy: "", kind: "Currency", problem: failure.reason)
            case .success(let rate):
                let value = amount.value * rate
                let shown = value.formatted(.currency(code: to).locale(locale))
                let plain = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
                return WorkedAnswer(input: input, output: shown, copy: plain, kind: "Currency")
            }
        }
        guard let from = unit(source), let to = unit(target), type(of: from.dimension) == type(of: to.dimension) else { return nil }
        let value = Measurement(value: amount.value, unit: from.dimension).converted(to: to.dimension).value
        guard value.isFinite else { return nil }
        // Six significant digits: a conversion is not more exact than that.
        let rounded = Double(String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), value)) ?? value
        let shown = ArithmeticCalculator.format(abs(rounded) < 1e-9 ? 0 : rounded, locale: locale)
        let input = ArithmeticCalculator.format(amount.value, locale: locale).display
        return WorkedAnswer(input: "\(input) \(from.label)", output: "\(shown.display) \(to.label)", copy: shown.copy, kind: "Conversion")
    }

    /// `… in|to|as|=|→ unit`, split at the last such word.
    private static func halves(_ text: String) -> (String, String)? {
        let words = text.split(separator: " ").map(String.init)
        guard words.count >= 3, let split = words.dropLast().lastIndex(where: { ["in", "to", "as", "=", "→"].contains($0.lowercased()) }),
              split > 0, split == words.count - 2 else { return nil }
        return (words[..<split].joined(separator: " "), words[split + 1])
    }

    /// `10 km`, `10km`, `$10`, `(2+3) kg`.
    private static func amount(_ text: String) -> (String, String)? {
        if let symbol = text.first, currencySymbols[String(symbol)] != nil {
            return (String(text.dropFirst()).trimmingCharacters(in: .whitespaces), String(symbol))
        }
        guard let last = text.lastIndex(where: { $0.isNumber || $0 == ")" || $0 == "%" }) else { return nil }
        var cut = text.index(after: last)
        var name = text[cut...].trimmingCharacters(in: .whitespaces)
        // `m2` ends in a digit: take the last word whole.
        if name.isEmpty, let space = text.lastIndex(of: " ") {
            cut = space
            name = text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty, !name.contains(" ") else { return nil }
        return (String(text[..<cut]), name)
    }
}

/// `days until 25 december`, `3 weeks from now`, `today + 10 days`,
/// `time in tokyo`, `5pm london in new york`. English words, read on this Mac.
enum DateAnswers {
    static func answer(_ query: String, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> WorkedAnswer? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.count >= 5, text.count <= 100 else { return nil }
        return zone(text, now: now, calendar: calendar, locale: locale)
            ?? offset(text, now: now, calendar: calendar, locale: locale)
            ?? distance(text, now: now, calendar: calendar, locale: locale)
    }

    // MARK: Time zones

    private static let places: [String: String] = [
        "nyc": "America/New_York", "ny": "America/New_York", "la": "America/Los_Angeles", "sf": "America/Los_Angeles", "san francisco": "America/Los_Angeles",
        "seattle": "America/Los_Angeles", "boston": "America/New_York", "miami": "America/New_York", "washington": "America/New_York", "atlanta": "America/New_York",
        "austin": "America/Chicago", "dallas": "America/Chicago", "houston": "America/Chicago", "uk": "Europe/London", "england": "Europe/London",
        "germany": "Europe/Berlin", "munich": "Europe/Berlin", "france": "Europe/Paris", "spain": "Europe/Madrid", "barcelona": "Europe/Madrid", "italy": "Europe/Rome", "milan": "Europe/Rome",
        "india": "Asia/Kolkata", "delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "bangalore": "Asia/Kolkata", "japan": "Asia/Tokyo", "osaka": "Asia/Tokyo", "china": "Asia/Shanghai",
        "beijing": "Asia/Shanghai", "korea": "Asia/Seoul", "utc": "UTC", "gmt": "UTC", "pst": "America/Los_Angeles", "pt": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "est": "America/New_York", "et": "America/New_York", "edt": "America/New_York", "cst": "America/Chicago", "cet": "Europe/Paris", "bst": "Europe/London", "ist": "Asia/Kolkata", "jst": "Asia/Tokyo",
        "aest": "Australia/Sydney",
    ]

    private static let cities: [String: String] = {
        var found = places
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let city = id.split(separator: "/").last else { continue }
            let name = city.replacingOccurrences(of: "_", with: " ").lowercased()
            if found[name] == nil { found[name] = id }
        }
        return found
    }()

    static func timeZone(_ place: String) -> (zone: TimeZone, name: String)? {
        let key = place.trimmingCharacters(in: .whitespaces)
        guard let id = cities[key], let zone = TimeZone(identifier: id) else { return nil }
        return (zone, key.count <= 4 ? key.uppercased() : key.capitalized)
    }

    private static func zone(_ text: String, now: Date, calendar: Calendar, locale: Locale) -> WorkedAnswer? {
        guard let split = text.range(of: " in ", options: .backwards), let target = timeZone(String(text[split.upperBound...])) else { return nil }
        let left = String(text[..<split.lowerBound])
        func shown(_ date: Date, _ zone: TimeZone) -> String {
            var here = calendar
            here.timeZone = zone
            let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: here, timeZone: zone))
            let day = date.formatted(Date.FormatStyle(locale: locale, calendar: here, timeZone: zone).weekday(.abbreviated))
            return "\(time) \(day)"
        }
        if ["time", "now", "what time is it", "current time"].contains(left) {
            let output = shown(now, target.zone)
            return WorkedAnswer(input: "Now in \(target.name)", output: output, copy: output, kind: "Time")
        }
        var words = left.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        var clock = words.removeFirst()
        if let next = words.first, ["am", "pm"].contains(next) { clock += words.removeFirst() }
        guard let (hour, minute) = parseClock(clock) else { return nil }
        let source: (zone: TimeZone, name: String)
        if words.isEmpty {
            source = (calendar.timeZone, "")
        } else {
            guard let named = timeZone(words.joined(separator: " ")) else { return nil }
            source = named
        }
        var there = calendar
        there.timeZone = source.zone
        guard let date = there.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        let output = shown(date, target.zone)
        return WorkedAnswer(input: [shown(date, source.zone), source.name].filter { !$0.isEmpty }.joined(separator: " "),
                            output: "\(output) \(target.name)", copy: output, kind: "Time")
    }

    /// `5pm`, `5:30pm`, `17:30`. A bare number is not a time.
    static func parseClock(_ text: String) -> (hour: Int, minute: Int)? {
        var digits = text
        var shift: Int?
        if digits.hasSuffix("am") { shift = 0 } else if digits.hasSuffix("pm") { shift = 12 }
        if shift != nil { digits.removeLast(2) }
        let parts = digits.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(parts.count), parts.allSatisfy({ $0 != nil }), let hour = parts[0], shift != nil || parts.count == 2 else { return nil }
        let minute = parts.count == 2 ? parts[1]! : 0
        guard (0..<60).contains(minute) else { return nil }
        guard let shift else { return (0..<24).contains(hour) ? (hour, minute) : nil }
        return (1...12).contains(hour) ? (hour % 12 + shift, minute) : nil
    }

    // MARK: Dates

    private static let steps: [String: Calendar.Component] = [
        "day": .day, "days": .day, "week": .weekOfYear, "weeks": .weekOfYear, "month": .month, "months": .month, "year": .year, "years": .year,
    ]

    private static func offset(_ text: String, now: Date, calendar: Calendar, locale: Locale) -> WorkedAnswer? {
        let words = text.split(separator: " ").map(String.init)
        var count: Int?, unit: Calendar.Component?
        if words.count == 4, words[0] == "today", ["+", "-"].contains(words[1]) {
            count = Int(words[2]).map { words[1] == "+" ? $0 : -$0 }
            unit = steps[words[3]]
        } else if words.count == 3, words[2] == "ago" {
            count = Int(words[0]).map { -$0 }
            unit = steps[words[1]]
        } else if words.count == 4, words[2] == "from", ["now", "today"].contains(words[3]) {
            count = Int(words[0])
            unit = steps[words[1]]
        } else if words.count == 3, words[0] == "in" {
            count = Int(words[1])
            unit = steps[words[2]]
        }
        guard let count, let unit, abs(count) <= 100_000, let date = calendar.date(byAdding: unit, value: count, to: now) else { return nil }
        let output = date.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        return WorkedAnswer(input: text, output: output, copy: output, kind: "Date")
    }

    private static func distance(_ text: String, now: Date, calendar: Calendar, locale: Locale) -> WorkedAnswer? {
        let words = text.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3, let unit = steps[words[0]], words[0].hasSuffix("s"), ["until", "till", "to", "since"].contains(words[1]),
              let date = parseDate(words[2], now: now, calendar: calendar, forward: words[1] != "since") else { return nil }
        let today = calendar.startOfDay(for: now), day = calendar.startOfDay(for: date)
        let ends = words[1] == "since" ? (day, today) : (today, day)
        guard let count = calendar.dateComponents([unit], from: ends.0, to: ends.1).value(for: unit) else { return nil }
        let shown = day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        let noun = abs(count) == 1 ? String(words[0].dropLast()) : words[0]
        return WorkedAnswer(input: "\(words[1].capitalized) \(shown)", output: "\(count) \(noun)", copy: String(count), kind: "Date")
    }

    private static let holidays: [String: (month: Int, day: Int)] = [
        "christmas": (12, 25), "xmas": (12, 25), "christmas eve": (12, 24), "new year": (1, 1), "new years": (1, 1), "new year's": (1, 1),
        "halloween": (10, 31), "valentine's day": (2, 14), "valentines day": (2, 14),
    ]

    /// A holiday, `yyyy-mm-dd`, or what macOS reads as a date. One without a
    /// year is the next (or, for `since`, the last) one.
    static func parseDate(_ text: String, now: Date, calendar: Calendar, forward: Bool) -> Date? {
        if let day = holidays[text] {
            return calendar.nextDate(after: calendar.startOfDay(for: now).addingTimeInterval(forward ? -1 : 0), matching: DateComponents(month: day.month, day: day.day),
                                     matchingPolicy: .nextTime, direction: forward ? .forward : .backward)
        }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, parts[0] > 999 {
            let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
            guard let date = calendar.date(from: components), calendar.component(.month, from: date) == parts[1] else { return nil }
            return date
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, range: range), match.range == range, var date = match.date else { return nil }
        let hasYear = text.range(of: #"\b\d{4}\b"#, options: .regularExpression) != nil
        if !hasYear {
            let today = calendar.startOfDay(for: now)
            if forward, calendar.startOfDay(for: date) < today, let next = calendar.date(byAdding: .year, value: 1, to: date) { date = next }
            if !forward, calendar.startOfDay(for: date) > today, let last = calendar.date(byAdding: .year, value: -1, to: date) { date = last }
        }
        return date
    }
}

/// `define serendipity`, from the dictionaries turned on in Dictionary.app.
enum DictionaryAnswer {
    static let prefixes = ["define", "definition of", "meaning of"]

    static func word(in query: String) -> String? {
        guard let word = CommandCenterPrefix.text(after: prefixes, in: query), !word.isEmpty, word.count <= 60 else { return nil }
        return word
    }

    static func definition(of word: String) -> String? {
        let range = CFRange(location: 0, length: (word as NSString).length)
        return DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String?
    }
}
