import Foundation
import SwiftUI

/// Embedded tools live in Contents/Resources/tools. yt-dlp is copied to Application Support on first
/// launch so it can update itself (`yt-dlp -U`) without touching the signed app bundle.
enum Tools {
    static var bundled: String { (Bundle.main.resourcePath ?? ".") + "/tools" }
    static var support: String {
        NSHomeDirectory() + "/Library/Application Support/YTDown"
    }
    static var supportYtdlp: String { support + "/yt-dlp" }
    /// Updatable copy in Application Support when usable, otherwise the bundled binary itself.
    static var ytdlp: String {
        FileManager.default.isExecutableFile(atPath: supportYtdlp) ? supportYtdlp : bundled + "/yt-dlp_macos"
    }
    static var whisper: String { bundled + "/whisper_sub/whisper_sub" }

    private static func run(_ exe: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }

    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: support, withIntermediateDirectories: true)
        // A copied/downloaded app may carry quarantine flags and lose exec bits; repair both.
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", bundled])
        for t in ["yt-dlp_macos", "ffmpeg", "deno", "whisper_sub/whisper_sub"] {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundled + "/" + t)
        }
        let src = bundled + "/yt-dlp_macos"
        guard fm.fileExists(atPath: src) else { return }
        if !fm.isExecutableFile(atPath: supportYtdlp) {
            try? fm.removeItem(atPath: supportYtdlp)
            try? fm.copyItem(atPath: src, toPath: supportYtdlp)
            run("/usr/bin/xattr", ["-c", supportYtdlp])
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: supportYtdlp)
        }
    }

    static var missing: [String] {
        [ytdlp, whisper, bundled + "/ffmpeg", bundled + "/deno"]
            .filter { !FileManager.default.isExecutableFile(atPath: $0) }
            .map { ($0 as NSString).lastPathComponent }
    }

    /// Bundled tools (ffmpeg, deno) go first on PATH so yt-dlp finds them.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = bundled + ":/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    static var ready: Bool {
        missing.isEmpty
    }
}

struct Options {
    var outDir: String
    var format: String          // mp4 / mp3
    var resolution: String      // best / 1080 / 720 / 480
    var subtitles: Bool
    var model: String
    var engine = "whisper"      // whisper / cohere (Cohere Transcribe 2.0, ko/en only)
    var language: String        // "" = auto
    var translate: String       // "" none / "en" (Whisper) / "ko" (Whisper + on-device Translation)
    var srt: Bool
    var vtt: Bool
    var playlistFull = false  // treat watch?v=…&list=… as the whole playlist
    var prefix = ""         // filename prefix, e.g. playlist index "03 - "
    var audioKbps = 0       // 0 = best; otherwise max audio bitrate (mp4) / mp3 bitrate
    var tag = ""            // filename suffix, e.g. " [1080p]" when several resolutions are picked
    var docx = false        // subtitle text only (no time codes) as Word
    var hwpx = false        // ... and as Hangul
}

struct VideoChoice: Identifiable {
    let height: Int
    let size: Int64?
    var id: Int { height }
    var label: String {
        guard let size else { return "\(height)p" }
        return "\(height)p  (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))"
    }
}

struct Analysis {
    let url: String
    let title: String
    let duration: Int
    let videos: [VideoChoice]   // highest first
    let audioKbps: [Int]        // available audio bitrates, highest first
}

enum Status: String {
    case queued = "대기", downloading = "다운로드 중", transcribing = "자막 생성 중"
    case done = "완료", failed = "실패"
}

@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    let id = UUID()
    let source: String          // URL, or local file path for subtitle-only jobs
    let localOnly: Bool
    let opts: Options
    @Published var title: String
    @Published var status: Status = .queued
    @Published var progress: Double = 0
    @Published var detail = ""
    @Published var filePath: String?
    var process: Process?
    var cancelled = false

    init(source: String, localOnly: Bool, opts: Options) {
        self.source = source
        self.localOnly = localOnly
        self.opts = opts
        self.title = localOnly ? (source as NSString).lastPathComponent : source
        if localOnly { filePath = source }
    }
}

/// Splits streamed output on \n and \r (yt-dlp / tqdm both redraw with \r).
private final class LineBuffer {
    private var data = Data()
    private let lock = NSLock()
    func feed(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let i = data.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: data[data.startIndex..<i], as: UTF8.self)
            data.removeSubrange(data.startIndex...i)
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }
}

