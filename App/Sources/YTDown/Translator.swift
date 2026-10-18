import SwiftUI
import Translation

/// One subtitle block (SRT numbering, "00:00:01,000 --> 00:00:03,000", text).
struct SubtitleCue {
    var index: String
    var timing: String
    var text: String
}

enum SubtitleFile {
    static func parseSRT(_ raw: String) -> [SubtitleCue] {
        let s = raw.replacingOccurrences(of: "\r\n", with: "\n")
        return s.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard lines.count >= 3, lines[1].contains("-->") else { return nil }
            return SubtitleCue(index: lines[0], timing: lines[1], text: lines[2...].joined(separator: "\n"))
        }
    }

    static func renderSRT(_ cues: [SubtitleCue]) -> String {
        cues.map { "\($0.index)\n\($0.timing)\n\($0.text)\n" }.joined(separator: "\n")
    }

    static func renderVTT(_ cues: [SubtitleCue]) -> String {
        "WEBVTT\n\n" + cues.map { "\($0.timing.replacingOccurrences(of: ",", with: "."))\n\($0.text)\n" }.joined(separator: "\n")
    }
}

/// Bridges the async subtitle jobs to Apple's on-device Translation framework, which only hands out a
/// `TranslationSession` inside a SwiftUI `.translationTask` (see `TranslationHost`). Jobs run one at a time.
@MainActor
final class TranslationBroker: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?

    private struct Job {
        let texts: [String]
        let cont: CheckedContinuation<[String], Error>
    }
    private var job: Job?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    func translate(_ texts: [String], from source: String, to target: String = "ko") async throws -> [String] {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        return try await withCheckedThrowingContinuation { cont in
            job = Job(texts: texts, cont: cont)
            let new = TranslationSession.Configuration(source: Locale.Language(identifier: source),
                                                       target: Locale.Language(identifier: target))
            if configuration == new { configuration?.invalidate() } else { configuration = new }
        }
    }

    /// Called from the view's translationTask once a session is available.
    func run(_ session: TranslationSession) async {
        guard let job else { return }
        self.job = nil
        do {
            let requests = job.texts.enumerated().map {
                TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
            }
            let responses = try await session.translations(from: requests)
            var out = job.texts
            for r in responses {
                if let i = r.clientIdentifier.flatMap({ Int($0) }), out.indices.contains(i) { out[i] = r.targetText }
            }
            job.cont.resume(returning: out)
        } catch {
            job.cont.resume(throwing: Failure(errorDescription: "번역 실패: \(error.localizedDescription)"))
        }
    }
}

/// Invisible view that owns the `.translationTask`; put it in the window's background.
struct TranslationHost: View {
    @ObservedObject var broker: TranslationBroker
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(broker.configuration) { session in
                await broker.run(session)
            }
    }
}
