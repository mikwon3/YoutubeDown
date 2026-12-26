import SwiftUI
import AppKit
import CryptoKit

/// Self-updater: reads the latest GitHub release, downloads `YTDown.zip`, checks it, then swaps the running app
/// bundle with a small helper script after the app quits and relaunches it.
@MainActor
final class Updater: ObservableObject {
    struct Release {
        let version: String
        let notes: String
        let url: URL
        let size: Int64
        let sha256: String?     // from the release asset's "digest" when GitHub provides it
    }

    enum State: Equatable {
        case idle, checking, available, downloading, installing
        case upToDate(String)
        case failed(String)
    }

    @Published var state: State = .idle
    @Published var release: Release?
    @Published var progress = 0.0

    static let repo = "mikwon3/YoutubeDown"
    static let assetName = "YTDown.zip"
    static let autoKey = "autoUpdateCheck"
    private static let lastCheckKey = "lastUpdateCheck"

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Release metadata endpoint; `YTDOWN_UPDATE_API` overrides it (for testing against a local server).
    private var apiURL: URL {
        if let o = ProcessInfo.processInfo.environment["YTDOWN_UPDATE_API"], let u = URL(string: o) { return u }
        return URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
    }

    init() {
        UserDefaults.standard.register(defaults: [Self.autoKey: true])
    }

    // MARK: version helpers

    static func parts(_ v: String) -> [Int] {
        v.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Release from the GitHub "latest release" JSON; nil if it has no `YTDown.zip`.
    static func parseRelease(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let asset = assets.first(where: { $0["name"] as? String == assetName }),
              let link = asset["browser_download_url"] as? String, let url = URL(string: link) else { return nil }
        var sha: String?
        if let d = asset["digest"] as? String, d.hasPrefix("sha256:") { sha = String(d.dropFirst(7)).lowercased() }
        return Release(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")),
                       notes: json["body"] as? String ?? "", url: url,
                       size: (asset["size"] as? NSNumber)?.int64Value ?? 0, sha256: sha)
    }

    // MARK: check

    /// At launch: checks at most once a day, and only when the user left automatic checks on.
    func autoCheckIfDue() {
        let d = UserDefaults.standard
        guard d.bool(forKey: Self.autoKey) else { return }
        if let last = d.object(forKey: Self.lastCheckKey) as? Date, Date().timeIntervalSince(last) < 20 * 3600 { return }
        check(manual: false)
    }

    func check(manual: Bool) {
        guard state != .checking, state != .downloading, state != .installing else { return }
        state = .checking
        Task {
            do {
                var req = URLRequest(url: apiURL, timeoutInterval: 20)
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                req.setValue("YTDown/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200, let r = Self.parseRelease(data) else {
                    throw UpdateError("릴리스 정보를 읽지 못했습니다")
                }
                UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
                if Self.isNewer(r.version, than: Self.currentVersion) {
                    release = r
                    state = .available
                } else {
                    release = nil
                    state = manual ? .upToDate(Self.currentVersion) : .idle
                }
            } catch {
                state = manual ? .failed("업데이트 확인 실패: \(error.localizedDescription)") : .idle
            }
        }
    }

    // MARK: install

    struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }

    /// Download, verify, then hand over to the helper script and quit.
    func install() {
        guard let r = release else { return }
        switch state { case .available, .failed: break; default: return }
        let appPath = Bundle.main.bundlePath
        let parent = (appPath as NSString).deletingLastPathComponent
        guard appPath.hasSuffix(".app"), FileManager.default.isWritableFile(atPath: parent) else {
            state = .failed("이 위치(\(parent))에는 쓸 수 없어 자동 교체할 수 없습니다. 릴리스 페이지에서 직접 받아 주세요.")
            return
        }
        state = .downloading
        progress = 0
        Task {
            do {
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("YTDown-update-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent(Self.assetName)
                try await download(r.url, to: zip)

                state = .installing
                if let expected = r.sha256 {
                    let actual = try await Task.detached { try Self.sha256(of: zip) }.value
                    guard actual == expected else { throw UpdateError("내려받은 파일의 체크섬이 일치하지 않습니다") }
                }
                let staged = work.appendingPathComponent("staged", isDirectory: true)
                try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, staged.path])
                let newApp = staged.appendingPathComponent("YTDown.app")
                let plist = newApp.appendingPathComponent("Contents/Info.plist")
                guard let info = NSDictionary(contentsOf: plist),
                      let v = info["CFBundleShortVersionString"] as? String, v == r.version else {
                    throw UpdateError("내려받은 앱의 버전이 릴리스(\(r.version))와 다릅니다")
                }
                try await Self.run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])
                try Self.launchSwap(newApp: newApp.path, dest: appPath, work: work.path)
                NSApp.terminate(nil)
            } catch {
                state = .failed("업데이트 실패: \(error.localizedDescription)")
            }
        }
    }

    private func download(_ url: URL, to file: URL) async throws {
        let delegate = DownloadDelegate { [weak self] p in Task { @MainActor in self?.progress = p } }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            delegate.finish = { result in
                switch result {
                case .success(let tmp):
                    do { try FileManager.default.moveItem(at: tmp, to: file); cont.resume() } catch { cont.resume(throwing: error) }
                case .failure(let e): cont.resume(throwing: e)
                }
            }
            session.downloadTask(with: url).resume()
        }
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ exe: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                if proc.terminationStatus == 0 { cont.resume() }
                else { cont.resume(throwing: UpdateError("\((exe as NSString).lastPathComponent) 실행 실패 (\(proc.terminationStatus))")) }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    /// Waits for this process to exit, replaces the bundle (restoring the old one if copying fails), then reopens it.
    static let swapScript = """
    #!/bin/sh
    PID="$1"; NEW="$2"; DEST="$3"; WORK="$4"
    while kill -0 "$PID" 2>/dev/null; do sleep 0.3; done
    BAK="$DEST.old-$$"
    if mv "$DEST" "$BAK"; then
      if /usr/bin/ditto "$NEW" "$DEST"; then
        /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
        rm -rf "$BAK"
      else
        rm -rf "$DEST"; mv "$BAK" "$DEST"
      fi
    fi
    rm -rf "$WORK"
    /usr/bin/open "$DEST"
    """

    private static func launchSwap(newApp: String, dest: String, work: String) throws {
        let script = URL(fileURLWithPath: work).appendingPathComponent("swap.sh")
        try swapScript.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp, dest, work]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()   // keeps running after this app quits
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    var finish: ((Result<URL, Error>) -> Void)?
    private let onProgress: (Double) -> Void
    private var done = false
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
        if total > 0 { onProgress(Double(written) / Double(total)) }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !done else { return }
        if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, code != 200 {
            done = true
            finish?(.failure(Updater.UpdateError("다운로드 실패 (HTTP \(code))")))
            return
        }
        // the system deletes `location` when this returns, so keep a copy that outlives the callback
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("ytdown-dl-\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: location, to: keep); done = true; finish?(.success(keep)) }
        catch { done = true; finish?(.failure(error)) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, !done { done = true; finish?(.failure(error)) }
    }
}

/// Banner shown above the main window when a newer release exists (or while updating / on failure).
struct UpdateBanner: View {
    @ObservedObject var updater: Updater
    var busy: Bool

    var body: some View {
        switch updater.state {
        case .available:
            if let r = updater.release {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("새 버전 \(r.version) 사용 가능 (현재 \(Updater.currentVersion))").font(.callout.bold())
                        if !r.notes.isEmpty { Text(r.notes).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                        if busy { Text("진행 중인 다운로드·자막 작업은 업데이트하면 중단됩니다").font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Button("나중에") { updater.state = .idle }
                    Button("업데이트", action: updater.install).keyboardShortcut(.defaultAction)
                }.padding(10).background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        case .downloading:
            HStack { Text("업데이트 내려받는 중…").font(.callout); ProgressView(value: updater.progress) }
                .padding(10).background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .installing:
            HStack { ProgressView().controlSize(.small); Text("확인 후 설치 준비 중… 앱이 곧 다시 시작됩니다").font(.callout) }
                .padding(10).background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .failed(let m):
            HStack {
                Text(m).font(.callout).foregroundStyle(.red).lineLimit(3)
                Spacer()
                if updater.release != nil { Button("다시 시도", action: updater.install) }
                Button("닫기") { updater.state = updater.release == nil ? .idle : .available }
            }.padding(10).background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        default:
            EmptyView()
        }
    }
}
