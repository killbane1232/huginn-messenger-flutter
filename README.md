# Huginn Messenger — Flutter client

`main` поддерживает HTTP/WebRTC и Go RNS с прежними ID и базами данных релиза. [Совместимость обновлений](docs/RELEASE_COMPATIBILITY.md) · [Настройка RNS](docs/RNS_MANUAL_TEST.md). Изолированные тестовые сборки с ID `.rns` остаются в ветке `reticulum`.

Кроссплатформенный Flutter-клиент P2P-мессенджера Huginn. UI написан на Dart,
а криптография, WebRTC, офлайн-доставка и хранилище сообщений реализованы в отдельном
Go-ядре. Клиент собирает его из submodule `src/huginn-messenger`, обновляя
исходники до последнего коммита `main`, и подключает через C ABI/Dart FFI.

Muninn используется для обнаружения endpoints, signaling и хранения метаданных
зашифрованных чанков. Тексты сообщений и содержимое файлов передаются между
Huginn-пирами.

## Возможности

- личные и групповые чаты с кружочком непрочитанных сообщений справа;
- папки чатов с выбором переписок, сортировкой и счётчиками непрочитанных;
- индикатор подключения к Muninn с обновлением при обрыве и восстановлении связи;
- E2E-шифрование и подписи;
- прямая WebRTC-доставка и резервные offline chunks;
- отправка, фоновая загрузка и открытие файлов;
- ответы, пересылка и текстовые стикеры: свои стикеры, создание из сообщения,
  новые папки, настройка их порядка, перемещение и удаление;
- поиск пиров и групп от трёх символов;
- relogin через текстовый ключ или QR-код;
- уведомления Android/Linux/macOS; на Android/macOS — переход в чат по нажатию;
- ручное добавление и удаление серверов Muninn, автоматический выбор, отдельные STUN/TURN-профили и настройка chunk TTL;
- проверка новых версий и загрузка установочных пакетов из GitHub Releases.

Настройки разделены на **My Profile**, **Connection**, **General**,
**Notifications and Sounds**, **Data and Storage**, **Appearance**, **Language**,
**Stickers and Emoji** и **Chat Folders**. На широком экране разделы расположены
слева от содержимого; на телефоне открываются отдельными экранами.
**Appearance** переключает системную, светлую и тёмную темы, акцентный цвет
и разноцветные/одноцветные значки меню. Выбор сохраняется на устройстве.
В **Language** доступны русский и английский; локализация остальных экранов
приложения пока остаётся прежней.

В **Data and Storage → File chunks** можно выбрать конкретные файлы или все
доступные. Ядро разрешает удалять только чанки вложений из собственной истории
отправленных и полученных сообщений, включая групповые чаты. Транзитные чанки
других пользователей не показываются и не могут быть удалены этим API.
Удаление останавливает незавершённые загрузки выбранных файлов и удаляет их
локальные копии чанков из очереди доставки; история и скачанные файлы сохраняются.
**Downloaded files** отдельно удаляет выбранные скачанные копии, сохраняя исходные
файлы отправленных сообщений. Удалённые загрузки не возобновляются автоматически.

Очистка использует новые C ABI `messenger_get_personal_file_storage`,
`messenger_clear_personal_file_chunks`, `messenger_delete_personal_downloads`.
Flutter-клиент и нативное ядро из `src/huginn-messenger` нужно пересобирать вместе.

Сообщения поддерживают оформление в стиле Telegram: `**жирный**`, `__курсив__`,
`~~зачёркнутый~~`, `||спойлер||`, встроенный код в обратных кавычках и блоки
кода в тройных обратных кавычках (с необязательным названием языка).
Код копируется нажатием, спойлер раскрывается по нажатию. Цитаты `>`, заголовки
`#`, списки, веб-ссылки и `[название](https://example.com)` также оформляются.
Светлая и тёмная темы используют согласованные цвета сообщений и вставок.

В **Settings → General → Enter sends message** можно изменить действие Enter.
На Android/iOS по умолчанию Enter переносит строку; при включении настройки
кнопка экранной клавиатуры отправляет сообщение. На десктопе по умолчанию
Enter отправляет сообщение, Shift+Enter переносит строку; при выключении
настройки действия меняются местами. Выбор применяется сразу и сохраняется
на устройстве в `frontend.sqlite` после перезапуска.

