import ActivityKit
import Foundation

// What the Dynamic Island and Lock Screen show. Shared by the app and the widget.
struct PadActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var mph: Double
        var startedAt: Date
        var lost = false
    }
}