@MainActor
final class Manager: ObservableObject {
    @Published var items: [DownloadItem] = []
    @Published var ytdlpVersion = ""
    @Published var updateMessage = ""
    @Published var updating = false
    @Published var info = ""
    @Published var analysis: Analysis?
    @Published var analyzing = false
    @Published var analyzeError = ""
    let broker = TranslationBroker()
    @Published var cohereInstalled = Cohere.isInstalled
    @Published var cohereBusy = false
    @Published var cohereMessage = ""
    @Published var cohereProgress = 0.0
    private var running = 0

    init() {
        Tools.prepare()
        refreshVersion()
    }

    /// Downloads the Python runtime, packages and model for the Cohere engine (the caller asked the user first).
    func installCohere() {
        guard !cohereBusy else { return }
        cohereBusy = true
        cohereProgress = 0
        cohereMessage = "Cohere 설치 준비 중…"
        Task {
            do {
                if !Cohere.packInstalled {
                    try await Cohere.installPack { text, value in
                        Task { @MainActor in self.cohereMessage = text; self.cohereProgress = value * 0.2 }
                    }
                }
                if !Cohere.modelInstalled {
                    cohereMessage = "Cohere 모델을 내려받는 중… (약 4.3GB)"
                    try await Cohere.downloadModel { value in
                        Task { @MainActor in
                            self.cohereProgress = 0.2 + 0.8 * value
                            self.cohereMessage = "Cohere 모델을 내려받는 중… \(Int(value * 100))%"
                        }
                    }
                }
                cohereMessage = "Cohere 설치 완료"
                cohereProgress = 1
            } catch {
                cohereMessage = "Cohere 설치 실패: " + error.localizedDescription
            }
            cohereInstalled = Cohere.isInstalled
            cohereBusy = false
        }
    }

    func refreshVersion() {
        Task {
            let r = await capture(Tools.ytdlp, ["--version"])
            ytdlpVersion = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Self-update the installed yt-dlp from the official GitHub release.
    func updateYtdlp() {
        guard !updating else { return }
        updating = true
        updateMessage = "업데이트 확인 중…"
        Task {
            let r = await capture(Tools.ytdlp, ["-U"])
            let last = r.out.split(separator: "\n").last.map(String.init) ?? ""
            updateMessage = r.code == 0 ? last : "업데이트 실패: \(last)"
            updating = false
            refreshVersion()
        }
    }

    private func capture(_ exe: String, _ args: [String]) async -> (code: Int32, out: String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = Tools.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { cont.resume(returning: (-1, error.localizedDescription)); return }
            DispatchQueue.global().async {
                let d = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: (p.terminationStatus, String(decoding: d, as: UTF8.self)))
            }
        }
    }

    /// Reads the available resolutions / audio bitrates of a single video (no download).
    func analyze(url: String) {
        guard !analyzing else { return }
        analyzing = true
        analysis = nil
        analyzeError = ""
        Task {
            defer { analyzing = false }
            let r = await capture(Tools.ytdlp, ["-J", "--no-playlist", "--no-warnings", url])
            guard r.code == 0, let start = r.out.firstIndex(of: "{"),
                  let json = try? JSONSerialization.jsonObject(with: Data(r.out[start...].utf8)) as? [String: Any],
                  let formats = json["formats"] as? [[String: Any]] else {
                analyzeError = "분석 실패: " + (r.out.split(separator: "\n").last(where: { $0.hasPrefix("ERROR") }).map(String.init) ?? "정보를 가져오지 못했습니다")
                return
            }
            var sizes: [Int: Int64?] = [:]
            var abrs = Set<Int>()
            for f in formats {
                let vcodec = f["vcodec"] as? String ?? "none"
                let acodec = f["acodec"] as? String ?? "none"
                if vcodec != "none", let h = f["height"] as? Int {
                    let size = (f["filesize"] as? NSNumber ?? f["filesize_approx"] as? NSNumber)?.int64Value
                    if let old = sizes[h] { sizes[h] = max(old ?? 0, size ?? 0) == 0 ? nil : max(old ?? 0, size ?? 0) }
                    else { sizes[h] = size }
                } else if vcodec == "none", acodec != "none", let abr = (f["abr"] as? NSNumber)?.doubleValue, abr > 0 {
                    abrs.insert([48, 64, 96, 128, 160, 192, 256, 320].first { Double($0) >= abr.rounded() } ?? Int(abr.rounded()))   // bucket to tidy bitrate steps
                }
            }
            guard !sizes.isEmpty || !abrs.isEmpty else { analyzeError = "다운로드 가능한 형식이 없습니다"; return }
            analysis = Analysis(url: url,
                                title: json["title"] as? String ?? url,
                                duration: (json["duration"] as? NSNumber)?.intValue ?? 0,
                                videos: sizes.keys.sorted(by: >).map { VideoChoice(height: $0, size: sizes[$0] ?? nil) },
                                audioKbps: abrs.sorted(by: >))
        }
    }

