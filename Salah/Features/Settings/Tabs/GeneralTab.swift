import AppKit
import OSLog
import ServiceManagement
import SwiftUI

struct GeneralContent: View {
  @Bindable var prefs = Preferences.shared

  var body: some View {
    Section {
      LanguagePicker()
        .settingsRow()
      MenuBarPreview(language: prefs.appLanguage)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .settingsRow(last: true)
    } header: {
      SettingsHeader("settings.general.language", isFirst: true)
    } footer: {
      SettingsFooter("settings.general.language.footer")
    }

    // The menu-bar item: its icon, and the next prayer's name and time.
    Section {
      Toggle("settings.general.showIcon", isOn: $prefs.displayIcon)
        .settingsRow()
      Toggle("settings.general.showNextPrayer", isOn: $prefs.displayNextPrayer)
        .settingsRow(last: !prefs.displayNextPrayer)
      if prefs.displayNextPrayer {
        Picker("settings.general.nameStyle", selection: $prefs.nextPrayerDisplayName) {
          Text("settings.general.nameStyle.full").tag(NextPrayerDisplayName.full)
          Text("settings.general.nameStyle.abbr").tag(NextPrayerDisplayName.abbreviation)
          Text("settings.general.nameStyle.hidden")
            .tag(NextPrayerDisplayName.none)
            .disabled(prefs.nextPrayerDisplayType == .none)
        }
        .settingsPopUp()
        .settingsRow()
        Picker("settings.general.timeStyle", selection: $prefs.nextPrayerDisplayType) {
          Text("settings.general.timeStyle.countdown").tag(NextPrayerDisplayType.timeUntil)
          Text("settings.general.timeStyle.prayerTime").tag(NextPrayerDisplayType.timeOfPrayer)
          Text("settings.general.nameStyle.hidden")
            .tag(NextPrayerDisplayType.none)
            .disabled(prefs.nextPrayerDisplayName == .none)
        }
        .settingsPopUp()
        .settingsRow(last: true)
      }
    } header: {
      SettingsHeader("settings.general.menubar")
    }

    Section {
      LaunchAtLoginControl()
    } header: {
      SettingsHeader("settings.general.startup")
    }
  }
}

struct LaunchAtLoginControl: View {
  @State private var status = SMAppService.Status.notRegistered
  @State private var updateFailed = false

  var body: some View {
    Toggle(
      "settings.general.launchAtLogin",
      isOn: Binding(get: { status == .enabled }, set: setEnabled)
    )
    .accessibilityIdentifier("settings.general.launchAtLogin")
    .settingsRow(last: status != .requiresApproval && !updateFailed)
    .onAppear(perform: refresh)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in refresh()
    }

    if status == .requiresApproval {
      Button("settings.general.openLoginItems") {
        SMAppService.openSystemSettingsLoginItems()
      }
      .settingsPushButton()
      .settingsRow(last: !updateFailed)
    }

    if updateFailed {
      Label("settings.general.loginItemError", systemImage: "exclamationmark.triangle")
        .font(.caption)
        .foregroundStyle(.red)
    }
  }

  private func setEnabled(_ enabled: Bool) {
    let service = SMAppService.mainApp
    do {
      switch (enabled, service.status) {
      case (true, .requiresApproval):
        SMAppService.openSystemSettingsLoginItems()
      case (true, .enabled), (false, .notRegistered), (false, .notFound):
        break
      case (true, _):
        // A fresh installation can have no login-item record (.notFound).
        try service.register()
      case (false, _):
        try service.unregister()
      }
      updateFailed = false
    } catch {
      AppLog.preferences.error("Could not update login item: \(error.localizedDescription)")
      updateFailed = true
    }

    refresh()
  }

  private func refresh() {
    let current = SMAppService.mainApp.status
    if current != status { updateFailed = false }
    status = current
  }
}
