import Foundation

/// "1 item", "2 items".
func counted(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
}

extension URL {
    /// The path the way people write it: "~/Library/…".
    public var tildePath: String { (path as NSString).abbreviatingWithTildeInPath }
}