    /// Queues one download per picked resolution (mp4) or a single mp3.
    func addAnalyzed(_ a: Analysis, heights: [Int], opts: Options) {
        if opts.format == "mp3" {
            items.append(DownloadItem(source: a.url, localOnly: false, opts: opts))
        } else {
            for h in heights.sorted(by: >) {
                var o = opts
                o.resolution = String(h)
                o.tag = heights.count > 1 ? " [\(h)p]" : ""
                let item = DownloadItem(source: a.url, localOnly: false, opts: o)
                item.title = a.title + " (\(h)p)"
                items.append(item)
            }
        }
        pump()
    }

    var maxConcurrent: Int {
        let v = UserDefaults.standard.integer(forKey: "concurrent")
        return v > 0 ? v : 3
    }

    func add(urls: [String], opts: Options) {
        for u in urls.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !u.isEmpty {
            if Self.isPlaylist(u, full: opts.playlistFull) {
                expandPlaylist(u, opts)
            } else {
                items.append(DownloadItem(source: u, localOnly: false, opts: opts))
            }
        }
        pump()
    }

    /// A pure playlist link (…/playlist?list=…, or list= without a video id).
    /// A watch?v=…&list=… link is the single video unless `full` is set.
    static func isPlaylist(_ u: String, full: Bool = false) -> Bool {
        guard let c = URLComponents(string: u), let q = c.queryItems else { return false }
        let hasList = q.contains { $0.name == "list" }
        let hasVideo = q.contains { $0.name == "v" }
        return hasList && (full || c.path.hasSuffix("/playlist") || !hasVideo)
    }

    /// Lists the playlist (no download) and queues each entry into a folder named after the playlist.
    private func expandPlaylist(_ url: String, _ opts: Options) {
        Task {
            info = "재생목록 확인 중…"
            let sep = "\u{1F}"
            let r = await capture(Tools.ytdlp, ["--flat-playlist", "--yes-playlist", "--print",
                "%(playlist_title)s\(sep)%(playlist_index)s\(sep)%(url)s\(sep)%(title)s", url])
            let rows = r.out.split(separator: "\n").map { $0.components(separatedBy: sep) }.filter { $0.count == 4 }
            guard !rows.isEmpty else {
                info = "재생목록에서 영상을 찾지 못했습니다"
                return
            }
            let name = rows[0][0].replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            let folder = (opts.outDir as NSString).appendingPathComponent(name.isEmpty ? "Playlist" : name)
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for row in rows {
                var o = opts
                o.outDir = folder
                o.prefix = "\(row[1]) - "
                let item = DownloadItem(source: row[2], localOnly: false, opts: o)
                item.title = "[\(row[1])] " + row[3]
                items.append(item)
            }
            info = "재생목록 '\(name)' \(rows.count)개 추가"
            pump()
        }
    }

    func addLocal(files: [URL], opts: Options) {
        for f in files { items.append(DownloadItem(source: f.path, localOnly: true, opts: opts)) }
        pump()
    }

    func cancel(_ item: DownloadItem) {
        item.cancelled = true
        item.process?.terminate()
        if item.status == .queued { item.status = .failed; item.detail = "취소됨" }
    }

    func remove(_ item: DownloadItem) {
        cancel(item)
        items.removeAll { $0.id == item.id }
    }

    func clearFinished() {
        items.removeAll { $0.status == .done || $0.status == .failed }
    }

    private func pump() {
        while running < maxConcurrent, let next = items.first(where: { $0.status == .queued && !$0.cancelled }) {
            running += 1
            next.status = next.localOnly ? .transcribing : .downloading
            Task {
                await run(next)
                running -= 1
                pump()
            }
        }
    }

