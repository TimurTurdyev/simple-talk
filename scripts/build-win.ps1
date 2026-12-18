# Сборка для Windows: build\SimpleTalk - окно на Qt (SimpleTalk.exe) и движок в engine\ (SimpleTalkEngine.exe,
# библиотеки Swift, веб-интерфейс, воркер, uv и ffmpeg закреплённых версий);
# рядом build\SimpleTalk-<версия>-win64.zip. Нужны Qt для MSVC (-Qt или QT_DIR), cmake и ninja в PATH.
# Строки латиницей: PowerShell 5 читает файл без BOM как cp1251 и ломается на русских буквах.
# -Iscc: компилятор Inno Setup 6 для установщика build\SimpleTalk-<версия>-setup.exe (без него - только zip).
param([string]$Qt = $env:QT_DIR, [string]$Iscc = '')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
Set-Location $root

# uv 0.13 на части сетей не может подключиться к CDN с torch, 0.9.17 проверен.
$uvVersion = '0.9.17'
$uvSha = 'ebc76197bf3e1a58f9dac6f70f49b0ebd3e6907ab35289ce228bce5ba8a3f201'
$ffVersion = '7.1.1'
$ffSha = '04861d3339c5ebe38b56c19a15cf2c0cc97f5de4fa8910e4d47e5e6404e4a2d4'

function Fetch($url, $sha, $name) {
    $cache = Join-Path $root 'build\downloads'
    New-Item -ItemType Directory -Force $cache | Out-Null
    $file = Join-Path $cache $name
    if (-not (Test-Path $file) -or (Get-FileHash $file -Algorithm SHA256).Hash -ne $sha.ToUpper()) {
        Invoke-WebRequest $url -OutFile $file
        if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $sha.ToUpper()) { throw "checksum mismatch: $name" }
    }
    $file
}

powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'sqlite.ps1')
powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'onnxruntime.ps1')
$version = (Select-String -Path Sources\TalkAPI\Protocol.swift -Pattern 'public let version = "(.+)"').Matches[0].Groups[1].Value
swift build -c release --product talk-win
if ($LASTEXITCODE -ne 0) { throw 'swift build failed' }
$bin = (swift build -c release --show-bin-path).Trim()

$out = Join-Path $root 'build\SimpleTalk'
# Движок со своими библиотеками отдельно от окна: у Swift и Qt свои наборы DLL.
$eng = Join-Path $out 'engine'
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force $out, $eng, "$eng\tools", "$eng\worker\windows", "$out\licenses" | Out-Null
Copy-Item "$bin\talk-win.exe" "$eng\SimpleTalkEngine.exe"
Copy-Item "$bin\*.dll" $eng -ErrorAction SilentlyContinue
# Модели в движке: ONNX Runtime рядом с программой.
Copy-Item vendor\onnxruntime\lib\*.dll $eng

# Библиотеки Swift той версии, которой собрано.
$swiftVersion = ((swift --version 2>&1 | Select-String 'Swift version ([0-9.]+)').Matches[0].Groups[1].Value)
$runtime = Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes\$swiftVersion\usr\bin"
if (-not (Test-Path $runtime)) { throw "no Swift runtime at $runtime" }
Copy-Item "$runtime\*.dll" $eng

Copy-Item -Recurse web "$eng\web"
Copy-Item LICENSE "$out\LICENSE.txt"
Copy-Item NOTICE "$out\NOTICE.txt"

Copy-Item worker\talk.py "$eng\worker\"
Copy-Item worker\windows\pyproject.toml, worker\windows\uv.lock "$eng\worker\windows\"
New-Item -ItemType Directory -Force "$eng\worker\windows\pypi" | Out-Null
Copy-Item worker\windows\pypi\pyproject.toml, worker\windows\pypi\uv.lock "$eng\worker\windows\pypi\"

