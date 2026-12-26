import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var manager: Manager
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.autoKey) private var autoUpdate = true
    @AppStorage("outDir") private var outDir = NSHomeDirectory() + "/Movies/Mac Video Library"
    @AppStorage("format") private var format = "mp4"
    @AppStorage("resolution") private var resolution = "best"
    @AppStorage("concurrent") private var concurrent = 3
    @AppStorage("subtitles") private var subtitles = true
    @AppStorage("model") private var model = "turbo"
    @AppStorage("engine") private var engine = "whisper"
    @AppStorage("language") private var language = ""
    @AppStorage("translateTo") private var translate = ""
    @AppStorage("audioKbps") private var audioKbps = 0
    @AppStorage("srt") private var srt = true
    @AppStorage("vtt") private var vtt = false
    @AppStorage("docx") private var docx = false
    @AppStorage("hwpx") private var hwpx = false
    @AppStorage("playlistFull") private var playlistFull = false
    @State private var urlText = ""
    @State private var pickedHeights = Set<Int>()
    @State private var analysisAudio = 0

    private var opts: Options {
        Options(outDir: outDir, format: format, resolution: resolution, subtitles: subtitles,
                model: model, engine: cohere ? "cohere" : "whisper",
                language: cohere && language != "ko" && language != "en" ? "" : language,
                translate: cohere && translate == "en" ? "" : translate, srt: srt, vtt: vtt, playlistFull: playlistFull, audioKbps: audioKbps, docx: docx, hwpx: hwpx)
    }

    private var cohere: Bool { engine == "cohere" }
    @State private var askCohere = false

    private var trimmedURL: String { urlText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var singleURL: Bool { !trimmedURL.isEmpty && !trimmedURL.contains(where: \.isWhitespace) }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 0) {
                    Text("YT Down").font(.title2.bold())
                    Text("영상 다운로드 · 자막 생성").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            UpdateBanner(updater: updater, busy: manager.items.contains { $0.status == .downloading || $0.status == .transcribing })
            if !Tools.ready {
                Text("내장 도구를 찾을 수 없습니다: \(Tools.missing.joined(separator: ", ")). embed.sh 실행 후 build.sh로 다시 빌드하세요.")
                    .foregroundStyle(.red).font(.callout)
            }
            HStack {
                TextField("영상 또는 재생목록 URL (여러 개는 줄바꿈/공백으로 구분)", text: $urlText, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .onSubmit(addURLs)
                Button("붙여넣기") {
                    if let s = NSPasteboard.general.string(forType: .string) { urlText = s }
                }
                Button {
                    pickedHeights = []
                    manager.analyze(url: trimmedURL)
                } label: { Label(manager.analyzing ? "분석 중…" : "분석하기", systemImage: "magnifyingglass") }
                .disabled(!singleURL || manager.analyzing)
                Button(action: addURLs) { Label("바로 다운로드", systemImage: "arrow.down.to.line") }
                    .keyboardShortcut(.defaultAction)
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !manager.analyzeError.isEmpty {
                Text(manager.analyzeError).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let a = manager.analysis {
                analysisBox(a)
            }

            GroupBox(label: Label("다운로드", systemImage: "arrow.down.circle.fill")) {
                HStack {
                    Picker("형식", selection: $format) { Text("MP4").tag("mp4"); Text("MP3").tag("mp3") }
                        .frame(width: 130)
                    Picker("해상도", selection: $resolution) {
                        Text("최고").tag("best"); Text("1080p").tag("1080")
                        Text("720p").tag("720"); Text("480p").tag("480")
                    }.frame(width: 160).disabled(format == "mp3")
                    Picker("음원 정밀도", selection: $audioKbps) { audioOptions(Self.presetKbps) }
                        .frame(width: 200)
                    Stepper("동시 \(concurrent)개", value: $concurrent, in: 1...5)
                    Toggle("재생목록 안의 영상 링크도 전체 받기", isOn: $playlistFull)
                        .help("watch?v=…&list=… 링크를 붙여 넣으면 그 영상만이 아니라 재생목록 전체를 받습니다")
                    Spacer()
                    Text(outDir).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    Button(action: chooseFolder) { Label("폴더…", systemImage: "folder") }
                }.padding(4)
            }

            GroupBox(label: Label("자막 생성 (\(cohere ? "Cohere Transcribe 2.0" : "Whisper"))", systemImage: "captions.bubble.fill")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle("다운로드 후 자동 생성", isOn: $subtitles)
                        Spacer()
                        Button(action: chooseVideos) { Label("기존 파일로 자막 생성…", systemImage: "film") }
                    }
                    HStack {
                        Picker("엔진", selection: Binding(get: { engine }, set: selectEngine)) {
                            Text("Whisper").tag("whisper")
                            if Cohere.isSupported { Text("Cohere (정확, 한/영)").tag("cohere") }
                        }.frame(width: 220)
                        .help("Cohere Transcribe 2.0: 전문용어 인식이 더 정확하지만 한국어·영어만 지원하고 최초 1회 약 4.9GB 설치가 필요합니다 (Apple Silicon 전용)")
                        if !cohere {
                            Picker("모델", selection: $model) {
                                ForEach(["tiny", "base", "small", "medium", "large", "turbo"], id: \.self) { Text($0).tag($0) }
                            }.frame(width: 160)
                        }
                        Picker("언어", selection: $language) {
                            Text("자동 감지").tag(""); Text("한국어").tag("ko"); Text("English").tag("en")
                            if !cohere {
                                Text("日本語").tag("ja"); Text("中文").tag("zh"); Text("Español").tag("es")
                                Text("Français").tag("fr"); Text("Deutsch").tag("de")
                            }
                        }.frame(width: 180)
                        Picker("번역", selection: $translate) {
                            Text("없음").tag("")
                            if !cohere { Text("영어").tag("en") }
                            Text("한국어").tag("ko")
                        }.frame(width: 150)
                        .help("한국어: 음성을 원어로 인식한 뒤 Mac 내장 번역(온디바이스)으로 .ko.srt 생성")
                    }.disabled(false)
                    HStack(spacing: 14) {
                        Text("저장 형식").foregroundStyle(.secondary)
                        Toggle("SRT", isOn: $srt)
                        Toggle("VTT", isOn: $vtt)
                        Toggle("DOCX", isOn: $docx).help("시간 표시 없이 자막 글만, 문장마다 줄을 나눠 저장")
                        Toggle("HWPX", isOn: $hwpx).help("시간 표시 없이 자막 글만, 문장마다 줄을 나눠 저장")
                        Spacer()
                    }
                }.padding(4)
            }

            HStack {
                Text("YT Down \(Updater.currentVersion)").font(.caption).foregroundStyle(.secondary)
                Button(updater.state == .checking ? "확인 중…" : "업데이트 확인") { updater.check(manual: true) }
                    .disabled(updater.state == .checking || updater.state == .downloading || updater.state == .installing)
                    .controlSize(.small)
                Toggle("자동 확인", isOn: $autoUpdate).toggleStyle(.checkbox).controlSize(.small)
                    .help("실행할 때 하루에 한 번 새 버전을 확인합니다")
                if case .upToDate(let v) = updater.state {
                    Text("최신 버전입니다 (\(v))").font(.caption).foregroundStyle(.green)
                }
                Divider().frame(height: 12)
                Text("yt-dlp \(manager.ytdlpVersion)").font(.caption).foregroundStyle(.secondary)
                Button(manager.updating ? "업데이트 중…" : "yt-dlp 업데이트") { manager.updateYtdlp() }
                    .disabled(manager.updating).controlSize(.small)
                Text(manager.updateMessage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if manager.cohereBusy || !manager.cohereMessage.isEmpty {
                    if manager.cohereBusy { ProgressView(value: manager.cohereProgress).frame(width: 90) }
                    Text(manager.cohereMessage).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                if !manager.info.isEmpty {
                    Text(manager.info).font(.caption).foregroundStyle(.blue).lineLimit(1)
                }
                Spacer()
            }

            List {
                ForEach(manager.items) { ItemRow(item: $0) }
            }
            .overlay {
                if manager.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 34))
                        Text("대기 중인 작업이 없습니다")
                    }.foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button { manager.clearFinished() } label: { Label("완료 항목 지우기", systemImage: "trash") }
            }
        }
        .padding(14)
        .background(TranslationHost(broker: manager.broker))
        .alert("Cohere 음성 인식 설치", isPresented: $askCohere) {
            Button("설치") { engine = "cohere"; manager.installCohere() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("Cohere Transcribe 2.0을 사용하려면 Python 런타임과 PyTorch(약 \(ByteCountFormatter.string(fromByteCount: Cohere.packSize, countStyle: .file)))와 모델(약 \(ByteCountFormatter.string(fromByteCount: Cohere.modelSize, countStyle: .file)))을 내려받아야 합니다. 지금 설치할까요?\n(python.org 빌드, PyPI, Hugging Face에서 내려받으며 인터넷 연결이 필요합니다)")
        }
        .onAppear {
            if cohere && !Cohere.isSupported { engine = "whisper" }
            updater.autoCheckIfDue()
        }
    }

    static let presetKbps = [320, 256, 192, 128, 64]

    @ViewBuilder private func audioOptions(_ values: [Int]) -> some View {
        Text("최고").tag(0)
        ForEach(values, id: \.self) { Text("\($0) kbps").tag($0) }
    }

    private func analysisBox(_ a: Analysis) -> some View {
        GroupBox(label: Label("분석 결과", systemImage: "chart.bar.doc.horizontal")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(a.title + (a.duration > 0 ? "  ·  \(a.duration / 60):" + String(format: "%02d", a.duration % 60) : ""))
                    .lineLimit(2).font(.headline)
                if format == "mp4" {
                    Text("해상도 선택 (여러 개 선택 가능)").font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading) {
                        ForEach(a.videos) { v in
                            Toggle(v.label, isOn: Binding(
                                get: { pickedHeights.contains(v.height) },
                                set: { on in if on { pickedHeights.insert(v.height) } else { pickedHeights.remove(v.height) } }))
                        }
                    }
                } else {
                    Text("MP3 형식은 음원만 저장됩니다 (위 형식에서 MP4로 바꾸면 해상도를 고를 수 있습니다)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Picker("음원 정밀도", selection: $analysisAudio) { audioOptions(a.audioKbps) }.frame(width: 220)
                    Spacer()
                    Button("선택 항목 다운로드") {
                        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
                        var o = opts
                        o.audioKbps = analysisAudio
                        manager.addAnalyzed(a, heights: Array(pickedHeights), opts: o)
                        manager.analysis = nil
                        urlText = ""
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(format == "mp4" && pickedHeights.isEmpty)
                }
            }.padding(4)
        }
    }

    /// Cohere needs a one-time ~4.9GB install; ask first, never download silently.
    private func selectEngine(_ new: String) {
        if new == "cohere" && !manager.cohereInstalled {
            askCohere = true
        } else {
            engine = new
        }
    }

    private func addURLs() {
        let urls = urlText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !urls.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        manager.add(urls: urls, opts: opts)
        urlText = ""
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { outDir = u.path }
    }

    private func chooseVideos() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.movie, .audio, .mpeg4Movie]
        if p.runModal() == .OK { manager.addLocal(files: p.urls, opts: opts) }
    }
}

struct ItemRow: View {
    @ObservedObject var item: DownloadItem
    @EnvironmentObject var manager: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(item.status.rawValue).font(.caption)
                    .foregroundStyle(item.status == .failed ? .red : item.status == .done ? .green : .secondary)
                if item.status == .done, let f = item.filePath {
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
                        .buttonStyle(.link)
                }
                Button(item.status == .done || item.status == .failed ? "삭제" : "취소") {
                    item.status == .done || item.status == .failed ? manager.remove(item) : manager.cancel(item)
                }.buttonStyle(.link)
            }
            if item.status == .downloading || item.status == .transcribing {
                ProgressView(value: item.progress)
            }
            if !item.detail.isEmpty {
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }.padding(.vertical, 3)
    }
}
