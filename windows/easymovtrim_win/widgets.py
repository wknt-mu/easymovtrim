"""Custom-painted widgets: timeline, level meter, volume fader."""
from __future__ import annotations

import bisect
import math
import time
from typing import Optional

from PySide6.QtCore import QPointF, QRectF, Qt, QTimer, Signal
from PySide6.QtGui import QBrush, QColor, QFont, QLinearGradient, QPainter, QPainterPath, QPen, QPixmap, QValidator
from PySide6.QtWidgets import (
    QDoubleSpinBox, QFrame, QHBoxLayout, QLabel, QSizePolicy, QSlider, QToolButton, QWidget,
)

from .audio_engine import SILENCE_DB, gain_to_db
from .media import format_timecode, parse_timecode

YELLOW = QColor("#f5c518")
RED = QColor("#ff3b30")


def _short_time(t: float, decimals: int) -> str:
    """1:05 / 1:05.50 / 1:02:05"""
    scale = 10 ** decimals
    units = int(round(max(0.0, t) * scale))
    whole, frac = divmod(units, scale)
    h, m, s = whole // 3600, whole // 60 % 60, whole % 60
    label = f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"
    return f"{label}.{frac:0{decimals}d}" if decimals else label


# --------------------------------------------------------------------------- timeline

class TimelineWidget(QWidget):
    """Shows the window `view_start` ... `view_start + view_span` of the video."""

    seekRequested = Signal(float)
    inRequested = Signal(float)
    outRequested = Signal(float)
    viewChanged = Signal()
    detailRequested = Signal(object, float)   # times without a close enough frame, cell duration

    RULER = 18
    STRIP = 58
    HANDLE = 10

    def __init__(self, parent=None):
        super().__init__(parent)
        self.duration = 0.0
        self.in_point = 0.0
        self.out_point = 0.0
        self.current = 0.0
        self.frame_duration = 1 / 30
        self.view_start = 0.0
        self.view_span = 0.0
        self.thumbnails: list[tuple[float, QPixmap]] = []   # sorted by time
        self._drag: Optional[str] = None
        self._detail_timer = QTimer(self, singleShot=True, interval=200)
        self._detail_timer.timeout.connect(self._request_detail)
        self.viewChanged.connect(self._detail_timer.start)
        self.setMinimumHeight(self.RULER + self.STRIP + 6)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self.setCursor(Qt.PointingHandCursor)
        self.setToolTip("ホイールで左右に移動、Ctrl + ホイールで拡大・縮小")

    def set_state(self, duration: float, in_point: float, out_point: float, current: float) -> None:
        self.duration, self.in_point, self.out_point, self.current = duration, in_point, out_point, current
        self.update()

    def load(self, duration: float, frame_duration: float) -> None:
        self.duration, self.frame_duration = duration, frame_duration
        self.thumbnails = []
        self.show_all()

    def add_thumbnail(self, t: float, pix: QPixmap) -> None:
        if len(self.thumbnails) > 600:   # bounded memory: thin out frames that are off screen
            lo, hi = self.view_start, self.view_start + self.view_span
            self.thumbnails = [x for i, x in enumerate(self.thumbnails) if lo <= x[0] <= hi or i % 2 == 0]
        bisect.insort(self.thumbnails, (t, pix), key=lambda x: x[0])
        self.update()

    # ---- zoom and scroll

    @property
    def min_span(self) -> float:
        """Shortest visible stretch: about ten frames."""
        return min(self.duration, max(0.2, self.frame_duration * 10))

    @property
    def zoomed(self) -> bool:
        return self.view_span < self.duration - 1e-4

    @property
    def zoom(self) -> float:
        return self.duration / self.view_span if self.view_span > 0 else 1.0

    @property
    def zoom_position(self) -> float:
        """0 = whole video, 1 = maximum zoom (logarithmic, for the slider)."""
        if self.view_span <= 0 or self.duration <= self.min_span:
            return 0.0
        return max(0.0, min(1.0, math.log(self.zoom) / math.log(self.duration / self.min_span)))

    def set_zoom_position(self, pos: float) -> None:
        if self.duration > self.min_span:
            self._set_span(self.duration / (self.duration / self.min_span) ** max(0.0, min(1.0, pos)), self._anchor())

    def zoom_by(self, factor: float, anchor: Optional[float] = None) -> None:
        if self.duration > 0 and factor > 0:
            self._set_span(self.view_span / factor, self._anchor() if anchor is None else anchor)

    def _anchor(self) -> float:
        """Buttons and the slider zoom around the playhead when it is on screen."""
        if self.view_start <= self.current <= self.view_start + self.view_span:
            return self.current
        return self.view_start + self.view_span / 2

    def _set_span(self, span: float, anchor: float) -> None:
        ratio = (anchor - self.view_start) / self.view_span if self.view_span > 0 else 0.5
        self.view_span = max(self.min_span, min(self.duration, span))
        self.scroll_to(anchor - ratio * self.view_span)

    def scroll_to(self, start: float) -> None:
        self.view_start = max(0.0, min(start, self.duration - self.view_span))
        self.update()
        self.viewChanged.emit()

    def show_all(self) -> None:
        self.view_span = self.duration
        self.scroll_to(0.0)

    def zoom_to_range(self) -> None:
        if self.duration <= 0:
            return
        length = self.out_point - self.in_point
        self.view_span = max(self.min_span, min(self.duration, length * 1.1))
        self.scroll_to(self.in_point - (self.view_span - length) / 2)

    def reveal(self, t: float) -> None:
        if not self.zoomed:
            return
        if t < self.view_start:
            self.scroll_to(t)
        elif t > self.view_start + self.view_span:
            self.scroll_to(t - self.view_span)

    def follow(self, previous: float, t: float) -> None:
        """Turns the page while playing, unless the user scrolled away from the playhead."""
        end = self.view_start + self.view_span
        if self.zoomed and self.view_start <= previous <= end and t > end:
            self.scroll_to(t - self.view_span * 0.05)

    def _x(self, t: float) -> float:
        return (t - self.view_start) / self.view_span * self.width() if self.view_span > 0 else 0.0

    def _t(self, x: float) -> float:
        """Positions slightly past an edge map outside the view, which scrolls it while dragging."""
        if self.width() <= 0 or self.duration <= 0:
            return 0.0
        fraction = max(-0.02, min(1.02, x / self.width()))
        return max(0.0, min(self.duration, self.view_start + fraction * self.view_span))

    def wheelEvent(self, e):
        if self.duration <= 0:
            return
        dx, dy = e.angleDelta().x(), e.angleDelta().y()
        if e.modifiers() & Qt.ControlModifier:
            anchor = self.view_start + e.position().x() / max(self.width(), 1) * self.view_span
            self.zoom_by(math.exp(dy / 120 * 0.25), anchor)
        else:
            delta = dx if abs(dx) >= abs(dy) else dy
            self.scroll_to(self.view_start - delta / 120 * 0.1 * self.view_span)
        e.accept()

    def resizeEvent(self, e):
        super().resizeEvent(e)
        self._detail_timer.start()

    # ---- painting

    def paintEvent(self, _):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        w = self.width()
        self._paint_ruler(p, w)
        strip = QRectF(0, self.RULER, w, self.STRIP)
        path = QPainterPath()
        path.addRoundedRect(strip, 4, 4)
        p.save()
        p.setClipPath(path)
        p.fillRect(strip, QColor(10, 10, 10))
        self._paint_thumbs(p, strip)
        p.restore()
        if self.duration <= 0:
            return
        xi, xo, xn = self._x(self.in_point), self._x(self.out_point), self._x(self.current)
        left, right = max(0.0, min(w, xi)), max(0.0, min(w, xo))
        dim = QColor(0, 0, 0, 160)
        p.fillRect(QRectF(0, self.RULER, left, self.STRIP), dim)
        p.fillRect(QRectF(right, self.RULER, w - right, self.STRIP), dim)
        if right > left:
            p.fillRect(QRectF(left, self.RULER, right - left, 3), YELLOW)
            p.fillRect(QRectF(left, self.RULER + self.STRIP - 3, right - left, 3), YELLOW)
        if -0.5 <= xi <= w:
            self._paint_handle(p, min(xi, w - self.HANDLE), -1)
        if 0 <= xo <= w + 0.5:
            self._paint_handle(p, max(0.0, xo - self.HANDLE), 1)
        if -1 <= xn <= w + 1:
            p.setPen(Qt.NoPen)
            p.setBrush(RED)
            p.drawRect(QRectF(xn - 1, 0, 2, self.RULER + self.STRIP + 4))
            tri = QPainterPath()
            tri.moveTo(xn - 6, 0)
            tri.lineTo(xn + 6, 0)
            tri.lineTo(xn, 8)
            tri.closeSubpath()
            p.drawPath(tri)

    def _paint_handle(self, p: QPainter, x: float, sign: int) -> None:
        p.setPen(Qt.NoPen)
        p.setBrush(YELLOW)
        p.drawRoundedRect(QRectF(x, self.RULER, self.HANDLE, self.STRIP), 3, 3)
        p.setPen(QPen(QColor(0, 0, 0, 170), 2))
        cx, cy = x + self.HANDLE / 2, self.RULER + self.STRIP / 2
        p.drawLine(QPointF(cx - 2 * sign, cy - 5), QPointF(cx + 2 * sign, cy))
        p.drawLine(QPointF(cx + 2 * sign, cy), QPointF(cx - 2 * sign, cy + 5))

    def _paint_ruler(self, p: QPainter, w: int) -> None:
        if self.duration <= 0 or self.view_span <= 0 or w <= 0:
            return
        pps = w / self.view_span
        steps = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        major = next((s for s in steps if s * pps >= 78), 7200)
        minor = major / 5
        decimals = 2 if major < 0.1 else (1 if major < 1 else 0)
        font = QFont(self.font())
        font.setPointSizeF(7.5)
        p.setFont(font)
        i = max(0, int(self.view_start / major) * 5 - 5)   # one label early: it may be cut by the edge
        while True:
            t = i * minor
            if t > min(self.duration, self.view_start + self.view_span) + 1e-4:
                break
            x = (t - self.view_start) * pps
            is_major = i % 5 == 0
            p.setPen(QPen(QColor(150, 150, 150, 230 if is_major else 120), 1))
            p.drawLine(QPointF(x, self.RULER - (8 if is_major else 4)), QPointF(x, self.RULER))
            if is_major:
                p.drawText(QPointF(x + 3, 9), _short_time(t, decimals))
            i += 1

    def _cells(self) -> tuple[list[tuple[float, float]], float, float]:
        """Thumbnail grid for the visible part: [(center time, x)], cell width, cell duration.

        The grid is fixed in time, so frames scroll together with the ruler."""
        if not self.thumbnails or self.view_span <= 0 or self.width() <= 0:
            return [], 0.0, 0.0
        first = self.thumbnails[0][1]
        aspect = max(0.3, first.width() / max(first.height(), 1))
        whole = self.width() * self.zoom
        count = max(1, math.ceil(whole / (self.STRIP * aspect)))
        cell_w, cell_t = whole / count, self.duration / count
        lo = int(self.view_start / cell_t)
        hi = min(count - 1, int((self.view_start + self.view_span) / cell_t))
        return [((i + 0.5) * cell_t, self._x(i * cell_t)) for i in range(lo, hi + 1)], cell_w, cell_t

    def _nearest(self, t: float) -> tuple[float, QPixmap]:
        i = bisect.bisect_left(self.thumbnails, t, key=lambda x: x[0])
        around = self.thumbnails[max(0, i - 1):i + 1]
        return min(around, key=lambda x: abs(x[0] - t))

    def _request_detail(self) -> None:
        cells, _, cell_t = self._cells()
        if not self.zoomed or not cells:
            return
        missing = [t for t, _ in cells if t < self.duration and abs(self._nearest(t)[0] - t) > cell_t * 0.5]
        self.detailRequested.emit(missing, cell_t)

    def _paint_thumbs(self, p: QPainter, strip: QRectF) -> None:
        cells, cell_w, _ = self._cells()
        for t, x in cells:
            pix = self._nearest(t)[1]
            target = QRectF(strip.left() + x, strip.top(), cell_w + 0.5, strip.height())
            # center-crop to fill the cell
            src_aspect = pix.width() / max(pix.height(), 1)
            cell_aspect = target.width() / target.height()
            if src_aspect > cell_aspect:
                sw = pix.height() * cell_aspect
                src = QRectF((pix.width() - sw) / 2, 0, sw, pix.height())
            else:
                sh = pix.width() / cell_aspect
                src = QRectF(0, (pix.height() - sh) / 2, pix.width(), sh)
            p.drawPixmap(target, pix, src)

    def mousePressEvent(self, e):
        if self.duration <= 0:
            return
        x, y = e.position().x(), e.position().y()
        self._drag = "playhead"
        if y >= self.RULER:
            d_in = abs(x - (self._x(self.in_point) + self.HANDLE / 2))
            d_out = abs(x - (self._x(self.out_point) - self.HANDLE / 2))
            if min(d_in, d_out) <= 12:
                self._drag = "in" if d_in <= d_out else "out"
        self._apply(x)

    def mouseMoveEvent(self, e):
        if self._drag:
            self._apply(e.position().x())

    def mouseReleaseEvent(self, _):
        self._drag = None

    def _apply(self, x: float) -> None:
        t = self._t(x)
        if self._drag == "in":
            self.inRequested.emit(t)
        elif self._drag == "out":
            self.outRequested.emit(t)
        else:
            self.seekRequested.emit(t)


