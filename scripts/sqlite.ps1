# Качает исходник SQLite для сборки на Windows: системного SQLite с FTS5 там нет.
# Строки латиницей: PowerShell 5 читает файл без BOM как cp1251 и ломается на русских буквах.
$ErrorActionPreference = 'Stop'
$version = '3500400'
$sha256 = '1d3049dd0f830a025a53105fc79fd2ab9431aea99e137809d064d8ee8356b032'
$dst = Join-Path $PSScriptRoot '..\Sources\CSQLite'
if (Test-Path (Join-Path $dst 'sqlite3.c')) { 'SQLite is already in place'; exit 0 }
$zip = Join-Path $env:TEMP "sqlite-$version.zip"
Invoke-WebRequest "https://www.sqlite.org/2025/sqlite-amalgamation-$version.zip" -OutFile $zip
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $sha256.ToUpper()) { throw 'SQLite archive checksum mismatch' }
$tmp = Join-Path $env:TEMP "sqlite-$version"
Expand-Archive $zip $tmp -Force
Copy-Item (Join-Path $tmp "sqlite-amalgamation-$version\sqlite3.c") $dst
Copy-Item (Join-Path $tmp "sqlite-amalgamation-$version\sqlite3.h") (Join-Path $dst 'include')
"SQLite $version is in place"
