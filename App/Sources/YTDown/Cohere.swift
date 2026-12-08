import CryptoKit
import Foundation

/// Optional speech recognition engine with Cohere Transcribe 2.0 (Apache-2.0), run by PyTorch/transformers in a Python helper
/// (`cohere_sub.py`, bundled next to whisper_sub). Nothing is bundled: on first use the app downloads a standalone
/// Python, installs the pinned packages with pip and downloads the model (about 4.3 GB) from Hugging Face into the folder shared by all apps (`~/Library/Application Support/SharedAI`).
/// Apple Silicon only: current PyTorch releases have no Intel Mac builds.
enum CohereError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

enum Cohere {
    struct ModelFile { let name: String; let size: Int64; let sha256: String }

    private static let revision = "48365bd792a8542f8a833ee468c261106a9dc80d"
    private static let modelBase = "https://huggingface.co/CohereLabs/cohere-transcribe-2.0/resolve/\(revision)/"
    static let files: [ModelFile] = [
        .init(name: "config.json", size: 1_938, sha256: "ef82fbeab78cb16d616784ca68a0b718c1fefde75bb22de1703fb7a9fa006a68"),
        .init(name: "generation_config.json", size: 250, sha256: "66f1c7bee7c16a0ec29b660a9c178693aa3aebc527b5b49491eae5485f947bf4"),
        .init(name: "processor_config.json", size: 1_187, sha256: "c6b8badb39b4621af0348edf9c2fca088ff178d8b6e664933c5023ced493b773"),
        .init(name: "tokenizer.json", size: 1_816_684, sha256: "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5"),
        .init(name: "tokenizer_config.json", size: 4_238, sha256: "9acb489676f6933e83f121cb0974d1f055b283dca5b7bf7c99cc647c7942abc3"),
        .init(name: "special_tokens_map.json", size: 4_086, sha256: "d385b32b139031cd70ae6d5010b6ad47803e4e5e672418a8e2a10353eddb09bf"),
        .init(name: "chat_template.jinja", size: 1_921, sha256: "54a355aeca36937a3152140f93316847497717c68bdcbd534ec0db154812746c"),
        .init(name: "alignment_tokenizer/tokenizer.json", size: 1_639_617, sha256: "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587"),
        .init(name: "alignment_tokenizer/tokenizer_config.json", size: 269, sha256: "0c661b8af99274bf302673793b8e85ae90050d330a8be42cf121f61c64c75f68"),
        .init(name: "model.safetensors", size: 4_294_823_566, sha256: "fa297096a0ca09110b7d21c89a8987ed5e8bfbd377809221dd45f0da11319e30"),
    ]
    static var modelSize: Int64 { files.reduce(0) { $0 + $1.size } }

