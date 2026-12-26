"""YT Down for Windows: PyQt6 GUI (same features as ytdown_win.py, shared logic in ytdown_core.py)."""
import json
import os
import subprocess
import sys
import threading
from dataclasses import replace
from pathlib import Path

from PyQt6.QtCore import Qt, QTimer, pyqtSignal
from PyQt6.QtGui import QIcon
from PyQt6.QtWidgets import (QApplication, QCheckBox, QComboBox, QFileDialog, QFrame, QGridLayout, QGroupBox,
                             QHBoxLayout, QHeaderView, QLabel, QMainWindow, QMenu, QMessageBox, QPlainTextEdit,
                             QProgressBar, QPushButton, QSpinBox, QTableWidget, QTableWidgetItem, QVBoxLayout,
                             QWidget, QAbstractItemView)

import whisper_win
from ytdown_core import (APP, BUNDLED, DEFAULTS, KBPS, LANGS, RES, SETTINGS, TRANSLATE, Item, Manager, Options,
                         analyze_url, capture, ytdlp)
import shutil

ACTIVE = ("다운로드 중", "자막 생성 중")


def app_icon() -> QIcon:
    """icon.ico next to the script, or inside the PyInstaller bundle."""
    base = Path(getattr(sys, "_MEIPASS", Path(__file__).parent))
    return QIcon(str(base / "icon.ico"))


class Combo(QComboBox):
    """Shows mapping labels, stores mapping values."""

    def __init__(self, mapping, value):
        super().__init__()
        self.mapping = mapping
        self.addItems(list(mapping))
        inv = {v: k for k, v in mapping.items()}
        self.setCurrentText(inv.get(value, next(iter(mapping))))

    def value(self):
        return self.mapping[self.currentText()]


