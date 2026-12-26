# Сборка: build\app — готовая программа папкой, dist\Musorshchik-Setup.exe — установщик, dist\version.txt — для кнопки обновления.
# Нужны Ruby 3.4 (gem install ocran:1.5.1 glimmer-dsl-libui:0.13.1) и NSIS. Без NSIS: -NoSetup.
param([switch]$NoSetup)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot)
$ruby = if (Get-Command ruby -ErrorAction SilentlyContinue) { (Get-Command ruby).Source } else { 'C:\Ruby34-x64\bin\ruby.exe' }
$env:Path = (Split-Path $ruby) + ';' + $env:Path
$ver = [regex]::Match([IO.File]::ReadAllText("$PWD\lib\version.rb"), "VERSION = '(\d+\.\d+\.\d+)'").Groups[1].Value
if (-not $ver) { throw 'Не найдена VERSION в lib\version.rb' }

& $ruby tools\fix_ocran.rb
if ($LASTEXITCODE) { throw 'fix_ocran' }
if (Test-Path build\app) { Remove-Item build\app -Recurse -Force }
New-Item -ItemType Directory -Force build, dist | Out-Null
$libs = Get-ChildItem lib\*.rb | ForEach-Object { "lib\$($_.Name)" }
& $ruby -S ocran scanner.rb @libs scanner.ico --quiet --windows --icon scanner.ico '--gem-full=glimmer-dsl-libui,libui' `
    --output Musorshchik.exe --output-dir build\app --set-file-version "$ver.0" --set-product-version "$ver.0" `
    --set-version-string ProductName Musorshchik --set-version-string FileDescription Musorshchik `
    --set-version-string CompanyName St_Max --set-version-string OriginalFilename Musorshchik.exe
if ($LASTEXITCODE) { throw 'ocran' }
foreach ($f in 'Musorshchik.exe', 'bin\rubyw.exe', 'src\scanner.rb', 'src\lib\mft_worker.rb', 'src\scanner.ico') {
    if (-not (Test-Path "build\app\$f")) { throw "в сборке нет $f" } }
Remove-Item build\app\*.bat     # запускаем через exe
if (Test-Path build\app\msys64) { Remove-Item build\app\msys64 -Recurse -Force }     # msys-2.0.dll программе не нужна
Copy-Item LICENSE, THIRD-PARTY.md build\app
# тексты лицензий Ruby и гемов
$gems = Split-Path (& $ruby -e "print Gem::Specification.find_by_name('ocran').gem_dir")
New-Item -ItemType Directory -Force build\app\licenses | Out-Null
$rubyLic = Join-Path (Split-Path (Split-Path $ruby)) 'LICENSE.txt'
if (Test-Path $rubyLic) { Copy-Item $rubyLic build\app\licenses\ruby.txt }
foreach ($g in Get-ChildItem build\app\lib\ruby\gems\*\gems\* | Where-Object PSIsContainer) {
    Get-ChildItem "$gems\$($g.Name)" -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(MIT-)?(LICEN[CS]E|COPYING)' } |
        ForEach-Object { Copy-Item $_.FullName "build\app\licenses\$($g.Name)-$($_.Name)" } }

if (-not $NoSetup) {
    $nsis = @((Get-Command makensis -ErrorAction SilentlyContinue).Source, "${env:ProgramFiles(x86)}\NSIS\makensis.exe", "$env:ProgramFiles\NSIS\makensis.exe") |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $nsis) { throw 'Не найден NSIS (makensis.exe)' }
    & $nsis /V2 "/DVERSION=$ver" installer\setup.nsi
    if ($LASTEXITCODE) { throw 'makensis' }
    $sha = (Get-FileHash dist\Musorshchik-Setup.exe -Algorithm SHA256).Hash.ToLower()
    [IO.File]::WriteAllText("$PWD\dist\version.txt", "version=$ver`nsha256=$sha`n")
}
"Готово: Мусорщик $ver"