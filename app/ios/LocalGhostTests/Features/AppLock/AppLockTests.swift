import Foundation
import LocalAuthentication
import Testing
@testable import LocalGhost

@MainActor
struct AppLockTests {
  @Test
  func startsLockedAndOpensOnlyWhenIOSSaysSo() async {
    let fake = FakeAuthenticator(answers: [.passed])
    let model = AppLockModel(authenticator: fake.authenticator)
    #expect(model.state == .locked)
    #expect(!model.isOpen)
    await model.unlock()
    #expect(model.isOpen)
    #expect(fake.reasons == [AppLockModel.reason])
  }

  @Test
  func aCancelStaysLockedWithNoMessageAndAFailureSaysWhy() async {
    let fake = FakeAuthenticator(answers: [.cancelled, .failed("not you")])
    let model = AppLockModel(authenticator: fake.authenticator)
    await model.unlock()
    #expect(model.state == .locked)
    #expect(model.message == nil)
    await model.unlock()
    #expect(model.state == .locked)
    #expect(model.message == "not you")
  }

  @Test
  func anIPhoneWithNoPasscodeOpensOnlyAfterTheSessionIsDropped() async {
    let fake = FakeAuthenticator(answers: [.noDeviceLock])
    var dropped = 0
    var openWhenDropped: Bool?
    var model: AppLockModel!
    model = AppLockModel(authenticator: fake.authenticator, openingWithoutDeviceLock: {
      dropped += 1
      openWhenDropped = model.isOpen
    })
    await model.unlock()
    #expect(dropped == 1)
    #expect(openWhenDropped == false)
    #expect(model.isOpen)
    #expect(model.noDeviceLock)
  }

  @Test
  func aPassedCheckNeverDropsTheSession() async {
    let fake = FakeAuthenticator(answers: [.passed])
    var dropped = 0
    let model = AppLockModel(authenticator: fake.authenticator, openingWithoutDeviceLock: { dropped += 1 })
    await model.unlock()
    #expect(dropped == 0)
    #expect(!model.noDeviceLock)
  }

  @Test
  func goingToTheBackgroundDuringThePromptVoidsItsAnswer() async {
    let gate = AuthGateHold()
    let model = AppLockModel(authenticator: DeviceAuthenticator(
      methodName: { "Face ID" },
      authenticate: { _ in await gate.answer() }
    ))
    let asking = Task { await model.unlock() }
    await gate.waitUntilAsked()
    #expect(model.state == .checking)
    model.lock()
    await gate.release(.passed)
    await asking.value
    #expect(model.state == .locked)
  }

  @Test
  func promptsByItselfOnceEachTimeTheAppComesBack() async {
    let fake = FakeAuthenticator(answers: [.cancelled, .passed])
    let model = AppLockModel(authenticator: fake.authenticator)
    await model.promptIfDue()
    // the prompt's own coming and going makes the app active again: no second prompt
    await model.promptIfDue()
    #expect(fake.reasons.count == 1)
    #expect(model.state == .locked)
    model.lock()
    await model.promptIfDue()
    #expect(fake.reasons.count == 2)
    #expect(model.isOpen)
  }

  @Test
  func anOpenGateIsNotAskedAgain() async {
    let fake = FakeAuthenticator(answers: [.passed])
    let model = AppLockModel(authenticator: fake.authenticator)
    await model.unlock()
    await model.unlock()
    await model.promptIfDue()
    #expect(fake.reasons.count == 1)
  }

  @Test
  func localAuthenticationErrorsMapToWhatTheGateShows() {
    let cancelled = NSError(domain: LAErrorDomain, code: LAError.Code.userCancel.rawValue)
    let system = NSError(domain: LAErrorDomain, code: LAError.Code.systemCancel.rawValue)
    let noPasscode = NSError(domain: LAErrorDomain, code: LAError.Code.passcodeNotSet.rawValue)
    let lockout = NSError(domain: LAErrorDomain, code: LAError.Code.biometryLockout.rawValue)
    #expect(LiveDeviceAuth.outcome(cancelled) == .cancelled)
    #expect(LiveDeviceAuth.outcome(system) == .cancelled)
    #expect(LiveDeviceAuth.outcome(noPasscode) == .noDeviceLock)
    guard case .failed = LiveDeviceAuth.outcome(lockout) else {
      Issue.record("a lockout must say why")
      return
    }
    guard case .failed = LiveDeviceAuth.outcome(nil) else {
      Issue.record("no answer must not open the gate")
      return
    }
  }
}

@MainActor
private final class FakeAuthenticator {
  private var answers: [DeviceAuthOutcome]
  private(set) var reasons: [String] = []

  init(answers: [DeviceAuthOutcome]) { self.answers = answers }

  var authenticator: DeviceAuthenticator {
    DeviceAuthenticator(
      methodName: { "Face ID" },
      authenticate: { reason in
        self.reasons.append(reason)
        return self.answers.isEmpty ? .cancelled : self.answers.removeFirst()
      }
    )
  }
}

private actor AuthGateHold {
  private var asked = false
  private var watcher: CheckedContinuation<Void, Never>?
  private var reply: CheckedContinuation<DeviceAuthOutcome, Never>?

  func answer() async -> DeviceAuthOutcome {
    asked = true
    watcher?.resume()
    watcher = nil
    return await withCheckedContinuation { reply = $0 }
  }

  func waitUntilAsked() async {
    guard !asked else { return }
    await withCheckedContinuation { watcher = $0 }
  }

  func release(_ outcome: DeviceAuthOutcome) {
    reply?.resume(returning: outcome)
    reply = nil
  }
}