    private func run(_ item: DownloadItem) async {
        if !item.localOnly {
            let ok = await download(item)
            if !ok { return }
        }
        if item.opts.subtitles || item.localOnly {
            await transcribe(item)
        } else {
            item.status = .done
            item.progress = 1
        }
    }

    // MARK: yt-dlp

    private func download(_ item: DownloadItem) async -> Bool {
        let o = item.opts
        var args = ["--newline", "--no-playlist", "--no-quiet", "--no-simulate",
                    "--progress-template", "download:PROG %(progress._percent_str)s",
                    "--print", "before_dl:TITLE %(title)s",
                    "--print", "after_move:FILE %(filepath)s",
                    "-P", o.outDir, "-o", "\(o.prefix)%(title).150B\(o.tag).%(ext)s"]
        if o.format == "mp3" {
            args += ["-x", "--audio-format", "mp3", "--audio-quality", o.audioKbps > 0 ? "\(o.audioKbps)K" : "0"]
        } else {
            let h = o.resolution == "best" ? "" : "[height<=\(o.resolution)]"
            let a = o.audioKbps > 0 ? "[abr<=\(o.audioKbps)]" : ""
            args += ["-f", "bv*\(h)+ba\(a)/bv*\(h)+ba/b\(h)", "--merge-output-format", "mp4"]
        }
        args.append(item.source)

        var errTail = ""
        let code = await exec(item, Tools.ytdlp, args) { line in
            if line.hasPrefix("PROG ") {
                let pct = line.dropFirst(5).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
                if let v = Double(pct) { item.progress = v / 100 }
            } else if line.hasPrefix("TITLE ") {
                item.title = String(line.dropFirst(6))
            } else if line.hasPrefix("FILE ") {
                item.filePath = String(line.dropFirst(5))
            } else if line.hasPrefix("ERROR") {
                errTail = line
            }
        }
        if code != 0 || item.filePath == nil {
            item.status = .failed
            item.detail = item.cancelled ? "취소됨" : (errTail.isEmpty ? "yt-dlp 종료 코드 \(code)" : errTail)
            return false
        }
        item.progress = 1
        return true
    }

    // MARK: Whisper

