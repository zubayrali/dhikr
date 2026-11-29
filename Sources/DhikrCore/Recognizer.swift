import Foundation

/// Events flowing out of a recognition backend.
/// Segment ids let consumers align asynchronous partial/final transcripts with
/// the exact open audio segment they came from.
public enum RecognitionEvent: Sendable {
    case speechStarted(segmentID: Int)
    /// Final transcript for one closed speech segment. Empty transcripts are
    /// still delivered: listeners need the completion signal to retire live-count
    /// placeholders even when there was nothing to count.
    case transcript(String, segmentID: Int, detail: SegmentTranscription? = nil)
    /// Volatile whole-segment partial transcript — display/live-count only,
    /// never committed into the positional SessionEngine event stream.
    case partialTranscript(String, segmentID: Int)
    case speechEnded(segmentID: Int)
    /// Forced cap split: continuous speech moved from a closed segment id into
    /// a fresh open segment id without a speech-ended boundary.
    case segmentRebased(segmentID: Int)
    case error(String)
    /// the input device capture is bound to changed (bluetooth connect, etc.)
    case deviceChanged(String)
}

/// A recognition backend: audio in, transcript events out.
/// Implementations: NawahCoreML (primary), future others.
/// The engine never sees audio — backends own the whole audio-to-text path.
public protocol DhikrRecognizer: AnyObject, Sendable {
    var events: AsyncStream<RecognitionEvent> { get }
    func start() async throws
    func stop() async
}
