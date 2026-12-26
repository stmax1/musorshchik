# Общая часть тестов окна. Настройки программы: nastroiki.py рядом. Менять этот файл обычно не нужно.
import ctypes
import os
import re
import subprocess
import time
from pathlib import Path

import psutil
import pytest
import win32con
import win32gui
import win32process
import win32ui
from PIL import Image
from pywinauto import Application
from pywinauto.controls.common_controls import ListViewWrapper

import nastroiki

SNIMKI = Path(__file__).parent / "snimki"


def zhdat(uslovie, sekund=10, chto="условие"):
    """Ждать, пока uslovie() не вернёт что-то истинное. Возвращает это значение."""
    konec = time.monotonic() + sekund
    oshibka = None
    while time.monotonic() < konec:
        try:
            r = uslovie()
            if r:
                return r
        except Exception as e:  # окно ещё строится
            oshibka = e
        time.sleep(0.2)
    raise TimeoutError(f"не дождались за {sekund} с: {chto}" + (f" ({oshibka})" if oshibka else ""))


class Programma:
    """Запущенная тестом программа: только её процессы и только её окна."""

    def __init__(self, papka, env, dop=()):
        self.papka = papka
        args = [a.replace("{papka}", str(papka)) for a in nastroiki.ARGS] + list(dop)
        self.proc = subprocess.Popen([nastroiki.APP] + args, env=env)
        self.processy = {self.proc.pid: psutil.Process(self.proc.pid)}
        zhurnal = Path(env["TEMP"]) / "Мусорщик-ошибка.txt"
        try:
            self.hwnd = zhdat(lambda: self.nayti(nastroiki.TITLE + "$"), nastroiki.START_TIMEOUT, "главное окно")
        except TimeoutError as e:
            self.hwnd = 0
            self.zakryt()
            tekst = zhurnal.read_text("utf-8")[:3000] if zhurnal.exists() else "журнала ошибки нет"
            raise TimeoutError(f"{e}\n{tekst}")
        self.okno = self.uia(self.hwnd)

    def pids(self):
        for p in list(self.processy.values()):
            try:
                for c in p.children(recursive=True):
                    self.processy.setdefault(c.pid, c)
            except psutil.NoSuchProcess:
                pass
        # is_running() сверяет время запуска: чужой процесс с тем же номером не подойдёт
        return {pid for pid, p in self.processy.items() if p.is_running()}

    def nayti(self, title, klass=None):
        """hwnd видимого окна нашей программы с подходящим заголовком (регулярное выражение) или None."""
        nashi, naydeno = self.pids(), []

        def shag(h, _):
            if win32gui.IsWindowVisible(h) and win32process.GetWindowThreadProcessId(h)[1] in nashi \
                    and (klass is None or win32gui.GetClassName(h) == klass) \
                    and re.search(title, win32gui.GetWindowText(h)):
                naydeno.append(h)
            return True

        win32gui.EnumWindows(shag, None)
        return naydeno[0] if naydeno else None

    def dialog(self, title="", sekund=10, klass="#32770"):
        """Дождаться окна-вопроса или сообщения (#32770: обычный MessageBox Windows)."""
        return self.uia(zhdat(lambda: self.nayti(title, klass), sekund, f"окно «{title}»"))

    def nazhat(self, nadpis, okno=None):
        """Нажать кнопку по надписи (регулярное выражение), без мыши. Не ждёт закрытия вопроса, который она откроет."""
        k = (okno or self.okno).child_window(title_re=nadpis, control_type="Button")
        k.wait("exists enabled", timeout=10)
        k = k.wrapper_object()
        if k.handle:  # обычная кнопка Win32/WinForms
            win32gui.PostMessage(k.handle, win32con.BM_CLICK, 0, 0)
        else:         # WPF, Qt: у кнопки нет своего окна
            k.invoke()

    def teksty(self, okno=None):
        """Все надписи окна."""
        return [e.window_text() for e in (okno or self.okno).descendants(control_type="Text") if e.window_text()]

    def spisok(self, nomer=0):
        """Видимая таблица напрямую через сообщения ListView: UI Automation иногда не отдаёт в ней столбцы."""
        naydeno = []

        def shag(h, _):
            if win32gui.GetClassName(h) == "SysListView32" and win32gui.IsWindowVisible(h):
                naydeno.append(h)
            return True

        win32gui.EnumChildWindows(self.hwnd, shag, None)
        return ListViewWrapper(naydeno[nomer])

    def tablica(self, nomer=0):
        """Строки таблицы без столбца с галочками: список списков, пустые строки отброшены."""
        t = self.spisok(nomer)
        stroki = [[t.get_item(r, c).text() for c in range(t.column_count())] for r in range(t.item_count())]
        return [s if s[0] else s[1:] for s in stroki if any(s)]

    def vybrat(self, imya):
        """Выделить строку таблицы, в первой ячейке которой есть imya."""
        t = self.spisok()
        for r in range(t.item_count()):
            if imya in t.get_item(r, 0).text():
                t.get_item(r, 0).select()
                return
        raise AssertionError(f"в таблице нет строки «{imya}»")

    @staticmethod
    def klik(hwnd, x, y):
        """Щелчок сообщениями, без настоящей мыши. Координаты внутри окна hwnd."""
        lp = (y << 16) | (x & 0xFFFF)
        win32gui.PostMessage(hwnd, win32con.WM_LBUTTONDOWN, win32con.MK_LBUTTON, lp)
        win32gui.PostMessage(hwnd, win32con.WM_LBUTTONUP, 0, lp)
        time.sleep(0.5)

    def zagolovok(self, stolbec, nomer=0):
        """Щёлкнуть по заголовку столбца с этим названием."""
        t = self.spisok(nomer)
        imena = [c["text"] for c in t.columns()]
        h = t.get_header_control()
        r = h.get_column_rectangle(imena.index(stolbec))
        self.klik(h.handle, (r.left + r.right) // 2, (r.top + r.bottom) // 2)

    def galochka(self, imya):
        """Щёлкнуть по галочке в строке, где есть imya."""
        t = self.spisok()
        for r in range(t.item_count()):
            if any(imya in t.get_item(r, c).text() for c in range(1, t.column_count())):
                k = t.get_item(r, 0).rectangle(area="all")
                self.klik(t.handle, k.left + 14, (k.top + k.bottom) // 2)
                return
        raise AssertionError(f"в таблице нет строки «{imya}»")
    @staticmethod
    def uia(hwnd):
        return Application(backend="uia").connect(handle=hwnd).window(handle=hwnd)

    def snimok(self, imya):
        """Снимок только окна программы (PrintWindow), даже если его перекрыли другие окна."""
        SNIMKI.mkdir(exist_ok=True)
        l, t, r, b = win32gui.GetWindowRect(self.hwnd)
        w, h = r - l, b - t
        dc = win32gui.GetWindowDC(self.hwnd)
        src = win32ui.CreateDCFromHandle(dc)
        mem, bmp = src.CreateCompatibleDC(), win32ui.CreateBitmap()
        try:
            bmp.CreateCompatibleBitmap(src, w, h)
            mem.SelectObject(bmp)
            ctypes.windll.user32.PrintWindow(self.hwnd, mem.GetSafeHdc(), 2)
            img = Image.frombuffer("RGB", (w, h), bmp.GetBitmapBits(True), "raw", "BGRX", 0, 1)
            put = SNIMKI / f"{imya}.png"
            img.save(put)
            return put
        finally:
            mem.DeleteDC()
            src.DeleteDC()
            win32gui.ReleaseDC(self.hwnd, dc)
            win32gui.DeleteObject(bmp.GetHandle())

    def zakryt(self):
        """Закрыть как крестиком; если не вышло, завершить только свои процессы."""
        self.pids()
        if win32gui.IsWindow(self.hwnd):
            win32gui.PostMessage(self.hwnd, win32con.WM_CLOSE, 0, 0)
        try:
            zhdat(lambda: not self.pids(), 10, "закрытие программы")
            return True
        except TimeoutError:
            for pid in self.pids():
                try:
                    self.processy[pid].kill()
                except psutil.NoSuchProcess:
                    pass
            return False


@pytest.fixture
def zapusk(request, tmp_path):
    """zapusk("--tab", "3") открывает программу; у всех запусков одного теста общая папка и настройки."""
    papka = tmp_path / "dannye"
    papka.mkdir()
    if hasattr(nastroiki, "podgotovka"):
        nastroiki.podgotovka(papka)
    # Свои настройки и временные файлы, чтобы не испортить настройки пользователя
    env = os.environ.copy()
    env["MUSOR_NO_UPDATE_CHECK"] = "1"
    for imya, put in {"APPDATA": "Roaming", "LOCALAPPDATA": "Local", "TEMP": "Temp", "TMP": "Temp"}.items():
        p = tmp_path / put
        p.mkdir(exist_ok=True)
        env[imya] = str(p)
    zapuschennye = []

    def otkryt(*dop):
        zapuschennye.append(Programma(papka, env, dop))
        return zapuschennye[-1]

    otkryt.papka = papka
    yield otkryt
    for p in zapuschennye:
        if getattr(getattr(request.node, "rezultat", None), "failed", False) and win32gui.IsWindow(p.hwnd):
            try:
                print("снимок:", p.snimok("OSHIBKA_" + re.sub(r"\W+", "_", request.node.name)))
            except Exception as e:
                print("снимок не получился:", e)
        p.zakryt()


@pytest.fixture
def programma(zapusk):
    return zapusk()


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    itog = yield
    if call.when == "call":
        item.rezultat = itog.get_result()
