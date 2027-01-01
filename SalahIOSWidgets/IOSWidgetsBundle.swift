import SwiftUI
import WidgetKit

@main
struct IOSWidgetsBundle: WidgetBundle {
  /// iOS also starts the extension without a Salah widget: after an update, to see which widgets
  /// there are.
  init() { IOSAlertRenewal.system.renewInBackground() }

  var body: some Widget {
    IOSPrayerWidget()
    IOSPrayerLiveActivity()
    IOSMuteSoundsControl()
    IOSStopAudioControl()
  }
}