class MainWindow(QMainWindow):
    analyzed = pyqtSignal(object)       # (url, title, dur, sizes, abrs) or error string
    version_ready = pyqtSignal(str)
    update_done = pyqtSignal(bool, str)

    def __init__(self):
        super().__init__()
        self.setWindowTitle("YT Down")
        self.setWindowIcon(app_icon())
        self.resize(900, 700)
        APP.mkdir(parents=True, exist_ok=True)
        try:
            self.cfg = {**DEFAULTS, **json.loads(SETTINGS.read_text(encoding="utf-8"))}
        except Exception:
            self.cfg = dict(DEFAULTS)
        self.mgr = Manager(lambda m: QMessageBox.critical(self, "YT Down", m))
        self.rows = {}      # Item -> row-owning widgets
        self._build()
        self.analyzed.connect(self._on_analyzed)
        self.version_ready.connect(lambda v: self.ver.setText("yt-dlp " + v))
        self.update_done.connect(self._on_update_done)
        threading.Thread(target=lambda: self.version_ready.emit(capture([ytdlp(), "--version"])[1].strip()), daemon=True).start()
        self.timer = QTimer(self, interval=300, timeout=self._tick)
        self.timer.start()

    # --- UI ---
    def _build(self):
        root = QWidget(); self.setCentralWidget(root)
        v = QVBoxLayout(root)

        head = QHBoxLayout()
        title = QLabel("YT Down"); title.setStyleSheet("font-size:20px;font-weight:bold")
        sub = QLabel("영상 다운로드 · 자막 생성"); sub.setStyleSheet("color:gray")
        head.addWidget(title); head.addWidget(sub); head.addStretch()
        v.addLayout(head)
        missing = [n for n in ("ffmpeg.exe", "deno.exe") if not (BUNDLED / n).exists() and not shutil.which(n)]
        if missing:
            w = QLabel(f"도구를 찾을 수 없습니다: {', '.join(missing)} (build.ps1 참고)"); w.setStyleSheet("color:red")
            v.addWidget(w)

        row = QHBoxLayout()
        self.url = QPlainTextEdit(); self.url.setFixedHeight(54)
        self.url.setPlaceholderText("영상 또는 재생목록 URL (여러 개는 줄바꿈/공백으로 구분)")
        row.addWidget(self.url, 1)
        bt = QVBoxLayout()
        self.btn_an = QPushButton("분석하기"); self.btn_an.clicked.connect(self.analyze)
        b2 = QPushButton("바로 다운로드"); b2.clicked.connect(self.add_urls)
        bt.addWidget(self.btn_an); bt.addWidget(b2)
        row.addLayout(bt)
        v.addLayout(row)
        self.err = QLabel(); self.err.setStyleSheet("color:#c00")
        v.addWidget(self.err)
        self.box = QVBoxLayout()       # analysis result goes here
        v.addLayout(self.box)

        g1 = QGroupBox("다운로드"); l = QVBoxLayout(g1)
        r = QHBoxLayout()
        self.format = Combo({"MP4": "mp4", "MP3": "mp3"}, self.cfg["format"])
        self.res = Combo(RES, self.cfg["resolution"])
        self.kbps = Combo(KBPS, self.cfg["audioKbps"])
        self.conc = QSpinBox(); self.conc.setRange(1, 5); self.conc.setValue(int(self.cfg["concurrent"]))
        for lab, w in (("형식", self.format), ("해상도", self.res), ("음원 정밀도", self.kbps), ("동시", self.conc)):
            r.addWidget(QLabel(lab)); r.addWidget(w)
        r.addStretch()
        l.addLayout(r)
        r = QHBoxLayout()
        self.playlist = QCheckBox("재생목록 안의 영상 링크도 전체 받기"); self.playlist.setChecked(bool(self.cfg["playlistFull"]))
        self.outdir = QLabel(self.cfg["outDir"]); self.outdir.setStyleSheet("color:gray")
        bf = QPushButton("폴더…"); bf.clicked.connect(self.choose_folder)
        r.addWidget(self.playlist); r.addStretch(); r.addWidget(self.outdir); r.addWidget(bf)
        l.addLayout(r)
        v.addWidget(g1)

        g2 = QGroupBox("자막 생성 (Whisper)"); l = QVBoxLayout(g2)
        r = QHBoxLayout()
        self.subs = QCheckBox("다운로드 후 자동 생성"); self.subs.setChecked(bool(self.cfg["subtitles"]))
        bv = QPushButton("기존 파일로 자막 생성…"); bv.clicked.connect(self.choose_videos)
        r.addWidget(self.subs); r.addStretch(); r.addWidget(bv)
        l.addLayout(r)
        r = QHBoxLayout()
        self.model = Combo({k: k for k in whisper_win.MODELS}, self.cfg["model"])
        self.lang = Combo(LANGS, self.cfg["language"])
        self.tr = Combo(TRANSLATE, self.cfg["translate"])
        self.srt = QCheckBox("SRT"); self.srt.setChecked(bool(self.cfg["srt"]))
        self.vtt = QCheckBox("VTT"); self.vtt.setChecked(bool(self.cfg["vtt"]))
        self.docx = QCheckBox("DOCX"); self.docx.setChecked(bool(self.cfg["docx"]))
        self.hwpx = QCheckBox("HWPX"); self.hwpx.setChecked(bool(self.cfg["hwpx"]))
        for c in (self.docx, self.hwpx):
            c.setToolTip("시간 표시 없이 자막 글만, 문장마다 줄을 나눠 저장")
        for lab, w in (("모델", self.model), ("언어", self.lang), ("번역", self.tr)):
            r.addWidget(QLabel(lab)); r.addWidget(w)
        r.addStretch()
        l.addLayout(r)
        r = QHBoxLayout(); r.addWidget(QLabel("저장 형식"))
        for w in (self.srt, self.vtt, self.docx, self.hwpx):
            r.addWidget(w)
        r.addStretch()
        l.addLayout(r)
        v.addWidget(g2)

        r = QHBoxLayout()
        self.ver = QLabel(); self.ver.setStyleSheet("color:gray")
        self.btn_up = QPushButton("yt-dlp 업데이트"); self.btn_up.clicked.connect(self.update_ytdlp)
        self.msg = QLabel(); self.msg.setStyleSheet("color:gray")
        self.info = QLabel(); self.info.setStyleSheet("color:#06c")
        for w in (self.ver, self.btn_up, self.msg, self.info):
            r.addWidget(w)
        r.addStretch()
        v.addLayout(r)

        self.table = QTableWidget(0, 4)
        self.table.setHorizontalHeaderLabels(["제목", "상태", "진행", "상세"])
        h = self.table.horizontalHeader()
        h.setSectionResizeMode(0, QHeaderView.ResizeMode.Stretch)
        h.setSectionResizeMode(3, QHeaderView.ResizeMode.Stretch)
        self.table.setColumnWidth(1, 90); self.table.setColumnWidth(2, 110)
        self.table.setSelectionBehavior(QAbstractItemView.SelectionBehavior.SelectRows)
        self.table.setEditTriggers(QAbstractItemView.EditTrigger.NoEditTriggers)
        self.table.verticalHeader().setVisible(False)
        self.table.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.table.customContextMenuRequested.connect(self._menu)
        v.addWidget(self.table, 1)
        bc = QPushButton("완료 항목 지우기"); bc.clicked.connect(self.mgr.clear_finished)
        r = QHBoxLayout(); r.addStretch(); r.addWidget(bc); v.addLayout(r)

    # --- helpers ---
    def opts(self):
        self.mgr.max_concurrent = max(1, self.conc.value())
        return Options(outDir=self.outdir.text(), format=self.format.value(), resolution=self.res.value(),
                       subtitles=self.subs.isChecked(), model=self.model.value(), language=self.lang.value(),
                       translate=self.tr.value(), srt=self.srt.isChecked(), vtt=self.vtt.isChecked(),
                       playlistFull=self.playlist.isChecked(), audioKbps=self.kbps.value(),
                       docx=self.docx.isChecked(), hwpx=self.hwpx.isChecked())

    def _urls(self):
        return self.url.toPlainText().split()

    # --- actions ---
    def add_urls(self):
        urls = self._urls()
        if not urls:
            return
        o = self.opts()
        Path(o.outDir).mkdir(parents=True, exist_ok=True)
        self.mgr.add(urls, o)
        self.url.clear()

    def choose_folder(self):
        d = QFileDialog.getExistingDirectory(self, "저장 폴더", self.outdir.text())
        if d:
            self.outdir.setText(os.path.normpath(d))

    def choose_videos(self):
        fs, _ = QFileDialog.getOpenFileNames(self, "영상/음성 파일", "",
                                             "미디어 (*.mp4 *.mkv *.mov *.webm *.avi *.m4v *.mp3 *.m4a *.wav *.flv);;모든 파일 (*.*)")
        if fs:
            self.mgr.add_local(fs, self.opts())

    def update_ytdlp(self):
        self.btn_up.setEnabled(False); self.msg.setText("업데이트 확인 중…")

        def work():
            exe = APP / "yt-dlp.exe"   # self-update a copy in %APPDATA%, never the install dir
            if not exe.exists() and (BUNDLED / "yt-dlp.exe").exists():
                shutil.copy(BUNDLED / "yt-dlp.exe", exe)
            code, out = capture([str(exe), "-U"])
            last = (out.strip().splitlines() or [""])[-1]
            self.update_done.emit(code == 0, last)
            self.version_ready.emit(capture([ytdlp(), "--version"])[1].strip())
        threading.Thread(target=work, daemon=True).start()

    def _on_update_done(self, ok, last):
        self.msg.setText(last if ok else f"업데이트 실패: {last}")
        self.btn_up.setEnabled(True)

    # --- analyze ---
    def analyze(self):
        urls = self._urls()
        if len(urls) != 1:
            return
        self.btn_an.setEnabled(False); self.err.setText(""); self._clear_box()

        def work():
            try:
                self.analyzed.emit((urls[0],) + analyze_url(urls[0]))
            except ValueError as e:
                self.analyzed.emit(str(e))
        threading.Thread(target=work, daemon=True).start()

    def _clear_box(self):
        while self.box.count():
            w = self.box.takeAt(0).widget()
            if w:
                w.deleteLater()

    def _on_analyzed(self, res):
        self.btn_an.setEnabled(True)
        if isinstance(res, str):
            self.err.setText(res)
            return
        url, title, dur, sizes, abrs = res
        f = QGroupBox("분석 결과"); l = QVBoxLayout(f)
        t = QLabel(title + (f"  ·  {dur // 60}:{dur % 60:02}" if dur else ""))
        t.setWordWrap(True); t.setStyleSheet("font-weight:bold")
        l.addWidget(t)
        picks = {}
        if self.format.value() == "mp4":
            g = QGridLayout()
            for n, h in enumerate(sorted(sizes, reverse=True)):
                s = sizes[h]
                picks[h] = QCheckBox(f"{h}p" + (f"  ({s / 1048576:.1f} MB)" if s else ""))
                g.addWidget(picks[h], n // 4, n % 4)
            l.addLayout(g)
        else:
            l.addWidget(QLabel("MP3 형식은 음원만 저장됩니다"))
        r = QHBoxLayout()
        kb = {"최고": 0, **{f"{k} kbps": k for k in abrs}}
        sel = QComboBox(); sel.addItems(list(kb))
        go = QPushButton("선택 항목 다운로드")
        r.addWidget(QLabel("음원 정밀도")); r.addWidget(sel); r.addStretch(); r.addWidget(go)
        l.addLayout(r)

        def on_go():
            heights = [h for h, c in picks.items() if c.isChecked()]
            o = replace(self.opts(), audioKbps=kb[sel.currentText()])
            Path(o.outDir).mkdir(parents=True, exist_ok=True)
            if o.format == "mp3":
                self.mgr.items.append(Item(url, False, o, title))
            elif not heights:
                return
            else:
                for h in sorted(heights, reverse=True):
                    self.mgr.items.append(Item(url, False, replace(o, resolution=str(h), tag=f" [{h}p]" if len(heights) > 1 else ""), f"{title} ({h}p)"))
            self.mgr.pump(); self._clear_box(); self.url.clear()
        go.clicked.connect(on_go)
        self.box.addWidget(f)

    # --- queue table ---
    def _selected(self):
        rows = {i.row() for i in self.table.selectedIndexes()}
        return [it for n, it in enumerate(self.mgr.items) if n in rows]

    def _menu(self, pos):
        m = QMenu(self)
        m.addAction("폴더에서 보기", self._reveal)
        m.addAction("취소", lambda: [self.mgr.cancel(i) for i in self._selected()])
        m.addAction("삭제", lambda: [self.mgr.remove(i) for i in self._selected()])
        m.exec(self.table.viewport().mapToGlobal(pos))

    def _reveal(self):
        for i in self._selected():
            if i.file and Path(i.file).exists():
                subprocess.run(["explorer", "/select,", os.path.normpath(i.file)])

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Delete and self.table.hasFocus():
            for i in self._selected():
                self.mgr.remove(i)
        else:
            super().keyPressEvent(e)

    def _tick(self):
        items = list(self.mgr.items)
        if self.table.rowCount() != len(items):
            self.table.setRowCount(len(items))
        for n, i in enumerate(items):
            for c, text in ((0, i.title), (1, i.status), (3, i.detail)):
                cell = self.table.item(n, c)
                if cell is None:
                    self.table.setItem(n, c, QTableWidgetItem(text))
                elif cell.text() != text:
                    cell.setText(text)
            bar = self.table.cellWidget(n, 2)
            if i.status in ACTIVE:
                if bar is None:
                    bar = QProgressBar(); bar.setRange(0, 100); self.table.setCellWidget(n, 2, bar)
                bar.setValue(int(i.progress * 100))
            elif bar is not None:
                self.table.removeCellWidget(n, 2)
        self.info.setText(self.mgr.info)

    def closeEvent(self, e):
        for i in self.mgr.items:
            if i.proc and i.proc.poll() is None:
                i.proc.terminate()
        try:
            o = self.opts()
            self.cfg.update(outDir=o.outDir, format=o.format, resolution=o.resolution, concurrent=self.conc.value(),
                            subtitles=o.subtitles, model=o.model, language=o.language, translate=o.translate,
                            audioKbps=o.audioKbps, srt=o.srt, vtt=o.vtt, playlistFull=o.playlistFull,
                            docx=o.docx, hwpx=o.hwpx)
            SETTINGS.write_text(json.dumps(self.cfg, ensure_ascii=False, indent=1), encoding="utf-8")
        except Exception:
            pass
        e.accept()


if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()
    if sys.platform == "win32":   # own taskbar group, so the taskbar shows our icon instead of python.exe's
        import ctypes
        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("local.ytdown")
    app = QApplication(sys.argv)
    app.setWindowIcon(app_icon())
    w = MainWindow(); w.show()
    sys.exit(app.exec())
