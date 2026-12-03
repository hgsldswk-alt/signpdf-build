import Foundation

enum L {
    static func t(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    static func count(_ key: String, _ count: Int) -> String {
        String(format: t(key), locale: Locale.current, arguments: [count])
    }
}
