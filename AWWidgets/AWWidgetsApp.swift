import AppKit
import WidgetKit

@main
final class AWWidgetsApp: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        WidgetCenter.shared.reloadAllTimelines()
    }

    // Opening the background app again requests a timeline update using cached settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WidgetCenter.shared.reloadAllTimelines()
        return false
    }
}
