# ONNX Runtime для сборки движка на Windows: заголовки в Sources\COnnxRuntime\include, библиотека в vendor\onnxruntime\lib.
# Строки латиницей: PowerShell 5 читает файл без BOM как cp1251.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$v = '1.23.2'
$name = "onnxruntime-win-x64-$v"
$sha = '0b38df9af21834e41e73d602d90db5cb06dbd1ca618948b8f1d66d607ac9f3cd'
$dst = Join-Path $root 'vendor\onnxruntime'
if ((Test-Path "$dst\VERSION") -and ((Get-Content "$dst\VERSION") -eq $name) -and (Test-Path "$dst\ThirdPartyNotices.txt")) { "ONNX Runtime $v is in place"; exit 0 }
$zip = Join-Path $env:TEMP "$name.zip"
Invoke-WebRequest "https://github.com/microsoft/onnxruntime/releases/download/v$v/$name.zip" -OutFile $zip
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $sha.ToUpper()) { throw 'ONNX Runtime archive checksum mismatch' }
$tmp = Join-Path $env:TEMP $name
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
tar -xf $zip -C $env:TEMP
if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
New-Item -ItemType Directory -Force "$dst\lib" | Out-Null
Copy-Item "$tmp\lib\onnxruntime.dll", "$tmp\lib\onnxruntime.lib", "$tmp\lib\onnxruntime_providers_shared.dll" "$dst\lib\" -ErrorAction SilentlyContinue
Copy-Item "$tmp\include\*.h" (Join-Path $root 'Sources\COnnxRuntime\include')
Copy-Item "$tmp\LICENSE", "$tmp\ThirdPartyNotices.txt" $dst
Set-Content "$dst\VERSION" $name
"ONNX Runtime $v is in place"
