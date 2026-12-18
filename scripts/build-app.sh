#!/bin/sh
# Собирает build/SimpleTalk.app. SIGN="Developer ID Application: ..." - подпись для раздачи через Apple.
# UPDATE_MANIFEST=http://127.0.0.1:8000/latest.json - пробная копия берет обновления оттуда, выпуск собирается без него.
# Без SIGN - локальный сертификат "Simple Talk Local", если он есть в связке ключей, иначе ad-hoc.
set -eu
cd "$(dirname "$0")/.."

CONFIG=${CONFIG:-release}
APP=${APP:-build/SimpleTalk.app}
VERSION=$(sed -n 's/^public let version = "\(.*\)"/\1/p' Sources/TalkAPI/Protocol.swift)
sh scripts/onnxruntime.sh

swift build -c "$CONFIG" --product SimpleTalk
swift build -c "$CONFIG" --product simple-talk
BIN=$(swift build -c "$CONFIG" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/worker"
cp "$BIN/SimpleTalk" "$APP/Contents/MacOS/"
cp "$BIN/simple-talk" "$APP/Contents/Helpers/"
# Подсказки помощнику должны попасть в release: swift test идет в отладке и этого не видит.
for B in "$BIN/SimpleTalk" "$BIN/simple-talk"; do
    LC_ALL=C grep -aqF "## Коротко" "$B" || { echo "нет подсказок помощнику в $B" >&2; exit 1; }
done
# Без таблицы имён разбирать машинный код заметно дольше.
xcrun strip "$APP/Contents/MacOS/SimpleTalk" "$APP/Contents/Helpers/simple-talk"
# Модели в движке: ONNX Runtime внутри приложения; путь к папке сборки из программ убираем.
ORT=$(cat vendor/onnxruntime/VERSION | sed 's/^onnxruntime-osx-arm64-//')
mkdir -p "$APP/Contents/Frameworks"
cp "vendor/onnxruntime/lib/libonnxruntime.$ORT.dylib" "$APP/Contents/Frameworks/"
for B in "$APP/Contents/MacOS/SimpleTalk" "$APP/Contents/Helpers/simple-talk"; do
    install_name_tool -delete_rpath "$PWD/vendor/onnxruntime/lib" "$B"
    install_name_tool -add_rpath @executable_path/../Frameworks "$B"
done
cp worker/talk.py "$APP/Contents/Resources/worker/"
cp worker/pyproject.toml worker/uv.lock "$APP/Contents/Resources/worker/"
# Запасной набор зависимостей с PyPI: если свой сервер не ответит.
mkdir -p "$APP/Contents/Resources/worker/pypi"
cp worker/pypi/pyproject.toml worker/pypi/uv.lock "$APP/Contents/Resources/worker/pypi/"
cp packaging/Info.plist "$APP/Contents/"
if [ -n "${UPDATE_MANIFEST:-}" ]; then
    plutil -insert SimpleTalkUpdateManifest -string "$UPDATE_MANIFEST" "$APP/Contents/Info.plist"
    plutil -insert NSAppTransportSecurity -json '{"NSAllowsLocalNetworking": true}' "$APP/Contents/Info.plist"
fi
cp packaging/AppIcon.icns "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
# Лицензии программ, которые приложение докачивает при первом запуске (их собирает scripts/build-tools.sh).
TOOLS_LICENSES=${TOOLS_DIR:-build/tools}/licenses
[ -d "$TOOLS_LICENSES" ] && cp -R "$TOOLS_LICENSES" "$APP/Contents/Resources/licenses"
# И того, что вошло в само приложение: ONNX Runtime, разбор команд у simple-talk.
mkdir -p "$APP/Contents/Resources/licenses"
cp vendor/onnxruntime/LICENSE "$APP/Contents/Resources/licenses/onnxruntime-LICENSE.txt"
cp vendor/onnxruntime/ThirdPartyNotices.txt "$APP/Contents/Resources/licenses/onnxruntime-ThirdPartyNotices.txt"
cp .build/checkouts/swift-argument-parser/LICENSE.txt "$APP/Contents/Resources/licenses/swift-argument-parser-LICENSE.txt"
# Цвет акцента (чернила) - через каталог ресурсов: им macOS красит выделение и контролы приложения.
# Нужен рабочий actool из Xcode; без него приложение просто возьмёт системный акцент.
if ! xcrun actool packaging/Assets.xcassets --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 15.0 --output-partial-info-plist build/assets-info.plist >/dev/null 2>&1; then
    echo "внимание: actool не сработал, цвет акцента не вшит (поможет: sudo xcodebuild -runFirstLaunch)" >&2
fi
mkdir -p "$APP/Contents/Resources/Fonts"
cp packaging/Fonts/*.ttf packaging/Fonts/OFL.txt "$APP/Contents/Resources/Fonts/"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$(sh scripts/build-number.sh)" "$APP/Contents/Info.plist"

if [ -n "${SIGN:-}" ]; then
    # Для нотаризации нужен hardened runtime, а с ним микрофон - только по entitlement.
    codesign --force --options runtime --timestamp --sign "$SIGN" "$APP/Contents/Frameworks/"*.dylib
    codesign --force --options runtime --timestamp --sign "$SIGN" "$APP/Contents/Helpers/simple-talk"
    codesign --force --options runtime --timestamp --entitlements packaging/SimpleTalk.entitlements --sign "$SIGN" "$APP"
else
    # С постоянным сертификатом macOS считает все сборки одним приложением и не забывает разрешения
    # на запись экрана и микрофон; ad-hoc подпись меняется с каждой сборкой.
    LOCAL=$(security find-identity -p codesigning 2>/dev/null | awk -F'"' '/Simple Talk Local/ {print $2; exit}')
    ID=${LOCAL:+Simple Talk Local}
    codesign --force --sign "${ID:--}" "$APP/Contents/Frameworks/"*.dylib
    codesign --force --sign "${ID:--}" "$APP/Contents/Helpers/simple-talk"
    codesign --force --sign "${ID:--}" "$APP"
fi
codesign --verify --strict "$APP"
echo "$APP $VERSION"
