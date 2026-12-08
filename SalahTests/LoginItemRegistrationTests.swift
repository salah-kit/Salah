import Foundation
import ServiceManagement
import Testing

@Suite("Open at login")
struct LoginItemRegistrationTests {
  final class Service: LoginItemService {
    var status: SMAppService.Status
    var registeredStatus = SMAppService.Status.enabled
    var registrations = 0
    var removals = 0
    var fails = false

    init(_ status: SMAppService.Status) { self.status = status }

    func register() throws {
      registrations += 1
      if fails { throw CocoaError(.fileWriteNoPermission) }
      status = registeredStatus
    }

    func unregister() throws {
      removals += 1
      if fails { throw CocoaError(.fileWriteNoPermission) }
      status = .notRegistered
    }
  }

  @Test(arguments: [SMAppService.Status.notRegistered, .notFound])
  func aMissingRegistrationCanBeEnabledAndRemoved(_ initial: SMAppService.Status) {
    let service = Service(initial)
    var item = LoginItemRegistration()
    item.setEnabled(false, using: service)
    #expect(service.removals == 0)
    item.setEnabled(true, using: service)
    item.setEnabled(true, using: service)
    #expect(service.registrations == 1)
    #expect(item.status == .enabled && !item.updateFailed)
    item.setEnabled(false, using: service)
    #expect(service.removals == 1)
    #expect(item.status == .notRegistered && !item.updateFailed)
  }

  @Test func aPendingRequestCanBeWithdrawn() {
    let service = Service(.requiresApproval)
    var item = LoginItemRegistration()
    item.setEnabled(false, using: service)
    #expect(item.status == .notRegistered && service.removals == 1 && !item.updateFailed)
  }

  @Test func externalApprovalAndRemovalRefreshTheSwitch() {
    let service = Service(.notFound)
    service.registeredStatus = .requiresApproval
    var item = LoginItemRegistration()
    item.setEnabled(true, using: service)
    #expect(item.status == .requiresApproval && !item.updateFailed)
    var openedSettings = false
    item.setEnabled(true, using: service) { openedSettings = true }
    #expect(openedSettings && service.registrations == 1)
    service.status = .enabled
    item.refresh(from: service)
    #expect(item.status == .enabled)
    service.status = .notFound
    item.refresh(from: service)
    #expect(item.status == .notFound && !item.updateFailed)
  }

  @Test(arguments: [false, true])
  func anUnfulfilledRequestRemainsVisibleUntilMacOSConfirmsIt(_ throwsError: Bool) {
    let service = Service(.notFound)
    service.fails = throwsError
    service.registeredStatus = .notRegistered
    var item = LoginItemRegistration()
    item.setEnabled(true, using: service)
    #expect(item.status != .enabled && item.updateFailed)
    service.status = .notRegistered
    item.refresh(from: service)
    #expect(item.updateFailed)
    service.status = .enabled
    item.refresh(from: service)
    #expect(!item.updateFailed)

    service.fails = true
    item.setEnabled(false, using: service)
    #expect(item.status == .enabled && item.updateFailed)
    service.status = .notFound
    item.refresh(from: service)
    #expect(!item.updateFailed)
  }
}
