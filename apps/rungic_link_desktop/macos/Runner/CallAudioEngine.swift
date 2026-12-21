import AVFoundation

/// One call's audio on this Mac (docs/123 §6): the microphone to 24 kHz mono s16le in 20 ms chunks
/// for the call's uplink, and the phone's downlink played back. Voice processing on the engine's
/// input node is Apple's echo canceller: without it the other party hears themselves.
final class CallAudioEngine {
  private let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
  private let playback = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var toPlayback: AVAudioConverter?
  private var pending = Data()
  private let chunkBytes = 960

  func start(_ sink: @escaping (Data) -> Void) throws {
    stop()
    let engine = AVAudioEngine()
    let input = engine.inputNode
    try input.setVoiceProcessingEnabled(true)
    let captured = input.outputFormat(forBus: 0)
    guard let toWire = AVAudioConverter(from: captured, to: wire),
          let toPlayback = AVAudioConverter(from: wire, to: playback) else {
      throw NSError(domain: "RungicLink", code: 1, userInfo: [NSLocalizedDescriptionKey: "unsupported audio format \(captured)"])
    }
    toWire.downmix = true
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: playback)
    input.installTap(onBus: 0, bufferSize: 2048, format: captured) { [weak self] buffer, _ in
      guard let self, let converted = self.convert(buffer, with: toWire, to: self.wire),
            let samples = converted.int16ChannelData else { return }
      self.pending.append(Data(bytes: samples[0], count: Int(converted.frameLength) * 2))
      while self.pending.count >= self.chunkBytes {
        sink(Data(self.pending.prefix(self.chunkBytes)))
        self.pending.removeFirst(self.chunkBytes)
      }
    }
    engine.prepare()
    try engine.start()
    player.play()
    self.engine = engine
    self.player = player
    self.toPlayback = toPlayback
  }

  func play(_ pcm: Data) {
    guard let player, let toPlayback, pcm.count >= 2,
          let wireBuffer = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return }
    wireBuffer.frameLength = wireBuffer.frameCapacity
    pcm.withUnsafeBytes { raw in
      if let base = raw.baseAddress { memcpy(wireBuffer.int16ChannelData![0], base, Int(wireBuffer.frameLength) * 2) }
    }
    guard let buffer = convert(wireBuffer, with: toPlayback, to: playback) else { return }
    player.scheduleBuffer(buffer)
  }

  func stop() {
    guard let engine else { return }
    engine.inputNode.removeTap(onBus: 0)
    player?.stop()
    engine.stop()
    try? engine.inputNode.setVoiceProcessingEnabled(false)
    self.engine = nil
    player = nil
    toPlayback = nil
    pending.removeAll()
  }

  private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    var given = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
      if given {
        status.pointee = .noDataNow
        return nil
      }
      given = true
      status.pointee = .haveData
      return buffer
    }
    return error == nil && output.frameLength > 0 ? output : nil
  }
}
