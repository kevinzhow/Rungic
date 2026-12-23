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
/// A call announced by a VoIP push while the app was away (docs/125 §5, [reportPushed]) is on the
/// screen before Flutter has connected: it is confirmed once Flutter, connected again, lists it;
/// until then answering and hanging up wait, and after 10 s without a connection the call ends as
/// failed with a notification. Only a list read after the push may end it: one read before (still
/// in the socket of the suspended app) does not have it yet.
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
    /// Announced by a push (its number among pushes, LinkPush's `pushWake` `seq`) and not yet
    /// listed by a connected Flutter; 0: not pending.
    var pushSeq = 0
    /// What the push carried; nil: the screen says 来电 until the phone's list gives the number.
    var number: String?

    var pending: Bool { pushSeq != 0 }
  }

  /// How long a pushed call waits for the link before it ends as failed (docs/125 §5).
  static let pushWait: TimeInterval = 10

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
  /// Buttons pressed on a pushed call before the link was back: sent once Flutter lists the call.
  private var queued: [(callId: String, action: String, at: Date)] = []
  private var pushes = 0
  /// A pushed call could not be confirmed in time (the call id): the app tells the person.
  var onPushFailed: ((String) -> Void)?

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

  /// [number] nil: a pushed call whose number is not known yet. [phone]: with several phones
  /// paired, the name of the phone the call is on (Flutter's `phone`), said after the caller as
  /// Link's notifications on a Mac and Android say it; nil with one phone, and for a pushed call
  /// until the phone's list names it (a push names no phone).
  private func update(number: String?, phone: String? = nil) -> CXCallUpdate {
    let update = CXCallUpdate()
    let suffix = phone.map { " · \($0)" } ?? ""
    if let number, !number.isEmpty {
      update.remoteHandle = CXHandle(type: .phoneNumber, value: number)
      update.localizedCallerName = number + suffix
    } else {
      let name = number == nil ? "来电" : "未知号码"
      update.remoteHandle = CXHandle(type: .generic, value: name)
      update.localizedCallerName = name + suffix
    }
    update.hasVideo = false
    update.supportsDTMF = true
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    return update
  }

  /// Flutter's `calls`: [{id, number, state, incoming, here}] for every live call. [online]: the
  /// link is up, so pressed buttons can go out. [seen]: the newest push the list was asked for
  /// after (CallCenter asks the phone again on `pushWake`).
  func report(_ calls: [[String: Any]], online: Bool = true, seen: Int = 0) {
    let live = Dictionary(calls.compactMap { call in (call["id"] as? String).map { ($0, call) } }, uniquingKeysWith: { a, _ in a })
    // A call turned down before the link was back stays refused until its hang-up has gone out.
    refused = refused.filter { id in live[id] != nil || queued.contains { $0.callId == id } }
    for (id, entry) in shown {
      if entry.pending {
        if online, let call = live[id] {
          confirm(id, entry, number: call["number"] as? String ?? "", phone: call["phone"] as? String)
        } else if online && seen >= entry.pushSeq && live[id] == nil {
          end(id, entry, reason: .remoteEnded)          // over before the link was back
        }
        continue
      }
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
      let phone = call["phone"] as? String
      if refused.contains(id) || shown[id]?.pending == true { continue }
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
        provider.reportNewIncomingCall(with: uuid, update: update(number: number, phone: phone)) { [weak self] error in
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
        provider.reportNewIncomingCall(with: uuid, update: update(number: number, phone: phone)) { [weak self] error in
          DispatchQueue.main.async {
            if let error { self?.refuse(id, error) } else { self?.request(CXAnswerCallAction(call: uuid)) }
          }
        }
      }
    }
    if online { flush(live) }
  }

  /// A VoIP push's call (docs/125 §5). iOS ends an app that does not report a new incoming call
  /// for every VoIP push, so one is reported even for a call already on the screen (CallKit
  /// refuses the duplicate) or turned down here (ended at once). Returns the push's number (`seq`).
  func reportPushed(callId: String, number: String?, completion: @escaping () -> Void) -> Int {
    pushes += 1
    if let entry = shown[callId] {
      provider.reportNewIncomingCall(with: entry.uuid, update: update(number: number ?? entry.number)) { _ in completion() }
      return pushes
    }
    let uuid = UUID()
    if callId.isEmpty || refused.contains(callId) {
      provider.reportNewIncomingCall(with: uuid, update: update(number: number)) { [weak self] _ in
        DispatchQueue.main.async { self?.provider.reportCall(with: uuid, endedAt: nil, reason: .remoteEnded) }
        completion()
      }
      return pushes
    }
    shown[callId] = Shown(uuid: uuid, kind: .incoming, pushSeq: pushes, number: number)
    provider.reportNewIncomingCall(with: uuid, update: update(number: number)) { [weak self] error in
      if let error { DispatchQueue.main.async { self?.refuse(callId, error) } }
      completion()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pushWait) { [weak self] in
      guard let self, let entry = self.shown[callId], entry.uuid == uuid, entry.pending else { return }
      self.shown[callId] = nil
      self.queued.removeAll { $0.callId == callId }
      self.provider.reportCall(with: uuid, endedAt: nil, reason: .failed)
      self.onPushFailed?(callId)
    }
    return pushes
  }

  /// A pushed call the phone lists: from now on like any other, with the phone's number.
  private func confirm(_ id: String, _ entry: Shown, number: String, phone: String? = nil) {
    var confirmed = entry
    confirmed.pushSeq = 0
    confirmed.number = number
    if confirmed.answered { confirmed.answeredAt = Date() }     // the answer reaches the phone only now
    shown[id] = confirmed
    if number != entry.number || phone != nil { provider.reportCall(with: entry.uuid, updated: update(number: number, phone: phone)) }
  }

  /// The presses that waited for the link, for calls the phone lists and no longer pending; a
  /// minute later they are dropped.
  private func flush(_ live: [String: [String: Any]]) {
    queued.removeAll { Date().timeIntervalSince($0.at) > 60 }
    let ready = { (press: (callId: String, action: String, at: Date)) in
      live[press.callId] != nil && self.shown[press.callId]?.pending != true
    }
    let presses = queued.filter(ready)
    queued.removeAll(where: ready)
    for press in presses { send(press.action, press.callId, nil) }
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
    queued.removeAll()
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
    if shown[id]?.pending == true {
      queued.append((id, "answer", Date()))
    } else if selfAnswered.remove(action.callUUID) == nil {
      send("answer", id, nil)
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    RungicLinkCore.prepareCallSession()
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    if let id = callId(action.callUUID) {
      let pending = shown[id]?.pending == true
      shown[id] = nil
      refused.insert(id)
      if pending {
        queued.removeAll { $0.callId == id }
        queued.append((id, "hangup", Date()))
      } else {
        send("hangup", id, nil)
      }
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
