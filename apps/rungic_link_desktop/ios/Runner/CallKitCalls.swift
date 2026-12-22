import AVFoundation
import CallKit
import rungic_link_native

/// The phone's calls on the iPhone's own call screen (docs/123 “iPhone”). Flutter's CallCenter
/// reports the live calls after every change (`calls`); CallKit shows:
///
/// - a ringing call, to answer here (the call's sound then comes to this iPhone);
/// - a call whose sound is here: dialled here, or answered here in CallKit or in the app.
///
/// Calls the phone handles itself are not shown, and one leaves the screen once its sound goes
/// back to the phone or it was answered on the phone. CallKit's buttons go back to Flutter as
/// notification actions (`answer`, `hangup`, `dtmf`), the same contract as the Mac's call
/// notification. Muting and holding are refused: the app has neither (docs/123 E8).
///
/// CallKit owns the audio session during a call: it activates it after an answer or a dial, and
/// the engine starts only then ([audioWillStart]).
final class CallKitCalls: NSObject, CXProviderDelegate, AudioSessionOwner {
  private enum Kind { case incoming, outgoing }

  private struct Shown {
    let uuid: UUID
    let kind: Kind
    var answered = false
    var answeredAt: Date?
    var connecting = false
    var connected = false
  }

  private let provider: CXProvider
  private let controller = CXCallController()
  private let send: (_ action: String, _ callId: String, _ text: String?) -> Void
  private var shown: [String: Shown] = [:]
  /// Answers this side asked CallKit for because the app answered: not sent to the phone again.
  private var selfAnswered: Set<UUID> = []
  /// Calls CallKit would not take (Do Not Disturb, a blocked number, too many calls) or already
  /// ended: not offered again while the phone still lists them; the app's own call card shows them.
  private var refused: Set<String> = []
  private var sessionActive = false
  private var waiting: [(Error?) -> Void] = []