Кнопка **Форматирование** в поле ввода применяет стиль к выделению.
Сочетания: Ctrl+B, Ctrl+I, Ctrl+Shift+M, Ctrl+Shift+X, Ctrl+U,
Ctrl+Shift+P соответственно для жирного, курсива, кода, зачёркивания,
подчёркивания и спойлера; на macOS работает также Cmd.
У подчёркивания нет стандартного Markdown-синтаксиса: меню сохраняет его как
поддерживаемое клиентом расширение `<u>текст</u>`. Остальной HTML остаётся текстом.
В превью чатов и ответов маркеры форматирования убираются, а спойлеры скрываются.

При `recipient not found` сообщение сохраняется в SQLite с отметкой
«Не отправлено», а редактор очищается. Клик или нажатие на сообщение открывает
«Удалить» и «Переотправить»; также работают правый клик и долгое нажатие.
Ошибка и ссылки на выбранные вложения сохраняются после перезапуска.
Переотправка обновляет то же сообщение без дубликата; вложения должны оставаться
доступными по исходным путям. Неудачный повтор сохраняет сообщение с ошибкой.

Для контакта с сохранёнными ключами сообщение и зашифрованные вложения сохраняются
в SQLite для фоновой доставки, даже когда получатель офлайн или Muninn недоступен.
Это работает и после перезапуска; активный сетевой endpoint для сохранения в
очередь не требуется. Очередь переживает перезапуск. При других ошибках подготовки
клиент показывает причину и сохраняет текст и непринятые вложения в редакторе;
уже принятые вложения повторно не отправляются.
Исправления очереди должны присутствовать в `main` ядра; библиотека
пересобирается вместе с клиентом.

Действия над неотправленными сообщениями используют новые C ABI
`messenger_retry_message` и `messenger_delete_failed_message`; требуется
пересборка нативной библиотеки вместе с Flutter-клиентом.

## Архитектура

Папки чатов открываются кнопкой папки рядом со списком или через
**Settings → Chat folders**. Можно создать папку, выбрать личные и групповые
чаты, изменить название и состав, перетащить папки для сортировки или удалить
папку без удаления переписки. Правый клик или долгое нажатие на чат →
**Add to folders** добавляет его сразу в несколько папок. Рекомендуемые папки
**Unread chats**, **Personal chats** и **Groups** обновляют состав автоматически.
Счётчики показывают количество непрочитанных чатов, а не отдельных сообщений.

На десктопе и в альбомной ориентации телефона папки расположены вертикально
слева; в портретной ориентации телефона — горизонтально под поиском.
Длинные списки папок прокручиваются. Папки и их порядок сохраняются локально
в `frontend.sqlite`, отдельно для каждой учётной записи и базы ядра, в ключе
`chat_folders` таблицы `frontend_cache`. Изменения отображаются после успешной
записи; ошибка сохранения позволяет повторить действие. Обновление не требует
миграции схемы или изменения Go-ядра.

Стикеры, папки и кэш интерфейса хранятся в отдельной БД фронтенда
`frontend.sqlite` в каталоге Application Support. БД создаётся SQL-миграциями
из `assets/migrations/`, готовый файл БД в приложение не упаковывается.
Начальная коллекция (295 стикеров в 11 папках) находится в
`assets/default_stickers.json`, без списков стикеров в Dart-коде.
При первой инициализации клиент автоматически импортирует существующий `stickers.json`,
сохраняя пользовательские стикеры, порядок, пустые папки и форматирование текста.
Если JSON отсутствует, используется вся начальная коллекция. Если в JSON нет
стандартных папок или части их стикеров, они добавляются при инициализации;
названия папок сопоставляются без учёта регистра. Уже имеющиеся стандартные
стикеры не добавляются повторно, пользовательские экземпляры сохраняются.
После инициализации удалённые стикеры и папки не восстанавливаются.
Старый JSON остаётся резервной копией и повторно не импортируется. Повреждённый
файл вызывает ошибку загрузки без перезаписи коллекции.

В macOS-сборке с sandbox старый файл расположен относительно домашнего каталога:
`Library/Containers/com.huginn.huginnMessenger/Data/Library/Application Support/com.huginn.huginnMessenger/stickers.json`.
Он создавался при первом изменении коллекции и сохранял её целиком, включая
стандартные стикеры. Новая `frontend.sqlite` создаётся в том же каталоге.