class OverviewBar(QWidget):
    """Scroll bar for the zoomed timeline; also shows where the trim range lies."""

    def __init__(self, timeline: TimelineWidget, parent=None):
        super().__init__(parent)
        self.tl = timeline
        self._grab: Optional[float] = None   # offset of the pointer inside the thumb
        self.setFixedHeight(16)
        self.setMinimumWidth(120)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self.setToolTip("ドラッグで表示位置を移動")

    def _thumb(self) -> tuple[float, float]:
        tl = self.tl
        if tl.duration <= 0:
            return 0.0, float(self.width())
        width = max(16.0, self.width() * tl.view_span / tl.duration)
        hidden = tl.duration - tl.view_span
        x = (self.width() - width) * tl.view_start / hidden if hidden > 1e-4 else 0.0
        return x, width

    def paintEvent(self, _):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        p.setPen(Qt.NoPen)
        bar = QRectF(0, 4, self.width(), 8)
        path = QPainterPath()
        path.addRoundedRect(bar, 4, 4)
        p.setClipPath(path)
        p.fillRect(bar, QColor(150, 150, 150, 45))
        tl = self.tl
        if tl.duration > 0:
            k = self.width() / tl.duration
            p.fillRect(QRectF(tl.in_point * k, 4, (tl.out_point - tl.in_point) * k, 8), QColor(245, 197, 24, 90))
        x, w = self._thumb()
        p.setBrush(QColor(190, 190, 190, 190 if tl.zoomed else 60))
        p.drawRoundedRect(QRectF(x, 4, w, 8), 4, 4)

    def mousePressEvent(self, e):
        x, w = self._thumb()
        px = e.position().x()
        self._grab = px - x if x <= px <= x + w else w / 2
        self.mouseMoveEvent(e)

    def mouseMoveEvent(self, e):
        _, w = self._thumb()
        travel = self.width() - w
        if self._grab is None or travel <= 0:
            return
        self.tl.scroll_to((e.position().x() - self._grab) / travel * (self.tl.duration - self.tl.view_span))

    def mouseReleaseEvent(self, _):
        self._grab = None


