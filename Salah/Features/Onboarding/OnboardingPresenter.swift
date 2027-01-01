import AppKit
import CoreLocation
import OSLog
import SalahAlerts
import SwiftUI
import UserNotifications

/// Shows the welcome in a small window of its own, which gives Salah its Dock icon while
/// it's open, and opens Salah's window when it ends. Until it ends, Salah asks for no
/// permission on its own.
@MainActor
final class OnboardingPresenter {
  static let shared = OnboardingPresenter()

  private var window: NSWindow?
  private var closeObserver: (any NSObjectProtocol)?
  /// The welcome is ending through its buttons; a later close changes nothing.
  private var isFinishing = false
  private let preferences: Preferences
  private let coordinator: () -> AppWindowCoordinator
  /// Whether macOS hasn't asked for the location yet.
  private let locationUndetermined: () -> Bool
  /// Whether macOS hasn't asked to post notifications yet.
  private let notificationsUndetermined: @MainActor () async -> Bool

  /// The defaults are the running app's; the tests pass their own.
  init(
    preferences: Preferences = .shared,
    coordinator: @escaping () -> AppWindowCoordinator = { .shared },
    locationUndetermined: (() -> Bool)? = nil,
    notificationsUndetermined: (@MainActor () async -> Bool)? = nil
  ) {
    self.preferences = preferences
    self.coordinator = coordinator
    self.locationUndetermined =
      locationUndetermined ?? { CLLocationManager().authorizationStatus == .notDetermined }
    self.notificationsUndetermined =
      notificationsUndetermined ?? {
        await Self.notificationCenter.authorizationStatus() == .notDetermined
      }
  }

  /// Shows the welcome while it's unfinished and there's something to ask or to set up;
  /// otherwise calls `otherwise`, which opens Salah's window.
  func start(otherwise: @escaping @MainActor () -> Void) {
    guard Self.isForced(preferences) || !preferences.onboardingCompleted else {
      otherwise()
      return
    }
    Task {
      if let flow = await decide() {
        present(flow)
      } else {
        otherwise()
      }
    }
  }

  /// The welcome to show, or nil when it's done. After an update, an unfinished welcome with
  /// nothing left to ask, as on a Mac that answered both already, is marked done.
  func decide() async -> OnboardingFlow? {
    let forced = Self.isForced(preferences)
    guard forced || !preferences.onboardingCompleted else { return nil }
    let asksForLocation = forced || (preferences.useCurrentLocation && locationUndetermined())
    let notificationsPending = await notificationsUndetermined()
    let asksForNotifications =
      forced || (notificationsPending && !preferences.notificationPromptDeferred)
    // Setup may have closed after the city choice but before the search opened.
    if !forced, preferences.awaitsCity { coordinator().navigation.pane = .location }
    let flow = OnboardingFlow(
      asksForLocation: asksForLocation, asksForNotifications: asksForNotifications,
      // Who walks through the pages that set Salah up: only somebody new to it.
      setsUp: forced || preferences.firstWelcomePending)
    guard flow.isNeeded else {
      preferences.onboardingCompleted = true
      return nil
    }
    return flow
  }

  // MARK: - Window

  private func present(_ flow: OnboardingFlow) {
    let session = OnboardingSession(
      flow: flow, preferences: preferences,
      askForLocation: { [weak self] in await self?.requestLocation() ?? false },
      askForNotifications: { [preferences] in
        if Self.withoutPrompts(preferences) { return true }
        return await Self.requestNotifications(using: Self.notificationCenter)
      },
      chooseCity: { [weak self] in self?.choseCity() },
      finish: { [weak self] destination in self?.finish(at: destination) })
    let window = Self.makeWindow(for: session)
    window.center()
    adopt(window)
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    AppLog.lifecycle.notice("onboarding shown")
  }

  /// The welcome's window, as tall as its tallest page.
  static func makeWindow(for session: OnboardingSession) -> NSWindow {
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.title = localizedString("onboarding.window", locale: .app)
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    // The content starts below the title bar, whose height the window adds as its safe area.
    let view = OnboardingView(session: session) { [weak window] height in
      // macOS may find the place while the welcome is open, and Calculation then names its
      // country. The window follows after the layout pass that noticed, never during it.
      DispatchQueue.main.async { if let window { fit(window, to: height) } }
    }
    .environment(\.locale, .app)
    .environment(\.layoutDirection, Locale.app.preferredLayoutDirection)
    let content = NSHostingController(rootView: view)
    // The content never sizes the window by itself. A window is a whole number of points
    // high. For a page of 515.5 points, as in Arabic, macOS went back and forth between 515
    // and 516 until it ended Salah.
    content.sizingOptions = []
    window.contentViewController = content
    // Sized before it's centered: a window that grows afterwards grows downwards.
    window.setContentSize(NSSize(width: 480, height: 480))
    let whole = content.sizeThatFits(in: NSSize(width: 480, height: 0)).height
    fit(window, to: whole - content.view.safeAreaInsets.top)
    return window
  }

