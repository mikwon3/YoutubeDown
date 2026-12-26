"""Saves subtitle text, one paragraph per sentence and without time codes, as .docx (Word) or .hwpx (Hangul)."""
import base64
import io
import zipfile
from pathlib import Path

import hwpx_template as T

_XML = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'


def _clean(text: str) -> str:
    keep = "".join(c for c in text if c == "\t" or (c >= " " and c not in "\ufffe\uffff"))
    return keep.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;").replace("'", "&apos;")


_ENDERS, _CLOSERS = set(".?!。！？…"), set("\"'”’)]）」』")


def sentence_lines(cues) -> list:
    """Cue texts joined and cut after each sentence end (. ? ! 。 ！ ？ …, plus closing quotes/brackets) that is followed
    by a space or the end, so "3.5" stays whole. Text without any sentence punctuation keeps one line per cue."""
    flat = [" ".join(t.strip() for t in str(c).splitlines() if t.strip()) for c in cues]
    flat = [f for f in flat if f]
    chars, result, cur, i = " ".join(flat), [], "", 0
    while i < len(chars):
        cur += chars[i]
        if chars[i] in _ENDERS:
            while i + 1 < len(chars) and (chars[i + 1] in _ENDERS or chars[i + 1] in _CLOSERS):
                i += 1
                cur += chars[i]
            if i + 1 >= len(chars) or chars[i + 1] == " ":
                if cur.strip():
                    result.append(cur.strip())
                cur = ""
        i += 1
    if cur.strip():
        result.append(cur.strip())
    return flat if len(result) <= 1 and len(flat) > 1 else result


def build_hwpx(lines) -> bytes:
    lines = list(lines) or [""]
    sec = [T.SECTION_PREFIX]
    for i, line in enumerate(lines):
        if i:
            sec.append(f'<hp:p id="{i + 1}" paraPrIDRef="4" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0">')
        sec.append(f'<hp:run charPrIDRef="5"><hp:t>{_clean(line)}</hp:t></hp:run></hp:p>')
    sec.append("</hs:sec>")
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(base64.b64decode(T.PACKAGE_BASE64))) as tpl, zipfile.ZipFile(out, "w") as z:
        for info in tpl.infolist():   # "mimetype" comes first and stays uncompressed
            z.writestr(info.filename, tpl.read(info.filename),
                       zipfile.ZIP_STORED if info.filename == "mimetype" else zipfile.ZIP_DEFLATED)
        z.writestr("Contents/section0.xml", "".join(sec).encode("utf-8"), zipfile.ZIP_DEFLATED)
        z.writestr("Preview/PrvText.txt", "\n".join(lines[:10]).encode("utf-8"), zipfile.ZIP_DEFLATED)
    return out.getvalue()


def build_docx(lines) -> bytes:
    body = "".join(f'<w:p><w:r><w:t xml:space="preserve">{_clean(l)}</w:t></w:r></w:p>' for l in (list(lines) or [""]))
    parts = {
        "[Content_Types].xml": _XML + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
        "_rels/.rels": _XML + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
        "word/document.xml": _XML + f'<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>{body}<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>',
    }
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name, text in parts.items():
            z.writestr(name, text.encode("utf-8"))
    return out.getvalue()


def save(kind: str, lines, dest: Path):
    """kind: "docx" or "hwpx"; replaces an existing file."""
    data = build_docx(lines) if kind == "docx" else build_hwpx(lines)
    dest = Path(dest)
    tmp = dest.with_name(dest.name + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(dest)