class ZoomBar(QWidget):
    def __init__(self, timeline: TimelineWidget, parent=None):
        super().__init__(parent)
        self.tl = timeline
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        self.overview = OverviewBar(timeline)
        lay.addWidget(self.overview, 1)

        def button(text: str, tip: str, fn) -> QToolButton:
            b = QToolButton(text=text, toolTip=tip)
            b.clicked.connect(fn)
            lay.addWidget(b)
            return b

        self.out_btn = button("−", "タイムラインを縮小 (Ctrl+−)", lambda: timeline.zoom_by(1 / 1.5))
        self.slider = QSlider(Qt.Horizontal)
        self.slider.setRange(0, 1000)
        self.slider.setFixedWidth(120)
        self.slider.setFocusPolicy(Qt.NoFocus)
        self.slider.setToolTip("タイムラインの拡大率")
        self.slider.valueChanged.connect(lambda v: timeline.set_zoom_position(v / 1000))
        lay.addWidget(self.slider)
        button("＋", "タイムラインを拡大 (Ctrl++)", lambda: timeline.zoom_by(1.5))
        self.label = QLabel("1.0×")
        self.label.setFixedWidth(44)
        self.label.setAlignment(Qt.AlignRight | Qt.AlignVCenter)
        lay.addWidget(self.label)
        button("全体", "動画全体を表示 (Ctrl+0)", timeline.show_all)
        button("範囲", "トリム範囲に合わせて拡大 (Ctrl+9)", timeline.zoom_to_range)
        timeline.viewChanged.connect(self.sync)

    def sync(self) -> None:
        self.slider.blockSignals(True)
        self.slider.setValue(int(round(self.tl.zoom_position * 1000)))
        self.slider.blockSignals(False)
        z = self.tl.zoom
        self.label.setText(f"{z:.1f}×" if z < 9.95 else f"{z:.0f}×")
        self.out_btn.setEnabled(self.tl.zoomed)
        self.overview.update()