$uvZip = Fetch "https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-x86_64-pc-windows-msvc.zip" $uvSha "uv-$uvVersion.zip"
tar -xf $uvZip -C "$eng\tools" uv.exe
$ffZip = Fetch "https://github.com/GyanD/codexffmpeg/releases/download/$ffVersion/ffmpeg-$ffVersion-essentials_build.zip" $ffSha "ffmpeg-$ffVersion.zip"
tar -xf $ffZip -C "$eng\tools" --strip-components 2 "ffmpeg-$ffVersion-essentials_build/bin/ffmpeg.exe" "ffmpeg-$ffVersion-essentials_build/bin/ffprobe.exe"
tar -xf $ffZip -C "$out\licenses" --strip-components 1 "ffmpeg-$ffVersion-essentials_build/LICENSE"
Rename-Item "$out\licenses\LICENSE" 'ffmpeg-LICENSE.txt'

# Окно на Qt: Qt отдельными библиотеками рядом (условие LGPL), к ним уведомление и тексты лицензий.
if (-not $Qt -or -not (Test-Path "$Qt\bin\windeployqt.exe")) { throw 'no Qt: pass -Qt <Qt>\msvc2022_64 or set QT_DIR' }
$qb = Join-Path $root 'build\qt'
$vcvars = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -find 'VC\Auxiliary\Build\vcvars64.bat'
cmd /c "call `"$vcvars`" >nul && cmake -S qt -B `"$qb`" -G Ninja -DCMAKE_CXX_COMPILER=cl -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH=`"$Qt`" -DSIMPLE_TALK_VERSION=$version && cmake --build `"$qb`""
if ($LASTEXITCODE -ne 0) { throw 'qt window build failed' }
Copy-Item "$qb\SimpleTalkWindow.exe" "$out\SimpleTalk.exe"
& "$Qt\bin\windeployqt.exe" --release --qmldir qt\qml --translations ru --no-opengl-sw "$out\SimpleTalk.exe"
if ($LASTEXITCODE -ne 0) { throw 'windeployqt failed' }
Get-ChildItem "$eng\*" -Include vcruntime140*.dll, msvcp140*.dll, concrt140.dll -File | Copy-Item -Destination $out
# windeployqt kladyot vse stili Qt Quick Controls; okno - FluentWinUI3, emu nuzhny Fusion i Basic.
foreach ($style in 'Material', 'Imagine', 'Universal', 'Windows') {
    Remove-Item -Recurse -Force "$out\qml\QtQuick\Controls\$style" -ErrorAction SilentlyContinue
    Remove-Item -Force "$out\Qt6QuickControls2$style*.dll" -ErrorAction SilentlyContinue
}
Copy-Item packaging\licenses\* "$out\licenses\"
# Лицензии того, что вошло в движок и окно: ONNX Runtime, swift-crypto, шрифт PT Serif.
Copy-Item vendor\onnxruntime\LICENSE "$out\licenses\onnxruntime-LICENSE.txt"
Copy-Item vendor\onnxruntime\ThirdPartyNotices.txt "$out\licenses\onnxruntime-ThirdPartyNotices.txt"
Copy-Item .build\checkouts\swift-crypto\LICENSE.txt "$out\licenses\swift-crypto-LICENSE.txt"
Copy-Item .build\checkouts\swift-crypto\NOTICE.txt "$out\licenses\swift-crypto-NOTICE.txt"
Copy-Item packaging\Fonts\OFL.txt "$out\licenses\PT-Serif-OFL.txt"

$zip = Join-Path $root "build\SimpleTalk-$version-win64.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $out -DestinationPath $zip
"built $zip ($([math]::Round((Get-Item $zip).Length / 1MB)) MB)"

# Установщик: в профиль пользователя, ярлыки, удаление через "Приложения", "Открыть с помощью" для звука.
$iscc = @($Iscc, "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe") |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($iscc) {
    & $iscc /Q "/DVersion=$version" "/DSource=$out" "/DOutput=$(Join-Path $root 'build')" packaging\windows\simple-talk.iss
    if ($LASTEXITCODE -ne 0) { throw 'installer build failed' }
    $setup = Join-Path $root "build\SimpleTalk-$version-setup.exe"
    "built $setup ($([math]::Round((Get-Item $setup).Length / 1MB)) MB)"
} else {
    'no Inno Setup: installer skipped'
}
