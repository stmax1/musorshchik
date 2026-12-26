"""Сортировка по клику на заголовок. Главное: галочка остаётся на своём файле, и удаляется именно он."""
import ctypes
import time

import pytest

from conftest import zhdat
from test_knopki import soobshcheniya
from test_vkladki import bolshoy, gotovo


def imena(p, stolbec=0):
    return [s[stolbec] for s in p.tablica()]


def poryadok(p, stolbec, zhdem, gde=0):
    p.zagolovok(stolbec)
    zhdat(lambda: imena(p, gde) == zhdem, 5, f"порядок по «{stolbec}»: {zhdem}, сейчас {imena(p, gde)}")


def test_chto_udalit(zapusk):
    d = zapusk.papka / "Downloads"
    bolshoy(d / "b-setup.exe", 9, 400)
    bolshoy(d / "a" / "c-setup.exe", 30, 500)
    bolshoy(d / "z" / "a-setup.exe", 100, 600)
    p = zapusk("--tab", "2")
    gotovo(p, "просканировано")
    p.nazhat(".*Найти")
    gotovo(p, "Найдено: 3 файла")
    a, b, c = "a-setup.exe", "b-setup.exe", "c-setup.exe"
    p.galochka(b)
    gotovo(p, "Отмечено: 1 файл, 9,0 МБ")
    poryadok(p, "Файл", [a, b, c])
    poryadok(p, "Файл", [c, b, a])
    poryadok(p, "Размер", [a, c, b])  # 100, 30, 9: как числа, а не как текст
    poryadok(p, "Размер", [b, c, a])
    poryadok(p, "Изменён", [b, c, a])  # сначала новые
    poryadok(p, "Изменён", [a, c, b])
    poryadok(p, "Папка", [b, c, a])
    poryadok(p, "Папка", [a, c, b])
    p.zagolovok("Почему")
    assert sorted(imena(p)) == [a, b, c]
    poryadok(p, "Размер", [a, c, b])
    p.snimok("sortirovka")
    gotovo(p, "Отмечено: 1 файл, 9,0 МБ")
    p.nazhat(".*Удалить отмеченное.*")
    v = p.dialog("Мусорщик")
    tekst = " ".join(p.teksty(v))
    assert b in tekst and a not in tekst and c not in tekst
    p.nazhat("Да|&Да|Yes", v)
    zhdat(lambda: not (d / b).exists(), 15, "удаление отмеченного")
    p.nazhat("OK|ОК", p.dialog("Мусорщик"))
    zhdat(lambda: imena(p) == [a, c], 5, "порядок сохранился после удаления")
    assert (d / "a" / c).exists() and (d / "z" / a).exists()


def test_dublikaty(zapusk):
    for n, mb in (("x", 2), ("y", 12)):
        for k in ("1", "2"):
            put = zapusk.papka / k / f"{n}{k}.raw"
            put.parent.mkdir(exist_ok=True)
            put.write_bytes(n.encode() * (mb * 1024 * 1024))
    p = zapusk("--tab", "3")
    gotovo(p, "просканировано")
    p.nazhat(".*Найти")
    gotovo(p, "Групп: 2")
    p.nazhat(".*Отметить лишние копии")
    gotovo(p, "Отмечено: 2 файла, 14,0 МБ")
    poryadok(p, "Файл", ["x1.raw", "x2.raw", "y1.raw", "y2.raw"], 1)
    poryadok(p, "Размер", ["y1.raw", "y2.raw", "x1.raw", "x2.raw"], 1)
    gotovo(p, "Отмечено: 2 файла, 14,0 МБ")


def test_disk(programma):
    zhdat(programma.tablica, 20, "таблица")
    poryadok(programma, "Имя", ["arhiv.zip", "📁 video", "zametka.pdf"])
    poryadok(programma, "Размер", ["📁 video", "arhiv.zip", "zametka.pdf"])
    poryadok(programma, "Размер", ["zametka.pdf", "arhiv.zip", "📁 video"])
    programma.vybrat("arhiv.zip")  # выбирается та строка, что видна
    zhdat(lambda: any("Выбрано" in s and "arhiv.zip" in s for s in programma.teksty()), 5, "выбор после сортировки")


@pytest.mark.skipif(not ctypes.windll.shell32.IsUserAnAdmin(), reason="вкладка просит права администратора")
def test_avtozagruzka(zapusk):
    p = zapusk("--tab", "5")
    zhdat(p.tablica, 30, "список автозагрузки")
    bylo = sorted(imena(p))
    p.zagolovok("Название")
    zhdat(lambda: imena(p) == sorted(imena(p), key=str.lower), 5, "порядок по названию")
    assert sorted(imena(p)) == bylo

def test_vyroslo(zapusk):
    p = zapusk("--tab", "1")
    gotovo(p, "это сканирование первое")
    p.zakryt()
    time.sleep(1.1)
    bolshoy(zapusk.papka / "a" / "1.bin", 90)
    bolshoy(zapusk.papka / "b" / "1.bin", 200)
    p = zapusk("--tab", "1")
    gotovo(p, "+290 МБ")
    a, b = str(zapusk.papka / "a"), str(zapusk.papka / "b")
    poryadok(p, "Папка", [a, b])
    poryadok(p, "Изменение", [b, a])
    poryadok(p, "Изменение", [a, b])


@pytest.mark.skipif(not ctypes.windll.shell32.IsUserAnAdmin(), reason="вкладка просит права администратора")
def test_ostatki(zapusk):
    """Только поиск, ничего не удаляем."""
    # папки «удалённой программы» во временном профиле теста
    for papka in ("Local/Zzmusorprobe B", "Roaming/Zzmusorprobe A", "Local/Zzmusorprobe C"):
        bolshoy(zapusk.papka.parent / papka / "f.bin", {"A": 1, "B": 20, "C": 3}[papka[-1]])
    p = zapusk("--tab", "4")
    zhdat(p.tablica, 30, "список программ")
    pole = [e for e in p.okno.descendants(control_type="Edit") if e.is_visible()][-1]
    pole.set_edit_text("Zzmusorprobe")
    p.nazhat(".*Найти остатки")
    zhdat(lambda: soobshcheniya(p) or any("Похоже на" in s or "не найдено" in s for s in p.teksty()), 90, "поиск")
    time.sleep(1)
    for h in soobshcheniya(p):
        p.nazhat("OK|ОК", p.uia(h))
    zhdat(lambda: not soobshcheniya(p), 5, "закрытие сообщения")
    puti = [s[0] for s in p.tablica(-1)]
    assert len(puti) == 3, puti

    def konec():
        return [s[0][-1] for s in p.tablica(-1)]

    p.zagolovok("Размер", -1)
    zhdat(lambda: konec() == ["B", "C", "A"], 5, f"порядок по размеру, сейчас {konec()}")
    p.zagolovok("Путь", -1)
    zhdat(lambda: [s[0] for s in p.tablica(-1)] == sorted(puti, key=str.lower), 5, "порядок по пути")
