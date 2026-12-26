# Мусорщик: тесты окна. Файлы для проверки создаются во временной папке.
# Проверяется собранная программа: build.bat -NoSetup, другой путь — в переменной MUSOR_APP.
import os
from pathlib import Path

APP = os.environ.get("MUSOR_APP") or str(Path(__file__).parent.parent / "build" / "app" / "Musorshchik.exe")
ARGS = ["{papka}"]
TITLE = r"Мусорщик"
START_TIMEOUT = 60

MB = 1024 * 1024


def podgotovka(papka):
    (papka / "video").mkdir()
    (papka / "video" / "film.mp4").write_bytes(b"\0" * (6 * MB))
    (papka / "arhiv.zip").write_bytes(b"\0" * (3 * MB))
    (papka / "zametka.pdf").write_bytes(b"\0" * (1 * MB))