    // The standalone Python is pinned by SHA-256; pip pins the package versions (PyPI serves its own hashes over HTTPS).
    private static let pythonURL = URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/20261201/cpython-3.12.16%2B20261201-aarch64-apple-darwin-install_only.tar.gz")!
    private static let pythonSHA256 = "0e261d16dc690890b864c7e4895dd353b2b90d53177822ad3c16c5949e1417c2"
    private static let pythonSize: Int64 = 25_406_868
    private static let requirements = ["torch==2.11.0", "torchaudio==2.11.0", "transformers==5.27.0", "numpy"]
    /// Rough size of the Python runtime and packages, shown in the confirmation.
    static let packSize: Int64 = 600 * 1024 * 1024

    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SharedAI", isDirectory: true)
    }
    static var packFolder: URL { root.appendingPathComponent("Runtimes/cohere", isDirectory: true) }
    static var modelFolder: URL { root.appendingPathComponent("Models/cohere-transcribe-2.0", isDirectory: true) }
    private static var pythonExecutable: URL { packFolder.appendingPathComponent("python/bin/python3") }
    private static var sitePackages: URL { packFolder.appendingPathComponent("site", isDirectory: true) }
    private static var marker: URL { packFolder.appendingPathComponent("pack.json") }

    /// True on Apple Silicon.
    static var isSupported: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }
    static var packInstalled: Bool {
        // reuse whatever runtime another app installed (any variant)
        FileManager.default.isExecutableFile(atPath: pythonExecutable.path) && FileManager.default.fileExists(atPath: marker.path)
    }
    static var modelInstalled: Bool {
        files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: modelFolder.appendingPathComponent(file.name).path)[.size] as? Int64) ?? nil
            return size == file.size
        }
    }
    static var isInstalled: Bool { packInstalled && modelInstalled }

    /// The helper script is bundled in Contents/Resources/tools (see embed.sh).
    static var scriptPath: String { Tools.bundled + "/cohere_sub.py" }
    static var pythonPath: String { pythonExecutable.path }
    static var pythonPathEnvironment: [String: String] {
        ["PYTHONPATH": sitePackages.path, "PYTHONHOME": "", "PYTHONDONTWRITEBYTECODE": "1", "PYTORCH_ENABLE_MPS_FALLBACK": "1", "TOKENIZERS_PARALLELISM": "false"]
    }

    // MARK: Downloads

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let report: @Sendable (Int64) -> Void
        init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) { report(totalBytesWritten) }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads `url` to a temporary file, checks status and SHA-256, and moves it to `destination`.
    private static func fetch(_ url: URL, sha256 expected: String, to destination: URL, failure: String,
                              progress: @escaping @Sendable (Int64) -> Void) async throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let (downloaded, response) = try await URLSession.shared.download(from: url, delegate: DownloadProgress(progress))
        // other apps share this folder: stage under a unique ".part-<random>" name, verify, then rename into place
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".part-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: downloaded); try? FileManager.default.removeItem(at: temporary) }
        try? FileManager.default.removeItem(at: temporary)
        try FileManager.default.moveItem(at: downloaded, to: temporary)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CohereError.message(failure + " 네트워크 연결을 확인해주세요.")
        }
        guard try sha256(of: temporary) == expected else { throw CohereError.message(failure + " 파일 검증에 실패했습니다. 다시 시도해주세요.") }
        if FileManager.default.fileExists(atPath: destination.path) { try? FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    static func downloadModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        var finished: Int64 = 0
        let total = modelSize
        for file in files {
            let destination = modelFolder.appendingPathComponent(file.name)
            let existing = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? nil
            if existing == file.size { finished += file.size; progress(Double(finished) / Double(total)); continue }
            let base = finished
            try await fetch(URL(string: modelBase + file.name)!, sha256: file.sha256, to: destination, failure: "Cohere 모델(\(file.name))을 내려받지 못했습니다.") {
                progress(min(1, Double(base + $0) / Double(total)))
            }
            finished += file.size
        }
    }

    // MARK: Python runtime

    private final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = ""
        private var text = ""
        let onLine: @Sendable (String) -> Void
        init(_ onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }
        func feed(_ data: Data) {
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            text += chunk
            if text.count > 4000 { text = String(text.suffix(2000)) }
            pending += chunk
            var lines: [String] = []
            while let newline = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
                lines.append(String(pending[..<newline]))
                pending.removeSubrange(...newline)
            }
            lock.unlock()
            for line in lines where !line.isEmpty { onLine(line) }
        }
        var tail: String { lock.lock(); defer { lock.unlock() }; return text }
    }

    private static func run(_ executable: URL, _ arguments: [String], directory: URL? = nil, extraEnvironment: [String: String] = [:],
                            failure: String, onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in ["PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8", "PYTHONDONTWRITEBYTECODE": "1", "PIP_PROGRESS_BAR": "off",
                             "PYTORCH_ENABLE_MPS_FALLBACK": "1", "TOKENIZERS_PARALLELISM": "false"].merging(extraEnvironment, uniquingKeysWith: { $1 }) {
            environment[key] = value
        }
        environment["PYTHONHOME"] = nil
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let buffer = LineBuffer(onLine)
        pipe.fileHandleForReading.readabilityHandler = { buffer.feed($0.availableData) }
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
        pipe.fileHandleForReading.readabilityHandler = nil
        try Task.checkCancellation()
        guard status == 0 else { throw CohereError.message(failure + "\n\n" + String(buffer.tail.suffix(600))) }
    }

    /// Installs the standalone Python and the pinned packages. `progress` gets a status text and a 0...1 value.
    static func installPack(progress: @escaping @Sendable (String, Double) -> Void) async throws {
        guard isSupported else { throw CohereError.message("Cohere 음성 인식은 Apple Silicon Mac에서만 사용할 수 있습니다.") }
        let fileManager = FileManager.default
        let unique = UUID().uuidString.prefix(8)
        let staging = packFolder.deletingLastPathComponent().appendingPathComponent("cohere.new-\(unique)", isDirectory: true)
        let archive = packFolder.deletingLastPathComponent().appendingPathComponent("cohere-python.tar.gz.part-\(unique)")
        defer { try? fileManager.removeItem(at: staging); try? fileManager.removeItem(at: archive) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

        progress("Python을 내려받는 중…", 0.02)
        try await fetch(pythonURL, sha256: pythonSHA256, to: archive, failure: "Python을 내려받지 못했습니다.") {
            progress("Python을 내려받는 중…", 0.02 + 0.06 * min(1, Double($0) / Double(pythonSize)))
        }
        try await run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", staging.path], failure: "Python을 풀지 못했습니다.")
        let python = staging.appendingPathComponent("python/bin/python3")
        let site = staging.appendingPathComponent("site", isDirectory: true)
        try fileManager.createDirectory(at: site, withIntermediateDirectories: true)

        progress("필요한 구성 요소를 설치하는 중… (시간이 걸립니다)", 0.1)
        let steps = StepCounter()
        try await run(python, ["-m", "pip", "install", "--no-input", "--disable-pip-version-check", "--no-warn-script-location", "--target", site.path] + requirements,
                      directory: staging, failure: "음성 인식 구성 요소를 설치하지 못했습니다.") { line in
            if line.hasPrefix("Downloading ") || line.hasPrefix("  Downloading ") { steps.increment() }
            if line.hasPrefix("Installing collected packages") { progress("구성 요소를 설치하는 중…", 0.9) }
            else if steps.value > 0 { progress("필요한 구성 요소를 내려받는 중… (\(steps.value))", min(0.88, 0.1 + Double(steps.value) * 0.04)) }
        }
        progress("설치를 확인하는 중…", 0.95)
        try await run(python, ["-c", "import torch, torchaudio, transformers; print(torch.__version__, torch.backends.mps.is_available())"],
                      directory: staging, extraEnvironment: ["PYTHONPATH": site.path], failure: "음성 인식 구성 요소를 불러오지 못했습니다.")
        try Data(#"{"torch":"2.11.0","transformers":"5.27.0"}"#.utf8).write(to: staging.appendingPathComponent("pack.json"))
        // another app may have finished the same install meanwhile: keep theirs, discard ours
        if !packInstalled {
            try? fileManager.removeItem(at: packFolder)
            try fileManager.moveItem(at: staging, to: packFolder)
        }
        progress("설치 완료", 1)
    }

    private final class StepCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }
}
