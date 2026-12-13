/// Minimal contract shared by the two real MOV destinations and test doubles.
/// Only the sample queue calls this interface.
protocol RecordingSink: AnyObject {
    associatedtype Surface
    associatedtype Timestamp
    associatedtype Packet

    func reserve() throws -> Surface?
    func readyForVideo() throws -> Bool
    func readyForAudio() throws -> Bool
    func append(_ buffer: Surface, at time: Timestamp) throws
    func appendAudio(_ packet: Packet) throws
}

/// A readiness check can race with the encoder. Reserve both surfaces first,
/// check again after rendering, and latch any append failure until finalization.
final class ChannelPair<Channel: RecordingSink> {
    let horizontal: Channel
    let vertical: Channel
    private(set) var videoFailed = false
    private(set) var audioFailed = false
    private(set) var asymmetricVideo = false
    private(set) var asymmetricAudio = false

    init(horizontal: Channel, vertical: Channel) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    /// False means neither destination received a frame. A thrown error is terminal.
    func submit(at pts: Channel.Timestamp, render: (VideoSide, Channel.Surface) -> Void) throws -> Bool {
        guard !videoFailed, let h = try horizontal.reserve(), let v = try vertical.reserve() else {
            return false
        }
        render(.horizontal, h)
        render(.vertical, v)
        guard try horizontal.readyForVideo(), try vertical.readyForVideo() else { return false }
        do {
            try horizontal.append(h, at: pts)
            asymmetricVideo = true
            try vertical.append(v, at: pts)
            asymmetricVideo = false
            return true
        } catch {
            videoFailed = true
            throw error
        }
    }

    func readyForAudio() throws -> Bool {
        guard !audioFailed, try horizontal.readyForAudio(), try vertical.readyForAudio() else { return false }
        return true
    }

    /// Called only after readyForAudio. Both channels receive the same PCM slice.
    func distribute(_ packet: Channel.Packet) throws {
        guard !audioFailed else { throw DeliveryError.closedAudio }
        do {
            try horizontal.appendAudio(packet)
            asymmetricAudio = true
            try vertical.appendAudio(packet)
            asymmetricAudio = false
        } catch {
            audioFailed = true
            throw error
        }
    }

    enum DeliveryError: Error { case closedAudio }
}
