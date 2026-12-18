# Simple Talk

Расшифровка записей разговоров на своём Маке: звонки, созвоны, диктофон.
Текст по репликам с таймкодами, кто говорит, выжимка, запись созвона прямо с компьютера. Файлы никуда не уходят.

- Окно: перетащил файл - получил текст с плеером; клик по реплике - звук с этого места, переименование голосов, правка,
  выгрузка в md, txt, srt, vtt, json, docx.
- Строка меню: запись созвона (Телемост, Zoom, Telegram, браузер) двумя дорожками - микрофон и собеседник,
  пауза, отметки, `⌃⌥⌘R` из любого приложения. После остановки запись сразу уходит на расшифровку.
- Записи приходят сами: из папок с синхронизацией, с телефона (Simple Record) по Wi-Fi или по кабелю (adb).
- Выгрузки Telegram: экспорт чата в Telegram Desktop (JSON) замечается сам, новый чат сначала спрашивает.
  Голосовые и кружки расшифровываются и встают к людям, переписка целиком ложится текстом (`chat.md` в выгрузке
  и один файл на чат в выбранной папке), чтобы её мог прочитать агент.
- Созвон замечается сам: Телемост, Zoom или браузер взяли микрофон - приложение предлагает записать и само
  останавливает запись, когда созвон кончился.
- Голоса узнаются: назвали голос в одной записи - в следующих приложение предлагает это имя, а подписывает
  голос человек (через разные каналы, телефон и онлайн-созвон, отпечатки путают людей).
- Помощник (Apple Silicon, Qwen3 локально): вопросы по всем разговорам со ссылками на места в записях,
  выжимка каждого разговора, сводка перед звонком и за неделю.