Удержание стикера или правый клик открывает перемещение в существующую/новую
папку и удаление. При удалении папки диалог предлагает перенести все её стикеры
в существующую или новую папку либо явно удалить папку вместе со стикерами.
Перенос сохраняет все экземпляры, включая совпадающие стикеры, и выполняется
в одной транзакции с удалением исходной папки. Можно удалить все папки и начать
коллекцию заново. Изменения сохраняются одной транзакцией и отображаются только
после успешной записи; работа с SQLite выполняется вне UI isolate.

Версия схемы хранится в `PRAGMA user_version`. Миграция 001 создаёт таблицы
стикеров, 002 добавляет `frontend_cache`. Уже существующая БД версии 1
обновляется на месте без пересоздания таблиц стикеров и повторного заполнения
стандартным набором. Миграции, импорт и обновление версии выполняются одной
транзакцией: ошибка откатывает их целиком. БД неизвестной более новой версии,
повреждённая или чужая БД не перезаписывается. Для следующих обновлений нужно
добавлять новую миграцию в список `FrontendDatabase` и повышать `schemaVersion`,
не изменяя уже выпущенные миграции.

Кэш интерфейса включает контакты и группы, последние сообщения для превью,
пути скачанных файлов, скрытые и непрочитанные чаты, локально удалённые сообщения
и список уже показанных уведомлений. Он разделён по пути БД core и идентичности
пользователя. При перезапуске восстанавливается из SQLite; online-статус
контактов заново подтверждается ядром. После relogin кэш пересобирается из core.
Запись кэша выполняется вне UI isolate, последовательные изменения объединяются;
ошибка кэша не останавливает доставку, следующее сохранение повторяет снимок.

Новые входящие сообщения отмечают личный или групповой чат маленьким кружочком
справа, без счётчика. Отметка сохраняется после перезапуска и снимается при
открытии чата в активном приложении. Сообщения в фоне сохраняют отметку до
возвращения в этот чат; исходящие сообщения и загрузка истории её не добавляют.
Признак хранится только в кэше фронтенда, отдельно для каждой идентичности.

История сообщений остаётся в core: её использует `huginn-bot-api` через
`GET /api/v1/messages`, синхронизация устройств и повторная отправка.
Очередь доставки, чанки, ключи, статусы скачивания и защита от повторного
восстановления удалённых сообщений также принадлежат ядру. Его схема и C ABI
для bot-api не меняются; frontend-кэш содержит только представление этих данных.

```mermaid
flowchart LR
    UI[Flutter Material UI]
    Service[MessengerService]
    FFI[Dart FFI]
    Go[Huginn Go core]
    DB[(SQLite)]
    FrontendDB[(frontend.sqlite<br/>Стикеры и кэш UI)]
    Muninn[Muninn<br/>REST + WebSocket]
    Peers[Huginn peers<br/>WebRTC]

    UI <--> Service
    Service <--> FFI
    Service <--> FrontendDB
    FFI <--> Go
    Go <--> DB
    Go <--> Muninn
    Go <--> Peers
```

Подробности:

