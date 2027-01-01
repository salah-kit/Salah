import SwiftUI
import UIKit

@main
struct SalahIOSApp: App {
  @State private var runtime: IOSAppRuntime
  @Environment(\.scenePhase) private var scenePhase

  init() {
    let runtime = IOSAppRuntime()
    _runtime = State(initialValue: runtime)
    runtime.registerBackgroundWork()
    runtime.renewAlertsAfterLaunch()
  }

  var body: some Scene {
    WindowGroup {
      IOSRootView()
        .environment(runtime.store)
        .environment(runtime.location)
        .environment(runtime.citySearch)
        .environment(runtime.notifications)
        .environment(runtime.audio)
        .environment(runtime)
        .onOpenURL { runtime.store.handle(url: $0) }
        // The clock catches up in the same update that shows the app again, so no frame
        // draws the countdown as it stood when Salah left the screen.
        .onChange(of: scenePhase) { _, phase in
          if phase == .active { runtime.store.tick() }
        }
        .task(id: scenePhase) {
          if scenePhase == .active {
            // The countdown runs from the start, also while the alerts are being scheduled.
            async let clock: Void = runtime.runClock()
            await runtime.activate()
            await clock
          } else {
            runtime.deactivate(inBackground: scenePhase == .background)
          }
        }
        .onReceive(
          NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
        ) { _ in
          runtime.timeContextChanged()
        }
        .onReceive(
          NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)
        ) { _ in
          runtime.timeContextChanged()
        }
    }
  }
}