  init(send: @escaping (_ action: String, _ callId: String, _ text: String?) -> Void) {
    self.send = send
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = false
    configuration.maximumCallGroups = 2
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.phoneNumber, .generic]
    // The phone keeps its own call log; a Recents entry would call back through this app, which
    // needs an intents handler it does not have.
    configuration.includesCallsInRecents = false
    provider = CXProvider(configuration: configuration)
    super.init()
    provider.setDelegate(self, queue: nil)
  }

  private func callId(_ uuid: UUID) -> String? { shown.first { $0.value.uuid == uuid }?.key }

  private func update(number: String) -> CXCallUpdate {
    let update = CXCallUpdate()
    update.remoteHandle = number.isEmpty ? CXHandle(type: .generic, value: "未知号码") : CXHandle(type: .phoneNumber, value: number)
    update.localizedCallerName = number.isEmpty ? "未知号码" : number
    update.hasVideo = false
    update.supportsDTMF = true
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    return update
  }

  /// Flutter's `calls`: [{id, number, state, incoming, here}] for every live call.
  func report(_ calls: [[String: Any]]) {
    let live = Dictionary(calls.compactMap { call in (call["id"] as? String).map { ($0, call) } }, uniquingKeysWith: { a, _ in a })
    refused.formIntersection(live.keys)
    for (id, entry) in shown {
      guard let call = live[id] else {
        end(id, entry, reason: .remoteEnded)
        continue
      }
      let state = call["state"] as? String ?? ""
      let here = call["here"] as? Bool ?? false
      // Answered in CallKit: the sound is claimed once the phone says the call connected; until
      // then (a few hundred ms) the call is not yet `here`.
      let settling = entry.answeredAt.map { Date().timeIntervalSince($0) < 5 } ?? false
      if !here && state != "ringing" && !settling {
        end(id, entry, reason: .answeredElsewhere)
      }
    }
    for call in calls {
      guard let id = call["id"] as? String else { continue }
      let number = call["number"] as? String ?? ""
      let state = call["state"] as? String ?? ""
      let here = call["here"] as? Bool ?? false
      let incoming = call["incoming"] as? Bool ?? true
      if refused.contains(id) { continue }
      if var entry = shown[id] {
        if entry.kind == .incoming && here && !entry.answered {
          // Answered in the app: CallKit's screen follows.
          entry.answered = true
          shown[id] = entry
          selfAnswered.insert(entry.uuid)
          request(CXAnswerCallAction(call: entry.uuid))
        }
        if entry.kind == .outgoing {
          if !entry.connecting {
            entry.connecting = true
            provider.reportOutgoingCall(with: entry.uuid, startedConnectingAt: nil)
          }
          if state == "active" && !entry.connected {
            entry.connected = true
            provider.reportOutgoingCall(with: entry.uuid, connectedAt: nil)
          }
          shown[id] = entry
        }
        continue
      }
      if state == "ringing" && incoming {
        let uuid = UUID()
        shown[id] = Shown(uuid: uuid, kind: .incoming)
        provider.reportNewIncomingCall(with: uuid, update: update(number: number)) { [weak self] error in
          // Do Not Disturb, a blocked number, or too many calls: the phone keeps ringing.
          if let error { DispatchQueue.main.async { self?.refuse(id, error) } }
        }
      } else if here && !incoming {
        let uuid = UUID()
        shown[id] = Shown(uuid: uuid, kind: .outgoing)
        let handle = number.isEmpty ? CXHandle(type: .generic, value: "未知号码") : CXHandle(type: .phoneNumber, value: number)
        request(CXStartCallAction(call: uuid, handle: handle))
      } else if here {
        // An incoming call taken here before CallKit saw it ring.
        let uuid = UUID()
        shown[id] = Shown(uuid: uuid, kind: .incoming, answered: true)
        selfAnswered.insert(uuid)
        provider.reportNewIncomingCall(with: uuid, update: update(number: number)) { [weak self] error in
          DispatchQueue.main.async {
            if let error { self?.refuse(id, error) } else { self?.request(CXAnswerCallAction(call: uuid)) }
          }
        }
      }
    }
  }

  private func refuse(_ id: String, _ error: Error) {
    NSLog("Rungic Link CallKit refused call %@: %@", id, "\(error)")
    if let entry = shown.removeValue(forKey: id) { selfAnswered.remove(entry.uuid) }
    refused.insert(id)
  }

  private func end(_ id: String, _ entry: Shown, reason: CXCallEndedReason) {
    shown[id] = nil
    selfAnswered.remove(entry.uuid)
    provider.reportCall(with: entry.uuid, endedAt: nil, reason: reason)
  }

  private func request(_ action: CXCallAction) {
    controller.request(CXTransaction(action: action)) { error in
      if let error { NSLog("Rungic Link CallKit %@: %@", "\(type(of: action))", "\(error)") }
    }
  }

  // MARK: CXProviderDelegate

  func providerDidReset(_ provider: CXProvider) {
    shown.removeAll()
    selfAnswered.removeAll()
    sessionActive = false
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    guard let id = callId(action.callUUID) else {
      action.fail()
      return
    }
    RungicLinkCore.prepareCallSession()
    shown[id]?.answered = true
    shown[id]?.answeredAt = Date()
    if selfAnswered.remove(action.callUUID) == nil { send("answer", id, nil) }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    RungicLinkCore.prepareCallSession()
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    if let id = callId(action.callUUID) {
      shown[id] = nil
      refused.insert(id)
      send("hangup", id, nil)
    }
    selfAnswered.remove(action.callUUID)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
    if let id = callId(action.callUUID) {
      for digit in action.digits { send("dtmf", id, String(digit)) }
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    action.fail()
  }

  func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    action.fail()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    sessionActive = true
    let ready = waiting
    waiting.removeAll()
    ready.forEach { $0(nil) }
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    sessionActive = false
  }

  // MARK: AudioSessionOwner

  /// With a call on CallKit's screen the engine waits for CallKit to activate the session (at
  /// most 3 s, then activates it itself); without one (麦克风测试) the session is activated here.
  func audioWillStart(_ ready: @escaping (Error?) -> Void) {
    if shown.isEmpty || sessionActive {
      if shown.isEmpty {
        do { try AVAudioSession.sharedInstance().setActive(true) } catch { ready(error); return }
      }
      ready(nil)
      return
    }
    waiting.append(ready)
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let self, !self.waiting.isEmpty else { return }
      let late = self.waiting
      self.waiting.removeAll()
      let error: Error?
      do { try AVAudioSession.sharedInstance().setActive(true); error = nil } catch let e { error = e }
      late.forEach { $0(error) }
    }
  }

  /// CallKit deactivates the session when its call ends; otherwise it is given back here.
  func audioDidStop() {
    if shown.isEmpty { RungicLinkCore.deactivateSession() }
  }
}
