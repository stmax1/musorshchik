"""Сообщения программы: на одно нажатие ровно одно окно, и после «ОК» оно не возвращается.

Таймер libui тикает и при открытом сообщении: в 1.0.0 оно из-за этого открывалось снова и снова.
"""
import ctypes
import time

import pytest
import win32gui
import win32process

from conftest import zhdat
from test_vkladki import gotovo

ADMIN = bool(ctypes.windll.shell32.IsUserAnAdmin())


def soobshcheniya(p):
    nashi, okna = p.pids(), []

    def shag(h, _):
        if win32gui.IsWindowVisible(h) and win32gui.GetClassName(h) == "#32770" \
                and win32process.GetWindowThreadProcessId(h)[1] in nashi:
            okna.append(h)
        return True

    win32gui.EnumWindows(shag, None)
    return okna


def odno(p, knopka, sekund=10):
    """Нажать кнопку; должно появиться одно сообщение и исчезнуть после ответа. Возвращает его текст."""
    p.nazhat(knopka)
    zhdat(lambda: soobshcheniya(p), sekund, f"сообщение после «{knopka}»")
    time.sleep(2)
    okna = soobshcheniya(p)
    assert len(okna) == 1, f"после «{knopka}» открыто окон: {len(okna)}"
    d = p.uia(okna[0])
    tekst = " ".join(p.teksty(d))
    p.nazhat("OK|ОК|Нет|&Нет|No|&No", d)
    zhdat(lambda: not soobshcheniya(p), 5, "закрытие сообщения")
    time.sleep(1)
    assert not soobshcheniya(p), f"после ответа на «{knopka}» сообщение вернулось"
    return tekst


def test_obnovleniya(programma):
    tekst = odno(programma, ".*Обновления", 60)
    assert "верси" in tekst or "Обновление не вышло" in tekst
    odno(programma, ".*Обновления", 60)  # кнопка снова работает
    assert programma.zakryt()


@pytest.mark.skipif(not ADMIN, reason="вкладка просит права администратора")
def test_programmy(zapusk):
    p = zapusk("--tab", "4")
    zhdat(p.tablica, 30, "список программ")
    assert "выберите программу" in odno(p, ".*Поиск остатков")
    assert "Введите название" in odno(p, ".*Найти остатки")
    # часть найденного относится к установленной программе: сообщение приходит из таймера
    imya = next(s[0] for s in p.tablica() if "Python" in s[0] or "Git" in s[0])
    pole = [e for e in p.okno.descendants(control_type="Edit") if e.is_visible()][-1]
    pole.set_edit_text(imya.split()[0])
    p.nazhat(".*Найти остатки")
    zhdat(lambda: soobshcheniya(p) or any("Похоже на" in s or "не найдено" in s for s in p.teksty()), 60, "поиск остатков")
    time.sleep(2)
    okna = soobshcheniya(p)
    assert len(okna) <= 1, f"открыто окон: {len(okna)}"
    print("сообщение из таймера:", len(okna))
    for h in okna:
        p.nazhat("OK|ОК", p.uia(h))
    zhdat(lambda: not soobshcheniya(p), 5, "закрытие сообщения")
    assert p.zakryt()


@pytest.mark.skipif(not ADMIN, reason="вкладка просит права администратора")
def test_avtozagruzka(zapusk):
    p = zapusk("--tab", "5")
    p.okno.child_window(title="Удалить из автозагрузки").wait("exists", timeout=30)
    assert "выберите запись" in odno(p, "Удалить из автозагрузки")
    assert "выберите запись" in odno(p, "Открыть папку файла")
    assert p.zakryt()


@pytest.mark.skipif(not ADMIN, reason="вкладка просит права администратора")
def test_ochistka(zapusk):
    p = zapusk("--tab", "6")
    p.okno.child_window(title_re=".*Очистить отмеченное").wait("exists", timeout=30)
    assert "Анализ" in odno(p, ".*Очистить отмеченное")
    p.nazhat(".*Анализ")
    gotovo(p, "Можно освободить", 90)
    p.nazhat(".*Снять всё")
    assert "Ничего не отмечено" in odno(p, ".*Очистить отмеченное")
    assert p.zakryt()