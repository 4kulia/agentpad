import Foundation

/// Compiling a pattern costs far more than matching a chat message with it, and
/// the timeline asks for the same few patterns for every row it captures.
enum RegexCache {
    // NSCache is documented as thread-safe; NSRegularExpression is immutable.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 512
        return cache
    }()

    static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)" as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let made = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        cache.setObject(made, forKey: key)
        return made
    }
}