# --------------------------------------------------------------------------- range playback

class _RangeTrack(QWidget):
    moved = Signal(float)   # 0..1

    def __init__(self, parent=None):
        super().__init__(parent)
        self.fraction = 0.0
        self.setFixedHeight(20)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self.setCursor(Qt.PointingHandCursor)

    def paintEvent(self, _):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        p.setPen(Qt.NoPen)
        w, cy = self.width(), self.height() / 2
        x = w * self.fraction
        p.setBrush(QColor(150, 150, 150, 80))
        p.drawRoundedRect(QRectF(0, cy - 3, w, 6), 3, 3)
        p.setBrush(YELLOW)
        p.drawRoundedRect(QRectF(0, cy - 3, x, 6), 3, 3)
        p.setBrush(QColor(240, 240, 240))
        p.drawEllipse(QPointF(max(7.0, min(w - 7.0, x)), cy), 7, 7)

    def mousePressEvent(self, e):
        self.moved.emit(max(0.0, min(1.0, e.position().x() / max(self.width(), 1))))

    mouseMoveEvent = mousePressEvent


class RangeBar(QFrame):
    """A second playback bar covering only the trim range; shown during range playback."""

    toggled = Signal()
    closed = Signal()
    scrubbed = Signal(float)   # 0..1 inside the range

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setObjectName("rangeBar")
        self.setStyleSheet("#rangeBar{background:rgba(245,197,24,25);border:1px solid rgba(245,197,24,115);border-radius:7px}")
        lay = QHBoxLayout(self)
        lay.setContentsMargins(8, 3, 8, 3)
        self.play = QToolButton(toolTip="範囲の再生 / 一時停止 (Space)")
        self.play.clicked.connect(self.toggled)
        title = QLabel("範囲")
        title.setStyleSheet("color:#f5c518;font-weight:600")
        self.elapsed, self.length = QLabel(), QLabel()
        self.elapsed.setStyleSheet("font-family: Consolas, monospace")
        self.length.setStyleSheet("font-family: Consolas, monospace; color:#999")
        self.track = _RangeTrack()
        self.track.moved.connect(self.scrubbed)
        close = QToolButton(text="✕", toolTip="範囲再生を終えて、全体の再生に戻る")
        close.clicked.connect(self.closed)
        for w in (self.play, title, self.elapsed):
            lay.addWidget(w)
        lay.addWidget(self.track, 1)
        lay.addWidget(self.length)
        lay.addWidget(close)
        self.set_state(0.0, 0.0, False)

    def set_state(self, elapsed: float, length: float, playing: bool) -> None:
        elapsed = max(0.0, min(length, elapsed))
        self.play.setText("❚❚" if playing else "▶")
        self.elapsed.setText(format_timecode(elapsed))
        self.length.setText(format_timecode(length))
        self.track.fraction = elapsed / length if length > 0 else 0.0
        self.track.update()