- Задачи: свои, лентой по срокам. Срок берётся из строки ("позвонить Борису
  в пятницу"), `⌘N` - новая задача. Задача открывается заметкой: текст, пункты, человек, тема, голос с телефона,
  напоминание в срок. Заметки о человеке видны на его странице и в окне звонка с ним, всё общее с телефоном.
- Терминал: команда `simple-talk` делает всё то же через приложение, а расшифровку файла - и без него.

Нужна macOS 15+. Голоса, Whisper и выжимка - только на Apple Silicon. Есть сборки для Windows и Linux, они ниже.
Код открыт по лицензии Apache-2.0.

## Сборка

Нужен Xcode (`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`).

```sh
git clone https://github.com/TimurTurdyev/simple-talk && cd simple-talk
scripts/build-app.sh           # build/SimpleTalk.app, подпись для себя
open build/SimpleTalk.app      # при первом запуске - кнопка установки окружения моделей
swift test
```

Скрипт сам скачает ONNX Runtime с GitHub (`scripts/onnxruntime.sh`). Для раздачи другим:
`SIGN="Developer ID Application: ..." scripts/build-app.sh`, затем нотаризация.

## Что качается и откуда

Программа ставит все сама по кнопке на первом экране. Сначала она идет к первоисточнику, а если он не ответил -
к зеркалу автора `simple-talk.ru/dl/simple-talk/models/`. Вход не нужен. Размер и сумма каждого файла сверяются
со списком в `Sources/TalkEngine/Models.swift`.

- Веса моделей: Hugging Face, GigaAM - с сервера Сбера. Выгрузки в ONNX (`tools/export`), файл голосов 3D-Speaker
  и сервер GGUF для Windows есть только на зеркале.
- `ffmpeg`, `ffprobe` и `uv`: берутся из системы, если есть (`brew install ffmpeg uv`). Если нет - с зеркала,
  они собраны `scripts/build-tools.sh`.
- Python ставит `uv` с GitHub (python-build-standalone), запасной путь - зеркало. Пакеты - по `worker/uv.lock`
  с PyPI, на Windows torch - с download.pytorch.org. Только `gigaam` и `antlr4-python3-runtime` - с зеркала:
  на PyPI нет готовых колес.
- Помощник (Qwen3 или Gemma 4) и Whisper - веса с Hugging Face.

## Что уходит в сеть

Записи, текст и голоса не уходят никуда. В сеть программа ходит только так:

- скачать модели и программы из списка выше - по кнопке;
- проверить новую версию - пунктом меню или раз в день, если это включено в настройках. Запрашивается один
  файл `simple-talk.ru/dl/simple-talk/latest.json`, в запросе только номер версии. Обновление ставится, только
  если архив подписан ключом выпуска Simple Talk (Ed25519, открытые ключи в `Sources/TalkCore/UpdateSignature.swift`);
- принять запись с телефона - только в своей сети Wi-Fi или по кабелю.

## Терминал

Команда лежит в `SimpleTalk.app/Contents/Helpers/simple-talk`; меню "Simple Talk -> Установить команду simple-talk"
кладёт ссылку в `~/.local/bin`.

```sh
simple-talk запись.mp3                 # запись.md рядом; через приложение, если оно запущено
simple-talk --format srt папка/        # все записи папки
simple-talk list --search "счёт"
simple-talk show <id> --format docx -o итог.docx
simple-talk rename <id> "голос 1" Глеб
simple-talk rec start --app Телемост   # запись созвона; приложение поднимется само
simple-talk rec mark "договорились о сроках"
simple-talk rec stop
simple-talk ask "что я обещал Глебу?"   # ответ со ссылками на места в записях
simple-talk watch                      # события: ход расшифровки, уровни записи
```

API - HTTP + JSON на Unix-сокете `~/Library/Application Support/simple-talk/talk.sock`. Маршруты - в
`Sources/TalkAPI/API.swift`, типы - в `Sources/TalkAPI/Protocol.swift`.

```sh
curl --unix-socket ~/Library/Application\ Support/simple-talk/talk.sock http://localhost/records
```

Ссылки для Shortcuts и Raycast: `simple-talk://rec/toggle`, `rec/start?app=...`, `rec/stop`, `rec/mark?note=...`,
`open?id=...`.

## Устройство

```
Sources/
  TalkCore/       чистая логика: имена Simple Record, голосование моделей (ROVER), эхо, реплики, форматы, docx
  TalkModels/     модели через ONNX Runtime: Silero VAD -> GigaAM, голоса Nemotron, отпечатки ERes2Net, векторы e5
  TalkEngine/     запуск программ, расшифровка, хранилище (JSON + каталог SQLite), очередь, события, Python-воркер
  TalkRecorder/   запись созвона (Мак - ScreenCaptureKit, Windows - WASAPI), склейка дорожек, восстановление
  CWasapi/        микрофон и петля звука системы на Windows
  TalkAPI/        HTTP на Unix-сокете: сервер, клиент, протокол
  SimpleTalk/     приложение SwiftUI
  simple-talk/    команда для терминала
  talk-models/    сверка моделей движка с воркером на одних записях
  talk-win/       движок для Windows и Linux, API на 127.0.0.1
qt/               окно Windows и Linux на Qt Quick
web/              веб-интерфейс движка
worker/           Python: помощник mlx-lm и Whisper; прежнее распознавание - запасной путь
tools/export/     выгрузка моделей в ONNX (GigaAM, разбивка по голосам, e5)
tools/abtest/     сравнение версий на одних наборах
tools/bench/      замер моделей на наборе с эталоном
```

Сборке нужен ONNX Runtime: `scripts/onnxruntime.sh` (Мак, Linux) или `scripts/onnxruntime.ps1` (Windows) кладёт
библиотеку в `vendor/onnxruntime` и заголовки в `Sources/COnnxRuntime/include`.

Windows: `scripts/build-win.ps1 -Qt <папка Qt>\msvc2022_64`, нужны Qt 6.8+, cmake и ninja. Получится
`build\SimpleTalk`: окно `SimpleTalk.exe` и библиотеки Qt, движок в `engine\`. Qt по LGPLv3, лицензии лежат
в `packaging/licenses`. С `-Iscc <ISCC.exe>` (Inno Setup 6) рядом ложится установщик `SimpleTalk-<версия>-setup.exe`
(`packaging/windows/simple-talk.iss`): в профиль пользователя без прав администратора, ярлыки, удаление через
"Приложения", "Открыть с помощью" для звука.

Linux: `QT_DIR=<папка Qt>/gcc_64 scripts/build-linux.sh`, нужны Swift, Qt 6.8+, cmake, ninja, g++ и patchelf.
Получится `build/simple-talk`: окно `bin/simple-talk` с Qt рядом, движок в `bin/engine` (Swift вшит), `install.sh`
добавляет программу в меню. ffmpeg - из системы (`apt install ffmpeg`). Записи созвона на Linux пока нет.

Данные: `~/Library/Application Support/simple-talk` (записи JSON, окружение моделей, записи созвонов, входящие
с телефона, индекс поиска, отпечатки голосов, сокет).
Веса основных моделей - в `models/` той же папки (приложение качает их само и сверяет суммы), остальные -
в `~/.cache/huggingface`.

Модели и лицензии: GigaAM (MIT), Nemotron-3-Diarization (OpenMDW-1.1), 3D-Speaker ERes2Net в сборке sherpa-onnx
(Apache-2.0), multilingual-e5-small (MIT), Qwen3 (Apache-2.0), Gemma 4 (условия Google на странице модели), Whisper (MIT),
Silero VAD (MIT). Остальные чужие
части - в `NOTICE`.

## Ошибки и правки

Об ошибке пишите в Issues на GitHub: что делали, что ждали, что вышло, версия и система. Записи не прикладывайте,
если в них есть чужие голоса.

Правки принимаются через pull request. Перед ним - `swift test`. Если правка меняет модели или нарезку,
приложите замер на одних и тех же записях (`tools/abtest`). Крупное лучше сначала обсудить в Issue.

## Имя и сборки

Код можно брать, менять и раздавать по Apache-2.0. Имя "Simple Talk", значок и официальные сборки с сайта
simple-talk.ru остаются за автором. Свою сборку другим раздавайте под другим именем.

Своя сборка проверяет обновления там же, где официальная, и предложит поставить новую официальную версию,
когда она выйдет: ключи выпуска открытые, подпись у официальной версии сойдется. Если раздаете свою сборку,
смените идентификатор приложения (`packaging/Info.plist`) или ключи в `Sources/TalkCore/UpdateSignature.swift`,
иначе официальное обновление заменит ее у ваших пользователей.

## История

Simple Talk долго был закрытой программой: я делал его для себя, проверял на своих записях, им пользовались
знакомые. В итоге я решил открыть его сообществу - бесплатно, под Apache-2.0.

## Лицензия

Apache-2.0, текст в `LICENSE`. Автор - Тимур Турдыев.
