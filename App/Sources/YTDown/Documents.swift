import Foundation

/// Writes the subtitle sentences, one paragraph per line, as a Hangul (.hwpx) or Word (.docx) document.
/// A document is a ZIP of XML parts; the system `zip`/`unzip` tools do the packing.
struct DocumentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static func message(_ text: String) -> DocumentError { DocumentError(message: text) }
}

enum Documents {
    enum Kind { case hwpx, docx }

    private static func clean(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars where scalar == "\t" || (scalar.value >= 0x20 && scalar.value != 0xFFFE && scalar.value != 0xFFFF) {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// Subtitle cue texts joined and cut after each sentence end (. ? ! 。 ！ ？ …, plus closing quotes/brackets) that is
    /// followed by a space or the end, so "3.5" stays whole. Text without any sentence punctuation keeps one line per cue.
    static func sentences(_ cues: [String]) -> [String] {
        let flat = cues.map { $0.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }
                       .filter { !$0.isEmpty }
        let chars = Array(flat.joined(separator: " "))
        let enders = Set(".?!。！？…"), closers = Set("\"'”’)]）」』")
        var result: [String] = [], current = ""
        var i = 0
        while i < chars.count {
            current.append(chars[i])
            if enders.contains(chars[i]) {
                while i + 1 < chars.count, enders.contains(chars[i + 1]) || closers.contains(chars[i + 1]) { i += 1; current.append(chars[i]) }
                if i + 1 >= chars.count || chars[i + 1] == " " {
                    let s = current.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty { result.append(s) }
                    current = ""
                }
            }
            i += 1
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result.count <= 1 && flat.count > 1 ? flat : result
    }

    /// Lines of text from a TXT body (a trailing line break does not add an empty paragraph).
    static func lines(_ text: String) -> [String] {
        var value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        while value.hasSuffix("\n") { value.removeLast() }
        return value.components(separatedBy: "\n")
    }

    static func hwpxSection(_ lines: [String]) -> String {
        var section = HwpxTemplate.sectionPrefix
        for index in 0..<max(1, lines.count) {
            let text = clean(index < lines.count ? lines[index] : "")
            if index > 0 { section += "<hp:p id=\"\(index + 1)\" paraPrIDRef=\"4\" styleIDRef=\"0\" pageBreak=\"0\" columnBreak=\"0\" merged=\"0\">" }
            section += "<hp:run charPrIDRef=\"5\"><hp:t>\(text)</hp:t></hp:run></hp:p>"
        }
        return section + "</hs:sec>"
    }

    static func docxParts(_ lines: [String]) -> [String: String] {
        let body = (lines.isEmpty ? [""] : lines).map { "<w:p><w:r><w:t xml:space=\"preserve\">\(clean($0))</w:t></w:r></w:p>" }.joined()
        let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
        return [
            "[Content_Types].xml": header + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>",
            "_rels/.rels": header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>",
            "word/document.xml": header + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(body)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"720\" w:footer=\"720\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>",
        ]
    }

    private static func run(_ tool: String, _ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DocumentError.message("문서 파일을 만들지 못했습니다. (\((tool as NSString).lastPathComponent) \(process.terminationStatus))") }
    }

    /// Writes the document to `destination`, replacing a file that is already there.
    static func write(_ kind: Kind, lines: [String], to destination: URL) throws {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("YTDown-\(UUID().uuidString)", isDirectory: true)
        let root = work.appendingPathComponent("package", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        func put(_ name: String, _ text: String) throws {
            let url = root.appendingPathComponent(name)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        switch kind {
        case .hwpx:
            guard let package = Data(base64Encoded: HwpxTemplate.packageBase64) else { throw DocumentError.message("한글 문서 양식을 읽지 못했습니다.") }
            let template = work.appendingPathComponent("template.zip")
            try package.write(to: template)
            try run("/usr/bin/unzip", ["-q", "-o", template.path, "-d", root.path], in: work)
            try put("Contents/section0.xml", hwpxSection(lines))
            try put("Preview/PrvText.txt", lines.prefix(10).joined(separator: "\n"))
        case .docx:
            for (name, text) in docxParts(lines) { try put(name, text) }
        }
        let archive = work.appendingPathComponent("out.zip")
        if kind == .hwpx {
            // The mimetype entry comes first and stays uncompressed.
            try run("/usr/bin/zip", ["-q", "-X", "-D", "-0", archive.path, "mimetype"], in: root)
            try run("/usr/bin/zip", ["-q", "-X", "-D", "-r", "-9", archive.path, ".", "-x", "mimetype"], in: root)
        } else {
            try run("/usr/bin/zip", ["-q", "-X", "-D", "-r", "-9", archive.path, "[Content_Types].xml", "_rels", "word"], in: root)
        }
        try? fileManager.removeItem(at: destination)
        try fileManager.moveItem(at: archive, to: destination)
    }
}
