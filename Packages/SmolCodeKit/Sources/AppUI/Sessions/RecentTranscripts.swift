import AppCore
import Foundation
import ReadModel

/// The transcripts left last, as they were: rows, decoded content, what was opened, measured heights. Going back to one shows it
/// at once. One pushed out leaves its outline (`RecentOutlines`), so reopening it only decodes and measures what's on screen.
@MainActor
final class RecentTranscripts {
    static let limit = 6
    private let budget: Int
    private var kept: [(model: TranscriptModel, bytes: Int)] = []
    let outlines: RecentOutlines
    let places = ReadingPlaces()

    init(outlines: RecentOutlines = RecentOutlines(), budget: Int = 8 << 20) {
        self.outlines = outlines
        self.budget = budget
    }

    /// A closed transcript. A fork's preview isn't kept: it's another file's conversation.
    func keep(_ model: TranscriptModel) {
        kept.removeAll { $0.model.sessionID == model.sessionID }
        let bytes = model.outlineBytes
        guard model.preview == nil, bytes <= budget else { return model.saveOutline() }
        model.closed()
        kept.append((model, bytes))
        while kept.count > Self.limit || kept.reduce(0, { $0 + $1.bytes }) > budget { kept.removeFirst().model.saveOutline() }
    }

    /// The Session's transcript as it was left, if its file is still that conversation (it may have grown).
    func take(_ id: SessionID, file: URL) -> TranscriptModel? {
        guard let i = kept.firstIndex(where: { $0.model.sessionID == id }) else { return nil }
        let model = kept.remove(at: i).model
        return model.fileURL == file && model.isStillItsFile ? model : nil
    }

    func holds(_ model: TranscriptModel) -> Bool { kept.contains { $0.model === model } }
}

/// Where the user left each Session's transcript, while the app runs. Not there: at its end.
@MainActor
final class ReadingPlaces {
    /// The first row on screen, and how far its top was from the view's.
    struct Place: Equatable {
        var file: URL
        var row: ByteOffset
        var offset: CGFloat
        /// The last row then, if the view was near enough to the end to follow it: with more after it, the Session opens at its end.
        var followed: TranscriptRow?
    }
    private var places: [SessionID: Place] = [:]
    subscript(_ id: SessionID) -> Place? {
        get { places[id] }
        set { places[id] = newValue }
    }
}