    private func transcribe(_ item: DownloadItem) async {
        guard let file = item.filePath else { return }
        let o = item.opts
        item.status = .transcribing
        item.progress = 0
        item.detail = "모델 준비 중…"
        var formats: [String] = []
        if o.srt { formats.append("srt") }
        if o.vtt { formats.append("vtt") }
        if formats.isEmpty || (o.translate == "ko" && !formats.contains("srt")) || ((o.docx || o.hwpx) && !formats.contains("srt")) {
            formats.insert("srt", at: 0)
        }
        let cohere = o.engine == "cohere"
        var args = [file, "-f", formats.joined(separator: ","), "--overwrite"]
        if cohere {
            guard Cohere.isInstalled else {
                item.status = .failed
                item.detail = "Cohere가 설치되어 있지 않습니다 (자막 설정에서 엔진을 다시 선택하면 설치합니다)"
                return
            }
            args = [Cohere.scriptPath, "--model", Cohere.modelFolder.path] + args
            if o.language == "ko" || o.language == "en" { args += ["-l", o.language] }
        } else {
            args += ["-m", o.model]
            if !o.language.isEmpty { args += ["-l", o.language] }
            if o.translate == "en" { args.append("--translate") }
        }

        var tail = ""
        var srcLang = ""
        let code = await exec(item, cohere ? Cohere.pythonPath : Tools.whisper, args, extraEnv: cohere ? Cohere.pythonPathEnvironment : [:]) { line in
            if line.hasPrefix("Detected language") { item.detail = line }
            else if line.contains("no speech") { tail = "음성이 감지되지 않았습니다" }
            else if line.hasPrefix("done") {
                item.detail = "자막 저장: " + line
                if let r = line.range(of: #"\(([^)]+)\)"#, options: .regularExpression) {
                    srcLang = String(line[r].dropFirst().dropLast())
                }
            }
            else if line.hasPrefix("progress "), let r = line.range(of: #"(\d+)/(\d+)"#, options: .regularExpression) {
                let p = line[r].split(separator: "/").compactMap { Double($0) }
                if p.count == 2, p[1] > 0 { item.progress = p[0] / p[1]; item.detail = "음성 인식 (Cohere) \(Int(p[0] / p[1] * 100))%" }
            }
            else if let r = line.range(of: #"(\d+)%\|"#, options: .regularExpression),
                    let v = Double(line[r].dropLast(2)) { item.progress = v / 100; item.detail = "음성 인식 \(Int(v))%" }
        }
        if code == 0 {
            let base = (file as NSString).deletingPathExtension
            var docStem = (base as NSString).lastPathComponent
            var docCues: [SubtitleCue]?
            if o.translate == "ko", tail.isEmpty, !srcLang.isEmpty, srcLang != "ko" {
                item.progress = 0
                item.detail = "한국어로 번역 중… (처음이면 언어 팩 다운로드 창이 뜰 수 있습니다)"
                do {
                    docCues = try await translateToKorean(file: file, from: srcLang, vtt: o.vtt)
                    docStem += ".ko"
                    item.detail = "한국어 자막 저장: " + docStem + ".srt"
                } catch {
                    item.status = .failed
                    item.detail = error.localizedDescription
                    return
                }
            }
            if (o.docx || o.hwpx) && tail.isEmpty {
                do {
                    if docCues == nil { docCues = SubtitleFile.parseSRT(try String(contentsOfFile: base + ".srt", encoding: .utf8)) }
                    let lines = (docCues ?? []).map { $0.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }
                    let dir = (file as NSString).deletingLastPathComponent
                    var saved: [String] = []
                    for (kind, ext, on) in [(Documents.Kind.docx, "docx", o.docx), (.hwpx, "hwpx", o.hwpx)] where on {
                        try Documents.write(kind, lines: lines, to: URL(fileURLWithPath: dir).appendingPathComponent("\(docStem).\(ext)"))
                        saved.append("\(docStem).\(ext)")
                    }
                    item.detail += " · " + saved.joined(separator: ", ")
                } catch {
                    item.status = .failed
                    item.detail = "문서 저장 실패: " + error.localizedDescription
                    return
                }
            }
            if !o.srt { try? FileManager.default.removeItem(atPath: base + ".srt") }   // only an intermediate for documents / translation
            item.status = .done
            item.progress = 1
            if !tail.isEmpty { item.detail = tail }
        } else {
            item.status = .failed
            item.detail = item.cancelled ? "취소됨" : "자막 생성 실패 (코드 \(code))"
        }
    }

    /// Translates `<video>.srt` (spoken language) into `<video>.ko.srt` (+ `.ko.vtt`) with the on-device model.
    @discardableResult
    private func translateToKorean(file: String, from lang: String, vtt: Bool) async throws -> [SubtitleCue] {
        let base = (file as NSString).deletingPathExtension
        let raw = try String(contentsOfFile: base + ".srt", encoding: .utf8)
        var cues = SubtitleFile.parseSRT(raw)
        guard !cues.isEmpty else { return cues }
        let out = try await broker.translate(cues.map(\.text), from: lang)
        for i in cues.indices { cues[i].text = out[i] }
        try SubtitleFile.renderSRT(cues).write(toFile: base + ".ko.srt", atomically: true, encoding: .utf8)
        if vtt { try SubtitleFile.renderVTT(cues).write(toFile: base + ".ko.vtt", atomically: true, encoding: .utf8) }
        return cues
    }

    // MARK: process helper

    private func exec(_ item: DownloadItem, _ exe: String, _ args: [String], extraEnv: [String: String] = [:],
                      onLine: @escaping @MainActor (String) -> Void) async -> Int32 {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = Tools.environment.merging(extraEnv) { $1 }.filter { !($0.key == "PYTHONHOME" && $0.value.isEmpty) }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            let buf = LineBuffer()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { return }
                let lines = buf.feed(d)
                if lines.isEmpty { return }
                Task { @MainActor in lines.forEach(onLine) }
            }
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                // flush remaining output before reporting completion
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                let lines = buf.feed(rest + Data([10]))
                Task { @MainActor in
                    lines.forEach(onLine)
                    cont.resume(returning: proc.terminationStatus)
                }
            }
            do {
                try p.run()
                item.process = p
            } catch {
                item.detail = "실행 실패: \(error.localizedDescription)"
                cont.resume(returning: -1)
            }
        }
    }
}
