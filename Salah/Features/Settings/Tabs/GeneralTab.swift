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
        .accessibilityIdentifier("settings.general.nameStyle")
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
  @State private var registration = LoginItemRegistration()

  var body: some View {
    Toggle(
      "settings.general.launchAtLogin",
      isOn: Binding(get: { registration.status == .enabled }, set: { registration.setEnabled($0) })
    )
    .accessibilityIdentifier("settings.general.launchAtLogin")
    .settingsRow(last: registration.status != .requiresApproval && !registration.updateFailed)
    .onAppear { registration.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in registration.refresh()
    }

    if registration.status == .requiresApproval {
      Button("settings.general.openLoginItems") {
        SMAppService.openSystemSettingsLoginItems()
      }
      .settingsPushButton()
      .settingsRow()

      Button("settings.general.cancelLoginRequest") { registration.setEnabled(false) }
        .accessibilityIdentifier("settings.general.cancelLoginRequest")
        .settingsPushButton()
        .settingsRow(last: !registration.updateFailed)
    }

    if registration.updateFailed {
      Label("settings.general.loginItemError", systemImage: "exclamationmark.triangle")
        .font(.caption)
        .foregroundStyle(WindowPalette.warning)
    }
  }

}

protocol LoginItemService {
  var status: SMAppService.Status { get }
  func register() throws
  func unregister() throws
}

extension SMAppService: LoginItemService {}

/// The switch and its approval prompt reflect the last status read from macOS.
struct LoginItemRegistration {
  private(set) var status = SMAppService.Status.notRegistered
  private var outstandingRequest: Bool?
  var updateFailed: Bool { outstandingRequest != nil }

  mutating func setEnabled(
    _ enabled: Bool, using service: any LoginItemService = SMAppService.mainApp,
    openSettings: () -> Void = SMAppService.openSystemSettingsLoginItems
  ) {
    do {
      switch (enabled, service.status) {
      case (true, .requiresApproval):
        openSettings()
      case (true, .enabled), (false, .notRegistered), (false, .notFound):
        break
      case (true, _):
        // A fresh installation can have no login-item record (.notFound).
        try service.register()
      case (false, _):
        try service.unregister()
      }
    } catch {
      AppLog.preferences.error("Could not update login item: \(error.localizedDescription)")
    }
    outstandingRequest = enabled
    refresh(from: service)
  }

  mutating func refresh(from service: any LoginItemService = SMAppService.mainApp) {
    status = service.status
    switch (outstandingRequest, status) {
    case (true, .enabled), (true, .requiresApproval), (false, .notRegistered), (false, .notFound):
      outstandingRequest = nil
    default: break
    }
  }
}
