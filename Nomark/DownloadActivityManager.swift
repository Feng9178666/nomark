import Foundation
import ActivityKit

@available(iOS 16.1, *)
final class DownloadActivity {
    static let shared = DownloadActivity()

    private var activity: Activity<DownloadActivityAttributes>?

    var supported: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func start(title: String, platform: String, total: Int) {
        guard supported else { return }
        endAll()
        let attributes = DownloadActivityAttributes(title: title, platform: platform)
        let state = DownloadActivityAttributes.ContentState(done: 0, total: total, state: "准备下载", current: "")
        do {
            activity = try Activity.request(attributes: attributes,
                                            content: .init(state: state, staleDate: nil),
                                            pushType: nil)
        } catch {
            activity = nil
        }
    }

    func update(done: Int, total: Int, current: String) {
        guard let activity else { return }
        let state = DownloadActivityAttributes.ContentState(done: done, total: total, state: "下载中", current: current)
        Task {
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    func finish(done: Int, total: Int) {
        guard let activity else { return }
        let state = DownloadActivityAttributes.ContentState(done: done, total: total, state: "已保存到相册", current: "")
        Task {
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + 6))
            self.activity = nil
        }
    }

    func fail(_ text: String) {
        guard let activity else { return }
        let state = DownloadActivityAttributes.ContentState(done: 0, total: 0, state: text, current: "")
        Task {
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + 6))
            self.activity = nil
        }
    }

    private func endAll() {
        Task {
            for item in Activity<DownloadActivityAttributes>.activities {
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