  /// Makes the window as tall as its content needs, in whole points, below its title bar. The
  /// top edge stays where it is.
  private static func fit(_ window: NSWindow, to height: CGFloat) {
    let bar = window.frame.height - window.contentLayoutRect.height
    let change = bar + height.rounded(.up) - window.frame.height
    guard change != 0 else { return }
    var frame = window.frame
    frame.size.height += change
    frame.origin.y -= change
    window.setFrame(frame, display: true)
  }

  /// Makes `window` the welcome's: Salah's window waits for it, and closing it ends it early.
  func adopt(_ window: NSWindow) {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.windowWillClose() }
    }
    self.window = window
    coordinator().attachOnboarding(window)
  }

  /// The welcome ends: it's done for good, and Salah's window opens on the destination. The
  /// welcome closes once that window is up, so Salah keeps its Dock icon throughout.
  func finish(at destination: OnboardingFlow.Destination) {
    // Closed while macOS was asking: nothing more opens.
    guard window != nil, !isFinishing else { return }
    isFinishing = true
    let pane = OnboardingFlow.complete(at: destination, preferences: preferences)
    coordinator().endOnboarding()
    coordinator().open(pane)
  }

  /// Choose a City… is a decision, kept at once: Salah stops following the location, so
  /// nothing asks for it later, even if the welcome then closes early.
  func choseCity() {
    preferences.useCurrentLocation = false
    coordinator().navigation.pane = .location
  }

  /// Closing the welcome early leaves it unfinished: Salah stays in the menu bar and asks for
  /// nothing on its own. The welcome shows again the first time Salah opens in a later run
  /// (`AppWindowCoordinator.open`), while there's still something to ask or to set up.
  private func windowWillClose() {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    closeObserver = nil
    window = nil
  }

  // MARK: - Permissions

  /// Asks for the location, and returns whether Salah may use it. It follows the location
  /// from here on, and no longer waits for a city chosen on an earlier pass.
  private func requestLocation() async -> Bool {
    if Self.withoutPrompts(preferences) { return true }
    preferences.useCurrentLocation = true
    coordinator().navigation.pane = .today
    await LocationPermission().request()
    let status = CLLocationManager().authorizationStatus
    return status != .denied && status != .restricted
  }

  static func requestNotifications(using center: any PrayerNotificationCenter) async -> Bool {
    do {
      _ = try await center.requestAuthorization(options: [.alert, .sound])
    } catch {
      AppLog.notifications.error(
        "Failed to request notification authorization: \(error.localizedDescription, privacy: .public)"
      )
    }
    guard await center.authorizationStatus() != .notDetermined else { return false }
    PreferenceRefresh.prayerTimes.post()
    return true
  }

  private static var notificationCenter: any PrayerNotificationCenter {
    #if DEBUG
      if UserDefaults.standard.bool(forKey: DebugOptions.systemOnboardingNotificationsKey) {
        return UNUserNotificationCenter.current()
      }
      return DebugOptions.notificationCenter() ?? UNUserNotificationCenter.current()
    #else
      UNUserNotificationCenter.current()
    #endif
  }

  private static func isForced(_ preferences: Preferences) -> Bool {
    #if DEBUG
      preferences.defaults.bool(forKey: DebugOptions.showsOnboardingKey)
    #else
      false
    #endif
  }

  private static func withoutPrompts(_ preferences: Preferences) -> Bool {
    #if DEBUG
      preferences.defaults.bool(forKey: DebugOptions.withoutSystemPromptsKey)
    #else
      false
    #endif
  }
}

/// Asks macOS for the location once, and returns when it has answered.
@MainActor
private final class LocationPermission: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var continuation: CheckedContinuation<Void, Never>?

  func request() async {
    guard manager.authorizationStatus == .notDetermined else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      manager.delegate = self
      manager.requestWhenInUseAuthorization()
    }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    Task { @MainActor in
      guard status != .notDetermined else { return }
      self.continuation?.resume()
      self.continuation = nil
    }
  }
}