- [архитектура Flutter-приложения](docs/flutter-application.md);
- [архитектура Go-ядра](https://github.com/killbane1232/huginn-messenger/blob/main/docs/architecture.md);
- [README Go-ядра](https://github.com/killbane1232/huginn-messenger).

## Поддерживаемые сборки

| Платформа | Состояние |
|---|---|
| Android | Библиотеки четырёх ABI собираются из submodule через `build.sh` |
| Linux | Библиотека собирается из submodule и упаковывается через CMake |
| macOS | Apple Silicon и Intel; Go framework и release runner через `scripts/build-apple.sh macos` |
| iOS | Устройство arm64 и симулятор arm64/x86_64; статическое Go XCFramework через `scripts/build-apple.sh ios` |
| Windows | Flutter runner есть, но native DLL не входит в `build.sh` |

## Подготовка

```bash
/usr/local/flutter/bin/flutter pub get
```

`build.sh` и GitHub Actions вызывают `scripts/build-core-libraries.sh`, который
обновляет submodule командой `git submodule update --init --recursive --remote
--checkout -- src/huginn-messenger` и компилирует shared libraries. В
`.gitmodules` задано `branch = main`. Git всё равно хранит SHA подмодуля, но
перед каждой сборкой скрипт получает последний `main`; использованный SHA
выводится в лог. При ошибке обновления или незакоммиченных изменениях ядра
сборка останавливается. Для обновления нужен доступ к Git remote.

Сборочный скрипт запускается на Linux. Нужны Git, Go, C-компилятор, Flutter,
Android SDK/NDK для Android и Linux desktop dependencies для Linux.
Путь к NDK можно задать через `ANDROID_NDK_HOME` или `ANDROID_NDK_ROOT`;
иначе выбирается последняя установленная версия из `$ANDROID_HOME/ndk`
(`ANDROID_SDK_ROOT` или `~/Android/Sdk` используются как запасные пути).
CI устанавливает NDK `28.2.13676358`.

Отдельная сборка библиотек перед прямым вызовом `flutter build`:

```bash
scripts/build-core-libraries.sh linux    # только Linux
scripts/build-core-libraries.sh android  # только Android, четыре ABI
scripts/build-core-libraries.sh          # Linux и Android
```

## Проверка

```bash
/usr/local/flutter/bin/flutter analyze
/usr/local/flutter/bin/flutter test
```

Нативный тест ошибок отправки, сохранения очереди и настройки Muninn запускается
с пересобранной Linux-библиотекой:

```bash
scripts/build-core-libraries.sh linux
HUGINN_NATIVE_TESTS=1 LD_LIBRARY_PATH="$PWD/native/linux/amd64" \
  /usr/local/flutter/bin/flutter test
```

На Linux ARM64 используйте `native/linux/arm64`. Проверка обновления submodule
и сборочного скрипта без доступа к сети: `python3 scripts/test_build_core.py`.

## Сборка macOS и iOS

Нужны macOS, полный Xcode с macOS/iOS SDK, Flutter (Dart >= 3.12.2), Go и
CocoaPods. Одних Xcode Command Line Tools недостаточно для Flutter runner.
Минимальные версии приложения: macOS 13 и iOS 15. CocoaPods используется для
плагинов и локального Go-ядра; Swift Package Manager отключён в `pubspec.yaml`.

После установки и первого запуска Xcode:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -runFirstLaunch
brew install cocoapods
flutter doctor -v
scripts/build-apple.sh         # анализ, тесты, macOS release, iOS release и simulator
scripts/build-apple.sh macos   # только macOS
scripts/build-apple.sh ios     # только iOS
```

На macOS `./build.sh` вызывает ту же Apple-сборку. В GitHub Actions workflow
`Tests` добавлена отдельная macOS job для обеих платформ; его можно запустить
вручную. Job сохраняет ZIP-архивы macOS, iOS без подписи и iOS simulator.

Если Flutter или Go отсутствуют в PATH, задайте `FLUTTER_BIN` и `GO_BIN`
полными путями к исполняемым файлам. Скрипты запускаются из любого каталога.

Результаты:

- macOS: `build/macos/Build/Products/Release/huginn_messenger.app`;
- iOS release без подписи: `build/ios/iphoneos/Runner.app`;
- iOS simulator debug: `build/ios/iphonesimulator/Runner.app`.

Сборка iOS без подписи проверяет компиляцию для устройства. Для установки на
iPhone или создания IPA выберите свою Team в `ios/Runner.xcworkspace` и
настройте подпись; после этого можно выполнить `flutter build ipa --release`.

Отдельная сборка ядра перед прямым вызовом `flutter build`:

```bash
scripts/build-apple-core.sh macos
scripts/build-apple-core.sh ios
```

macOS получает универсальный динамический `huginn_messenger.framework`;
iOS — `HuginnCore.xcframework` со статическими архивами для устройства и
симулятора. CocoaPods упаковывает ядро в runner; iOS сохраняет экспортированные
`messenger_*` символы для `DynamicLibrary.process()` даже в release.
Собранные `ios/Frameworks/` и `macos/Frameworks/` игнорируются Git.
Фактический SHA ядра записывается в `native/apple/core-revision.txt`.

Нативная проверка на macOS использует собранный framework:

```bash
HUGINN_NATIVE_TESTS=1 \
HUGINN_LIBRARY_PATH="$PWD/macos/Frameworks/huginn_messenger.framework/huginn_messenger" \
  flutter test
```

Проверка нативного запуска macOS (значок строки меню, иконка Dock и повторное
открытие окна) выполняется без загрузки пользовательской базы и сетевых
соединений:

```bash
flutter build macos --debug --target test/native_ui_host.dart
xcodebuild test -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -parallel-testing-enabled NO FLUTTER_TARGET="$PWD/test/native_ui_host.dart"
flutter build macos --debug   # вернуть обычное приложение вместо тестового host
```

Иконки macOS генерируются командой `swift scripts/generate-macos-icons.swift`
из `macos/AppIcon-source.png`. Скрипт выравнивает видимый контур до квадрата
824 × 824 на холсте 1024 × 1024, задаёт одинаковые скругления и прозрачные поля,
затем создаёт все размеры AppIcon. После обновления иконок пересоберите приложение.

## Release-сборка Android и Linux

```bash
./build.sh
```

Скрипт:

1. обновляет Go-submodule до последнего `main` и собирает Linux и Android libraries;
2. размещает Android libraries в `android/app/src/main/jniLibs`;
3. собирает release APK;
4. упаковывает Linux library в release bundle.

Результаты:

- `build/app/outputs/flutter-apk/app-release.apk`;
- `build/linux/x64/release/bundle/`.

Собранные `.so`, Flutter `build/`, `.dart_tool/`, `.gradle/` и platform
`ephemeral/` не должны редактироваться вручную или попадать в коммиты.

## Структура проекта

```text
lib/main.dart                         Material UI and navigation
lib/src/models/                       Dart models
lib/src/services/messenger_service.dart
lib/src/services/event_poller.dart
lib/src/services/notification_service.dart
lib/src/services/platform_service.dart
lib/src/ffi/messenger_bridge.dart     manual Dart FFI wrapper
src/huginn-messenger/                 Go core submodule (main)
scripts/build-core-libraries.sh       submodule update and native build
native/linux/                         compiled Linux library (ignored)
android/                              Android runner and Kotlin channels
linux/                                Linux runner and CMake library packaging
test/                                 Flutter tests
docs/                                 Flutter documentation
```

## Обновления из GitHub

В **Settings → App updates** отображается установленная версия. Кнопка
**Check for updates** проверяет последний стабильный релиз в
`killbane1232/huginn-messenger-flutter`; **Install update** скачивает пакет,
проверяет размер и SHA-256 из GitHub API и открывает системный установщик.
Завершите установку в его окне и перезапустите Huginn. Если пакета для текущей
платформы нет, кнопка установки недоступна. Сетевые ошибки можно повторить;
незавершённые или повреждённые загрузки не передаются установщику.

- Android: APK. При первом обновлении разрешите Huginn устанавливать приложения
  и повторно нажмите **Install update**; проверенный файл используется повторно.
  Обновление должно иметь ту же Android-подпись, что установленное приложение.
- macOS: универсальный PKG для Apple Silicon и Intel, установка в `/Applications`.
  Если macOS блокирует скачанный пакет, нажмите **Allow installation…**:
  откроются системные настройки **Privacy & Security**. В разделе Security
  выберите **Open Anyway** для указанного PKG и подтвердите действие в macOS.
  Если установщик не открылся, вернитесь в Huginn и нажмите **Install update**
  повторно; проверенный пакет не скачивается заново. Кнопка появляется после
  загрузки и проверки пакета и сама не выдаёт разрешение на установку.
  Текущий workflow не настраивает Developer ID Installer и notarization; пакет
  без них может потребовать разрешения macOS. Подпись и notarization нужны для
  распространения без предупреждений Gatekeeper.
- Linux: DEB для x64, собранный на Ubuntu 24.04; нужен графический обработчик
  DEB через `xdg-open`. При его отсутствии ошибка содержит путь к скачанному
  пакету для ручной установки. Старые распакованные копии приложения остаются
  на месте; запускайте установленную версию. Путь к базе Linux по-прежнему
  зависит от рабочей директории, поэтому сохраняйте её при переходе с bundle.
- iOS и Windows: установка GitHub-пакетов не поддерживается.

Workflow **Build & Release** на тегах `v<SemVer>` запускает release-сборку
из защищённой ветки `main`, разрешённой средой `AndroidEnv`. Перед использованием
ключа подписи workflow проверяет, что тег указывает на коммит, уже влитый в
`main`, и собирает именно этот коммит. После успешной сборки трёх пакетов
публикуется GitHub Release. Flutter закреплён на версии `3.47.6` для
совместимости с Android Gradle wrapper.

Для повторного выпуска существующего тега запустите workflow вручную из `main`
и укажите `release_tag`, например `v1.0.1`. Ручной запуск с пустым полем
сохраняет только артефакты Actions. Теги с prerelease-суффиксом публикуются как prerelease и
не предлагаются клиентом. Имена файлов стабильного релиза:

```text
huginn-messenger-<version>.apk
huginn-messenger-<version>-macos-universal.pkg
huginn-messenger-<version>-linux-x64.deb
```

Версия в APK, Linux-приложении и macOS bundle задаётся из тега. Проверка
сравнивает SemVer без build metadata; для выпуска обновления увеличивайте
версию, например `v1.0.1`. До первой публикации нового release workflow
клиент сообщает об отсутствии релиза или совместимого пакета.

## Конфигурация

Начальный список серверов задаётся массивом `muninn_servers` в
`assets/config.json`, который включается в сборку:

```json
{
  "muninn_servers": [
    "https://muninn-a.example.org",
    "https://muninn-b.example.org"
  ]
}
```

Полный список передаётся ядру до первого подключения. Ядро проверяет кандидатов
и выбирает самый быстрый доступный сервер; повторный выбор выполняется при
разрыве WebSocket. При следующих запусках используются настройки из SQLite.
Старый ключ `muninn` продолжает читаться как адрес выбранного сервера.

В **Settings → Muninn servers** можно вручную добавить или удалить серверы.
**Save** сохраняет список и пересоздаёт подключение при его изменении.
Нужен хотя бы один адрес; поддерживается до 17 уникальных HTTP(S) origins
без пути, учётных данных, query и fragment. Дубликаты нормализуются.
Выбранный сервер отмечен как **Active server**.

У каждого сервера кнопка **Edit server** открывает адрес Muninn и его профиль:
Muninn server URL, STUN URLs и TURN URLs (по одному URI на строку), TURN username
и TURN password. При смене адреса профиль переносится к новому адресу;
некорректные адреса и дубликаты других серверов отклоняются.
Поддерживаются `stun:`, `stuns:`, `turn:` и `turns:`, а для TURN —
`?transport=udp` и `?transport=tcp`. Нажмите **Apply**, затем **Save** в настройках.
Пустые списки отключают STUN/TURN для этого Muninn. Удаление сервера удаляет
и его профиль. Пароль сохраняется без обрезания пробелов.

Профили задаются ключом `muninn_ice` в `assets/config.json` и сохраняются в SQLite:

```json
{
  "muninn_servers": ["https://muninn.example.org"],
  "muninn_ice": {
    "https://muninn.example.org": {
      "stun_urls": ["stun:muninn.example.org:3478"],
      "turn_urls": ["turn:muninn.example.org:3478?transport=udp"],
      "turn_username": "your-user",
      "turn_password": "your-password"
    }
  }
}
```

При выборе Muninn ядро применяет соответствующий профиль к новым WebRTC-соединениям;
уже установленные P2P-соединения сохраняют свой транспорт. Изменение профиля через
**Save** пересоздаёт клиент, поэтому новые параметры применяются сразу.
Профили и учётные данные не передаются в Muninn discovery или регистрацию пиров.

Клиент использует новый C ABI `messenger_create_with_config`: библиотеку ядра
нужно пересобрать вместе с Flutter. Изменения ядра должны быть в `main`
перед запуском сборочных скриптов, обновляющих submodule. Старые C ABI
`messenger_create` и `messenger_create_with_peer_flag` сохранены для совместимости.

Устаревшие глобальные поля TURN удалены; используются профили отдельных Muninn.
Для прежнего публичного Muninn миграция сохраняет соответствующий профиль;
у пользовательских серверов нет неявного общего STUN/TURN. По умолчанию
chunk TTL — `1w`, SQLite — `huginn.db`.

На Android/iOS/macOS база размещается в application documents directory, на остальных desktop
относительный путь разрешается от рабочей директории.

## Разработка FFI

Источником истины C ABI являются экспортированные функции в
[`bridge.go`](https://github.com/killbane1232/huginn-messenger/blob/main/bridge.go)
репозитория ядра. Изменение ABI нужно синхронно провести через:

1. Go exports;
2. C header;
3. `lib/src/ffi/messenger_bridge.dart`;
4. при необходимости generated bindings;
5. обновление `main` ядра, пересборку shared library и целевой Flutter-платформы.

`flutter analyze` не проверяет runtime ABI и сетевое поведение Go-ядра.