# --------------------------------------------------------------------------- time entry

class TimecodeBox(QDoubleSpinBox):
    """Seconds shown and typed as HH:MM:SS.mmm. Also accepts "1:23.5", "83.5" or "1h2m3s"."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setDecimals(3)
        self.setRange(0, 0)
        self.setKeyboardTracking(False)
        self.setMinimumWidth(130)
        self.setAlignment(Qt.AlignRight)
        self.setToolTip("時:分:秒 で入力します（例 1:23.5 / 83.5 / 1h2m3s）。▲▼ で 1 フレームずつ調整")
        self.lineEdit().returnPressed.connect(self._leave)

    def _leave(self) -> None:
        self.interpretText()
        self.clearFocus()   # so Space, I, O and the arrow keys work again

    def keyPressEvent(self, e):
        if e.key() == Qt.Key_Escape:
            self.lineEdit().setText(self.textFromValue(self.value()))
            self.clearFocus()
            return
        super().keyPressEvent(e)

    def textFromValue(self, value: float) -> str:
        return format_timecode(value)

    def valueFromText(self, text: str) -> float:
        t = parse_timecode(text)
        return self.value() if t is None else max(self.minimum(), min(self.maximum(), t))

    def validate(self, text: str, pos: int):
        state = QValidator.Intermediate if parse_timecode(text) is None else QValidator.Acceptable
        return state, text, pos


# --------------------------------------------------------------------------- meter

class MeterWidget(QWidget):
    MIN_DB = -60.0
    MAX_DB = 6.0
    MARKS = [6, 0, -6, -12, -20, -30, -40, -60]

    def __init__(self, parent=None):
        super().__init__(parent)
        self.levels = [-120.0, -120.0]
        self.holds = [-120.0, -120.0]
        self.hold_times = [0.0, 0.0]
        self.clipped = False
        self.setMinimumSize(60, 240)
        self.setToolTip("クリップ表示はクリックでリセット")

    def frac(self, db: float) -> float:
        return (min(self.MAX_DB, max(self.MIN_DB, db)) - self.MIN_DB) / (self.MAX_DB - self.MIN_DB)

    def push(self, peaks) -> None:
        now = time.monotonic()
        for c in range(2):
            pk = float(peaks[c]) if c < len(peaks) else 0.0
            db = gain_to_db(pk)
            self.levels[c] = max(db, self.levels[c] - 1.2, -120.0)
            if db >= self.holds[c]:
                self.holds[c] = db
                self.hold_times[c] = now
            elif now - self.hold_times[c] > 1.5:
                self.holds[c] = max(self.holds[c] - 1.5, self.levels[c])
            if pk >= 1.0:
                self.clipped = True
        self.update()

    def mousePressEvent(self, _):
        self.clipped = False
        self.holds = [-120.0, -120.0]
        self.update()

    def paintEvent(self, _):
        p = QPainter(self)
        bar_w, gap, top, bottom = 10, 3, 14, 30
        h = self.height() - top - bottom
        p.setBrush(RED if self.clipped else QColor(255, 59, 48, 45))
        p.setPen(Qt.NoPen)
        p.drawRoundedRect(QRectF(0, 0, bar_w * 2 + gap, 8), 2, 2)
        grad = QLinearGradient(0, top + h, 0, top)
        grad.setColorAt(0.0, QColor("#30d158"))
        grad.setColorAt(0.70, QColor("#30d158"))
        grad.setColorAt(0.76, QColor("#ffd60a"))
        grad.setColorAt(0.86, QColor("#ff9f0a"))
        grad.setColorAt(0.91, RED)
        for c in range(2):
            x = c * (bar_w + gap)
            p.fillRect(QRectF(x, top, bar_w, h), QColor(0, 0, 0, 200))
            lh = h * self.frac(self.levels[c])
            p.fillRect(QRectF(x, top + h - lh, bar_w, lh), QBrush(grad))
            if self.holds[c] > self.MIN_DB:
                y = top + h - h * self.frac(self.holds[c])
                p.fillRect(QRectF(x, y - 1, bar_w, 2), RED if self.holds[c] >= 0 else QColor(255, 255, 255, 230))
        font = QFont(self.font())
        font.setPointSizeF(7)
        p.setFont(font)
        p.setPen(QColor(160, 160, 160))
        sx = 2 * bar_w + gap + 4
        for m in self.MARKS:
            y = top + h - h * self.frac(m)
            p.drawText(QPointF(sx, y + 3), f"+{m}" if m > 0 else str(m))
        p.drawText(QPointF(2, top + h + 12), "L")
        p.drawText(QPointF(bar_w + gap + 2, top + h + 12), "R")
        peak = max(self.holds)
        p.setPen(RED if self.clipped else QColor(170, 170, 170))
        p.drawText(QPointF(0, top + h + 26), "-∞" if peak <= -100 else f"{peak:.1f}")


# --------------------------------------------------------------------------- fader

FADER_POINTS = [(-60, 0.0), (-40, 0.12), (-30, 0.22), (-20, 0.36), (-10, 0.55), (-5, 0.66), (0, 0.78), (6, 0.89), (12, 1.0)]


def fader_pos(db: float) -> float:
    if db <= FADER_POINTS[0][0]:
        return 0.0
    for (d0, p0), (d1, p1) in zip(FADER_POINTS, FADER_POINTS[1:]):
        if db <= d1:
            return p0 + (db - d0) / (d1 - d0) * (p1 - p0)
    return 1.0


def fader_db(pos: float) -> float:
    if pos <= 0:
        return FADER_POINTS[0][0]
    for (d0, p0), (d1, p1) in zip(FADER_POINTS, FADER_POINTS[1:]):
        if pos <= p1:
            return d0 + (pos - p0) / (p1 - p0) * (d1 - d0)
    return FADER_POINTS[-1][0]


class FaderWidget(QWidget):
    valueChanged = Signal(float)
    KNOB_H = 30
    MARKS = [12, 6, 0, -5, -10, -20, -30, -40, -60]

    def __init__(self, parent=None):
        super().__init__(parent)
        self.db = 0.0
        self._drag_start: Optional[tuple[float, float]] = None
        self.setMinimumSize(76, 240)
        self.setToolTip("ドラッグで音量調整（Shift で微調整、ダブルクリックで 0 dB）")

    def set_db(self, db: float) -> None:
        self.db = max(SILENCE_DB, min(12.0, db))
        self.update()

    def _travel(self) -> float:
        return self.height() - self.KNOB_H

    def _y(self, db: float) -> float:
        return (1 - fader_pos(db)) * self._travel() + self.KNOB_H / 2

    def paintEvent(self, _):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        cx = self.width() / 2 + 10
        font = QFont(self.font())
        font.setPointSizeF(7)
        p.setFont(font)
        for m in self.MARKS:
            y = self._y(m)
            p.setPen(QColor(220, 220, 220) if m == 0 else QColor(150, 150, 150))
            p.drawText(QRectF(0, y - 6, 22, 12), Qt.AlignRight | Qt.AlignVCenter,
                       "-∞" if m <= -60 else (f"+{m}" if m > 0 else str(m)))
            p.setPen(QPen(QColor(150, 150, 150, 230 if m == 0 else 110), 1))
            half = 15 if m == 0 else 11
            p.drawLine(QPointF(cx - half, y), QPointF(cx + half, y))
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(0, 0, 0, 190))
        p.drawRoundedRect(QRectF(cx - 2.5, self.KNOB_H / 2, 5, self._travel()), 2, 2)
        y = self._y(self.db)
        knob = QRectF(cx - 18, y - self.KNOB_H / 2, 36, self.KNOB_H)
        grad = QLinearGradient(knob.topLeft(), knob.bottomLeft())
        grad.setColorAt(0, QColor(220, 220, 220))
        grad.setColorAt(1, QColor(140, 140, 140))
        p.setBrush(grad)
        p.setPen(QPen(QColor(0, 0, 0, 110), 0.5))
        p.drawRoundedRect(knob, 4, 4)
        p.fillRect(QRectF(knob.left(), y - 1, knob.width(), 2), QColor(20, 20, 20))

    def mousePressEvent(self, e):
        self._drag_start = (e.position().y(), fader_pos(self.db))

    def mouseMoveEvent(self, e):
        if not self._drag_start:
            return
        y0, p0 = self._drag_start
        fine = 0.2 if e.modifiers() & Qt.ShiftModifier else 1.0
        pos = max(0.0, min(1.0, p0 - (e.position().y() - y0) / max(self._travel(), 1) * fine))
        self._emit(round(fader_db(pos), 1))

    def mouseReleaseEvent(self, _):
        self._drag_start = None

    def mouseDoubleClickEvent(self, _):
        self._emit(0.0)

    def wheelEvent(self, e):
        step = 0.5 if e.angleDelta().y() > 0 else -0.5
        self._emit(round(self.db + step, 1))

    def _emit(self, db: float) -> None:
        self.set_db(db)
        self.valueChanged.emit(self.db)
