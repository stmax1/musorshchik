"""Вкладки «Что выросло», «Что удалить» и «Дубликаты». Номера вкладок: 1, 2, 3."""
import os
import time

from conftest import zhdat

MB = 1024 * 1024


def bolshoy(put, mb, dney=0):
    put.parent.mkdir(parents=True, exist_ok=True)
    with open(put, "wb") as f:
        f.truncate(mb * MB)
    if dney:
        t = time.time() - dney * 86400
        os.utime(put, (t, t))


def gotovo(p, slova, sekund=20):
    """Дождаться надписи с этими словами и вернуть её."""
    return zhdat(lambda: next((s for s in p.teksty() if slova in s), None), sekund, f"надпись «{slova}»")


def test_vyroslo(zapusk):
    p = zapusk("--tab", "1")
    gotovo(p, "это сканирование первое")
    p.zakryt()
    time.sleep(1.1)
    bolshoy(zapusk.papka / "novoe" / "a.bin", 100)
    p = zapusk("--tab", "1")
    s = gotovo(p, "+100 МБ")
    assert "dannye" in s
    t = zhdat(p.tablica, 5, "таблица")
    assert len(t) == 1
    assert t[0][0].endswith(r"\novoe") and t[0][1] == "+100 МБ" and t[0][3] == "100 МБ"
    p.snimok("vyroslo")


def test_sovety_nichego_ne_otmecheno(zapusk):
    bolshoy(zapusk.papka / "Downloads" / "setup.exe", 5, 400)
    bolshoy(zapusk.papka / "svezhiy.iso", 200)
    p = zapusk("--tab", "2")
    gotovo(p, "просканировано")
    p.nazhat(".*Найти")
    gotovo(p, "Найдено: 1 файл, 5,0 МБ")
    t = p.tablica()
    assert len(t) == 1 and "setup.exe" in t[0] and any("старый установщик" in x for x in t[0])
    p.snimok("sovety")
    p.nazhat(".*Удалить отмеченное.*")
    d = p.dialog("Мусорщик")
    assert any("Ничего не отмечено" in s for s in p.teksty(d))
    p.nazhat("OK|ОК", d)
    assert (zapusk.papka / "Downloads" / "setup.exe").exists()


def test_dublikaty_odna_kopiya_ostayotsya(zapusk):
    (zapusk.papka / "kopii").mkdir()
    dannye = os.urandom(2 * MB)
    odin, dva = zapusk.papka / "foto.raw", zapusk.papka / "kopii" / "foto (1).raw"
    odin.write_bytes(dannye)
    dva.write_bytes(dannye)
    (zapusk.papka / "drugoe.raw").write_bytes(os.urandom(2 * MB))
    p = zapusk("--tab", "3")
    gotovo(p, "просканировано")
    p.nazhat(".*Найти")
    gotovo(p, "Групп: 1, лишние копии занимают 2,0 МБ")
    assert len(p.tablica()) == 2
    p.nazhat(".*Отметить лишние копии")
    gotovo(p, "Отмечено: 1 файл, 2,0 МБ")
    p.snimok("dublikaty")
    p.nazhat(".*Удалить отмеченное.*")
    d = p.dialog("Мусорщик")
    assert any("foto (1).raw" in s for s in p.teksty(d))
    p.nazhat("Да|&Да|Yes", d)
    zhdat(lambda: not dva.exists(), 15, "удаление копии")
    d = p.dialog("Мусорщик")
    assert any("Перемещено в Корзину: 1 файл" in s for s in p.teksty(d))
    p.nazhat("OK|ОК", d)
    gotovo(p, "Одинаковых файлов не нашлось")
    assert odin.read_bytes() == dannye