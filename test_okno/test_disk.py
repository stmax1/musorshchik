"""Мусорщик, вкладка «Диск»: 6,0 МБ video\film.mp4 + 3,0 МБ arhiv.zip + 1,0 МБ zametka.pdf = 10,0 МБ."""
import os
from pathlib import Path

import pytest
from conftest import zhdat

NASTOYASHCHAYA_TEMA = Path(os.environ["APPDATA"]) / "Musorshchik" / "theme"


@pytest.fixture
def m(programma):
    zhdat(lambda: programma.tablica(), 20, "результат сканирования")
    return programma


def test_razmery_i_poryadok(m):
    t = m.tablica()
    assert [s[1] for s in t] == ["6,0 МБ", "3,0 МБ", "1,0 МБ"]
    assert [s[2] for s in t] == ["60,0%", "30,0%", "10,0%"]
    assert "video" in t[0][0] and t[1][0] == "arhiv.zip" and t[2][0] == "zametka.pdf"


def test_itog_v_stroke_sostoyaniya(m):
    assert any("10,0 МБ" in s and "dannye" in s for s in m.teksty())


def test_vybor_fayla_pokazyvaet_ego_vnizu(m):
    assert "Ничего не выбрано" in m.teksty()
    m.vybrat("arhiv.zip")
    zhdat(lambda: "Ничего не выбрано" not in m.teksty(), 5, "надпись о выбранном файле")


def test_udalit_bez_vybora_nichego_ne_udalyaet(m):
    m.nazhat("Удалить в Корзину")
    d = m.dialog("Мусорщик")
    assert any("Сначала выберите" in s for s in m.teksty(d))
    m.nazhat("OK|ОК", d)
    assert (m.papka / "arhiv.zip").exists()


def test_otvet_net_ostavlyaet_fayl(m):
    m.vybrat("arhiv.zip")
    zhdat(lambda: "Ничего не выбрано" not in m.teksty(), 5, "выбор файла")
    m.nazhat("Удалить в Корзину")
    d = m.dialog("Удаление в Корзину")
    assert any("arhiv.zip" in s and "3,0 МБ" in s for s in m.teksty(d))
    m.nazhat("Нет|&Нет|No", d)
    zhdat(lambda: m.nayti("Удаление в Корзину", "#32770") is None, 5, "закрытие вопроса")
    assert (m.papka / "arhiv.zip").stat().st_size == 3 * 1024 * 1024
    assert len(m.tablica()) == 3


def test_temnaya_tema_pereklyuchaetsya(m):
    do = NASTOYASHCHAYA_TEMA.read_bytes() if NASTOYASHCHAYA_TEMA.exists() else None
    m.nazhat(".*Тёмная")
    m.okno.child_window(title_re=".*Светлая", control_type="Button").wait("exists", timeout=10)
    m.nazhat(".*Светлая")
    m.okno.child_window(title_re=".*Тёмная", control_type="Button").wait("exists", timeout=10)
    # настройка пользователя не тронута: у теста своя папка APPDATA
    assert (NASTOYASHCHAYA_TEMA.read_bytes() if NASTOYASHCHAYA_TEMA.exists() else None) == do


def test_sklonenie_chisel(m):
    # внутри dannye: 3 файла и 1 папка (video)
    stroka = next(s for s in m.teksty() if "dannye" in s)
    assert ", 3 файла, 1 папка, " in stroka


def test_sklonenie_v_voprose_ob_udalenii(m):
    m.vybrat("video")
    zhdat(lambda: "Ничего не выбрано" not in m.teksty(), 5, "выбор папки")
    m.nazhat("Удалить в Корзину")
    d = m.dialog("Удаление в Корзину")
    assert any("папку (1 файл)?" in s for s in m.teksty(d))
    m.nazhat("Нет|&Нет|No", d)
    zhdat(lambda: m.nayti("Удаление в Корзину", "#32770") is None, 5, "закрытие вопроса")
    assert (m.papka / "video" / "film.mp4").exists()
