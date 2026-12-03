# Huginn RNS: macOS + Android

Ветка `reticulum`. Flutter использует встроенный Go RNS-core и собственную доставку Huginn поверх Reticulum. Python и отдельный `rnsd` на клиенте не нужны.

## Установка рядом с релизом

| Платформа | ID тестового приложения | Имя |
| --- | --- | --- |
| macOS | `com.huginn.huginnMessenger.rns` | Huginn RNS |
| Android | `com.example.huginn_messenger.rns` | Huginn RNS |

У приложения отдельный контейнер данных. База core называется `huginn-rns.db`; RNS-настройки находятся в Application Support / `rns`. Обновления из основного release-канала отключены. На Mac переносите именно `Huginn RNS.app`, сохраняя это имя.

Локальные артефакты первой TCP-сборки: `build/rns-artifacts/Huginn RNS.app`, `build/rns-artifacts/huginn-rns-macos.zip`, `build/rns-artifacts/huginn-rns-android.apk`. APK подписан тестовым ключом, macOS-приложение — ad-hoc.

## Быстрый тест AutoInterface

Сборка `1.0.2-rns.2+4` добавляет три режима: **AutoInterface (local network)**, **TCP node**, **AutoInterface + TCP**. У новой установки выбран AutoInterface. При обновлении существующие TCP-настройки сохраняются; переключите их в Settings → RNS network → Connection.

1. Остановите запущенный тестовый Muninn через Ctrl+C и снова запустите обновлённый скрипт из Flutter-репозитория:

   ```sh
   scripts/run-rns-muninn.sh
   ```

   Скрипт собирает Go Muninn из `../muninn`, включает AutoInterface и TCP на порту `4242` и печатает `Muninn native RNS listening on rns://…`. Данные и identity остаются в `build/rns-muninn`, поэтому адрес сохраняется. Оставьте терминал открытым.

2. Для стенда **Muninn и Flutter на Mac + физический Android на том же Wi-Fi** выберите:

   | Поле | Клиент на том же Mac, где Muninn | Android |
   | --- | --- | --- |
   | Muninn destination | `rns://…` из лога | тот же адрес |
   | Connection | TCP node | AutoInterface (local network) |
   | TCP node host | `127.0.0.1` | не требуется |
   | TCP node port | `4242` | не требуется |

   На одном компьютере AutoInterface в текущем встроенном Go-core использует один набор IPv6 UDP-портов. Не запускайте два AutoInterface-процесса на одном сетевом интерфейсе. Если Muninn работает на **третьем устройстве**, оба клиента могут выбрать AutoInterface.

3. Разрешите локальную сеть, если macOS показывает запрос. Используйте обычную общую Wi-Fi-сеть с IPv6 link-local и multicast; гостевая сеть с изоляцией клиентов может блокировать обнаружение. Для firewall используются UDP `29716`, `29717` (Go reverse discovery), `42671`. Android-приложение удерживает Wi-Fi MulticastLock, пока работает AutoInterface, и освобождает его при остановке core или переходе на TCP.

4. Дождитесь подключённого состояния Muninn — поиск соседей, маршрута и регистрация могут занять около минуты. С разными именами, например `alice-rns` и `bob-rns`, отправьте сообщения в обе стороны и небольшой файл. После перезапуска проверьте имя и историю. Между реальными устройствами AutoInterface требует ручного прогона; успешный запуск интерфейса на одном Mac не доказывает обнаружение Android.

Для Android Emulator используйте TCP и `10.0.2.2`: его виртуальная сеть обычно не находится в общем multicast-сегменте с Wi-Fi Mac. В TCP-режиме физического Android адресом узла остаётся LAN IP Mac.

### Режимы Muninn и связь между сетями

`RNS_INTERFACES=auto,tcp` — значение по умолчанию. Можно запустить `RNS_INTERFACES=auto scripts/run-rns-muninn.sh` или `RNS_INTERFACES=tcp scripts/run-rns-muninn.sh`. Каталог и TCP-порт задаются через `RNS_TEST_STATE` / `RNS_TCP_PORT`.

