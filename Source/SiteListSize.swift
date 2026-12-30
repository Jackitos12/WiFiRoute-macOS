import Foundation

// Reserve the same viewport even for a short list, so adding a site doesn't move the buttons.
enum SiteListSize {
    static let row: CGFloat = 42
    static let minimum = 4 * row
    static let maximum = 8 * row

    static func height(fitting available: CGFloat) -> CGFloat {
        let space = min(max(available, minimum), maximum)
        return (space / row).rounded(.down) * row
    }
}
