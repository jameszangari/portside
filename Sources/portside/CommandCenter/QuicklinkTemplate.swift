import Foundation

/// Placeholders in a quicklink: `{query}` is what you type after its name,
/// `{clipboard}` the copied text. Each value is percent-encoded, so it can
/// only ever be data inside the link, never change where it goes.
enum QuicklinkTemplate {
    static func takesQuery(_ link: String) -> Bool { link.contains("{query}") }

    /// Letters, digits and `-._~` stay; everything else is encoded.
    static func encode(_ text: String) -> String? {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    /// The link with its placeholders filled. One in the scheme or host is
    /// refused: typed text may not choose the website.
    static func fill(_ link: String, query: String?, clipboard: String?) -> Result<URL, QuicklinkURL.Problem> {
        guard link.contains("{") else { return QuicklinkURL.validate(link) }
        if let scheme = link.range(of: "://") {
            let host = link[scheme.upperBound...].prefix { !"/?#".contains($0) }
            if link[..<scheme.upperBound].contains("{") || host.contains("{") { return .failure(.malformed) }
        }
        let filled = link
            .replacingOccurrences(of: "{query}", with: encode(query ?? "") ?? "")
            .replacingOccurrences(of: "{clipboard}", with: encode(String((clipboard ?? "").prefix(CommandCenterArgument.maxLength))) ?? "")
        return QuicklinkURL.validate(filled)
    }

    /// Whether the link is fine once filled, for Settings and the row.
    static func validate(_ link: String) -> Result<URL, QuicklinkURL.Problem> { fill(link, query: "x", clipboard: "x") }
}

/// Placeholders in a snippet, filled when it is copied or pasted.
enum SnippetTemplate {
    static let placeholders: [(token: String, meaning: String)] = [
        ("{date}", "Today's date"), ("{time}", "The time"), ("{datetime}", "Date and time"), ("{day}", "The weekday"),
        ("{clipboard}", "Your last copied text"), ("{uuid}", "A new unique ID"), ("{query}", "What you type after its name"),
    ]

    static func takesQuery(_ text: String) -> Bool { text.contains("{query}") }

    /// One pass over the text, so a copied `{date}` is never filled again.
    /// Unknown braces stay as typed.
    static func fill(_ text: String, now: Date = Date(), query: String? = nil, clipboard: @autoclosure () -> String? = nil,
                     uuid: () -> String = { UUID().uuidString }, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard text.contains("{") else { return text }
        func formatted(_ date: Date.FormatStyle.DateStyle, _ time: Date.FormatStyle.TimeStyle) -> String {
            now.formatted(Date.FormatStyle(date: date, time: time, locale: locale, calendar: .current, timeZone: timeZone))
        }
        var output = ""
        var rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            output += rest[..<open]
            rest = rest[open...]
            guard let token = placeholders.map(\.token).first(where: rest.hasPrefix) else {
                output.append("{")
                rest = rest.dropFirst()
                continue
            }
            switch token {
            case "{date}": output += formatted(.long, .omitted)
            case "{time}": output += formatted(.omitted, .shortened)
            case "{datetime}": output += formatted(.long, .shortened)
            case "{day}": output += now.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).weekday(.wide))
            case "{clipboard}": output += clipboard() ?? ""
            case "{uuid}": output += uuid()
            default: output += query ?? ""
            }
            rest = rest.dropFirst(token.count)
        }
        return output + rest
    }
}