AutoInterface обнаруживает соседей в локальном сегменте. Для выхода в связанную RNS-сеть выберите **AutoInterface + TCP** и укажите доступный транспортный узел. Muninn тоже должен иметь маршрут в эту сеть. Само переключение интерфейса клиента не подключает локальный Muninn к внешним узлам. Публичный транспорт не предоставляет сервис Muninn автоматически.

Для проверки доставки после отсутствия получателя выключите один клиент, отправьте сообщение и включите получателя снова, оставив отправителя работающим. Для проверки доставки после выключения отправителя нужен ещё один доступный узел хранения с подходящим peer flag; обычные Flutter-клиенты используют `thin`. RNS-маршрутизация сама по себе не хранит сообщения.

### Адрес RNS и IP

`rns://…` — destination hash, привязанный к криптографической identity и сервису Muninn. Поиск маршрута и защищённые Links выполняет RNS. IP в форме относится только к выбранному TCP-интерфейсу входа в сеть. IP адресата не нужен. Форма поддерживает AutoInterface, TCP и оба интерфейса одновременно. Радиоинтерфейсы в эту форму пока не добавлены.

## Сборка

Требуются Flutter 3.47.6, Go из `src/huginn-messenger/go.mod`, для macOS — Xcode/CocoaPods, для Android — JDK 17, SDK 36 и NDK 28.2.13676358.

```sh
git submodule update --init --recursive
flutter pub get
flutter analyze
flutter test

# macOS
scripts/build-apple-core.sh macos
flutter build macos --release --build-name=1.0.2 --build-number=4
mkdir -p build/rns-artifacts
ditto build/macos/Build/Products/Release/huginn_messenger.app 'build/rns-artifacts/Huginn RNS.app'
ditto -c -k --sequesterRsrc --keepParent 'build/rns-artifacts/Huginn RNS.app' build/rns-artifacts/huginn-rns-macos.zip

# Android (macOS или Linux)
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"
scripts/build-core-libraries.sh android
HUGINN_RNS_TEST_BUILD=1 flutter build apk --debug
cp build/app/outputs/flutter-apk/app-debug.apk build/rns-artifacts/huginn-rns-android.apk
```

Скрипты используют закреплённый gitlink core, без `submodule update --remote`. Для клонирования на другом компьютере сначала опубликуйте соответствующий коммит ветки `reticulum` в репозитории core; локальная ветка Flutter не делает его доступным на GitHub автоматически.

## Независимые релизы

`Build & Release` в этой ветке заменён на `RNS Build & Release`. Ручной запуск с `reticulum` создаёт артефакты. Теги `rns-v*`, указывающие на коммиты ветки `reticulum`, создают отдельные prerelease с `latest=false`; слияние в `main` не требуется. Основные теги `v*` этот workflow не публикует. Сначала опубликуйте core, затем Flutter-ветку и тег. Тестовые APK из разных машин/CI могут иметь разные debug-ключи: для обновлений без переустановки понадобится постоянный ключ RNS-релизов.

Новая AutoInterface-сборка сохраняется отдельно: `build/rns-artifacts/1.0.2-rns.2+4/`. Она обновляет прежнюю RNS-версию с сохранением данных; ID приложения остаётся отдельным от основного Huginn.

## Проверка FFI с настоящим Go RNS

Соберите Muninn, затем выполните:

```sh
HUGINN_RNS_MUNINN=/absolute/path/to/muninn \
HUGINN_LIBRARY_PATH="$PWD/macos/Frameworks/huginn_messenger.framework/huginn_messenger" \
flutter test test/rns_native_test.dart
```

Для проверки старта AutoInterface на реальном сетевом интерфейсе добавьте `HUGINN_RNS_SERVER_AUTO=1` к команде.

Тест запускает локальный Muninn, подключает Flutter service через FFI, меняет имя, создаёт группу и повторно открывает сохранённую identity. Проверка не заменяет ручной прогон на физическом Android.
