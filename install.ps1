# Установка последней версии Мусорщика одной командой в PowerShell (права администратора не нужны):
#   irm https://github.com/stmax1/musorshchik/raw/main/install.ps1 | iex
& {
    $ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $repo = 'https://github.com/stmax1/musorshchik'
    $dir = Join-Path $env:TEMP "musor-setup-$([guid]::NewGuid())"
    New-Item -ItemType Directory $dir | Out-Null
    try {
        Invoke-WebRequest "$repo/releases/latest/download/version.txt" -OutFile "$dir\version.txt" -UseBasicParsing
        $t = [IO.File]::ReadAllText("$dir\version.txt")
        if ($t -notmatch '(?m)^version=(\d+\.\d+\.\d+)\s*$') { throw 'Не удалось узнать последнюю версию' }; $ver = $Matches[1]
        if ($t -notmatch '(?m)^sha256=([0-9a-f]{64})\s*$') { throw 'Нет контрольной суммы' }; $sha = $Matches[1]
        Write-Host "Мусорщик ${ver}: скачиваю..."
        Invoke-WebRequest "$repo/releases/download/v$ver/Musorshchik-Setup.exe" -OutFile "$dir\Musorshchik-Setup.exe" -UseBasicParsing
        if ((Get-FileHash "$dir\Musorshchik-Setup.exe" -Algorithm SHA256).Hash -ne $sha) { throw 'Файл скачался с ошибкой: не сошлась контрольная сумма' }
        Write-Host 'Устанавливаю...'
        $p = Start-Process "$dir\Musorshchik-Setup.exe" -ArgumentList '/S', '/RESTART' -PassThru; $null = $p.Handle
        $p.WaitForExit()      # не -Wait: он ждал бы и саму открывшуюся программу
        if ($p.ExitCode -eq 3) { throw 'Мусорщик открыт: закройте его и повторите команду' }
        if ($p.ExitCode) { throw "Установщик вернул ошибку $($p.ExitCode)" }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host 'Готово: программа открывается, ярлык «Мусорщик» в меню «Пуск».' -ForegroundColor Green
}