import Foundation
import ActivityKit

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var done: Int
        var total: Int
        var state: String
        var current: String
    }

    var title: String
    var platform: String
}
