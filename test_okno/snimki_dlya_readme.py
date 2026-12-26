"""Снимки для README на придуманных файлах: python snimki_dlya_readme.py <папка>"""
import os
import sys
import time
from pathlib import Path

import conftest
from conftest import Programma, zhdat

MB = 1024 * 1024
FAYLY = {
    r"Видео\Отпуск 2025.mp4": 5200, r"Видео\День рождения.mp4": 2400, r"Видео\Концерт.mkv": 3900,
    r"Фото\2024\Горы.raw": 640, r"Фото\2024\Озеро.raw": 610, r"Фото\2025\Город.raw": 720, r"Фото\2025\Море.raw": 580,
    r"Downloads\setup-editor.exe": 420, r"Downloads\Горы.raw": 640, r"Downloads\backup-old.zip": 1500,
    r"Downloads\linux.iso": 2900, r"Музыка\Сборник.flac": 900, r"Документы\Отчёт.pdf": 60, r"Документы\Книга.pdf": 180,
    r"Проекты\Архив\2023.7z": 1100, r"Проекты\База\dump.log": 800,
}


def main(kuda):
    papka = Path(os.environ["SystemDrive"] + "\\Демо")
    for imya, mb in FAYLY.items():
        p = papka / imya
        p.parent.mkdir(parents=True, exist_ok=True)
        os.system(f'fsutil sparse setflag "{p}" >nul 2>nul' if p.exists() else f'type nul > "{p}" && fsutil sparse setflag "{p}" >nul')
        with open(p, "r+b") as f:
            f.truncate(mb * MB)
        t = time.time() - 300 * 86400
        os.utime(p, (t, t))
    for imya in (r"Фото\2024\Горы.raw", r"Downloads\Горы.raw"):  # чтобы нашёлся дубликат, хватит нулей
        assert (papka / imya).stat().st_size == 640 * MB
    env = dict(os.environ, MUSOR_NO_UPDATE_CHECK="1")
    conftest.SNIMKI = Path(kuda)
    p = Programma(papka, env)
    zhdat(p.tablica, 30, "сканирование")
    time.sleep(2)
    p.snimok("disk")
    p.zakryt()
    p = Programma(papka, env, ["--tab", "3"])
    zhdat(lambda: any("просканировано" in s for s in p.teksty()), 30, "вкладка")
    p.nazhat(".*Найти")
    zhdat(lambda: any("Групп:" in s for s in p.teksty()), 120, "дубликаты")
    p.nazhat(".*Отметить лишние копии")
    time.sleep(1)
    p.snimok("dupes")
    p.zakryt()


main(sys.argv[1])