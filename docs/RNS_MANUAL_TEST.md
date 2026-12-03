# Huginn RNS: macOS + Android

Ветка `reticulum`. Flutter использует встроенный Go RNS-core и собственную доставку Huginn поверх Reticulum. Python и отдельный `rnsd` на клиенте не нужны.

## Установка рядом с релизом

| Платформа | ID тестового приложения | Имя |
| --- | --- | --- |
| macOS | `com.huginn.huginnMessenger.rns` | Huginn RNS |
| Android | `com.example.huginn_messenger.rns` | Huginn RNS |

У приложения отдельный контейнер данных. База core называется `huginn-rns.db`; RNS-настройки находятся в Application Support / `rns`. Обновления из основного release-канала отключены. На Mac переносите именно `Huginn RNS.app`, сохраняя это имя.

Локальные артефакты первой TCP-сборки: `build/rns-artifacts/Huginn RNS.app`, `build/rns-artifacts/huginn-rns-macos.zip`, `build/rns-artifacts/huginn-rns-android.apk`. APK подписан тестовым ключом, macOS-приложение — ad-hoc.

## Автоматический выбор узла в интернете

Сборка `1.0.2-rns.3+5` добавляет **Internet (automatic node)** и **AutoInterface + Internet (automatic)**. Выберите режим в Settings → RNS network → Connection; IP и порт вводить не нужно. Нужен прежний `rns://…` адрес вашего Muninn, доступного через публичную RNS-сеть. AutoInterface обнаруживает только соседей в локальном сегменте и не читает интернет-каталоги.

Приложение получает открытый список [directory.rns.recipes](https://directory.rns.recipes/), выбирает до 12 случайных подходящих TCP/Backbone-узлов и измеряет задержку TCP-подключения, выполняя до трёх проверок одновременно. Из трёх самых быстрых доступных кандидатов выбирается первый, через который проходит настоящий запрос к указанному Muninn по RNS. Это лучший подходящий узел среди проверенной выборки; один замер не оценивает долговременную стабильность или пропускную способность. Проверка маршрута ждёт до 60 секунд на кандидата после запуска core. В комбинированном режиме она сначала выполняется без AutoInterface, чтобы локальный путь не подменил проверку интернет-связи.

Успешный выбор сохраняется и повторно используется при следующем запуске. Если сохранённый узел не достигает Muninn, выполняется новый поиск. При неудаче восстанавливаются прежние настройки и соединение. Во время обычной работы TCP переподключается к выбранному узлу; смена узла запускается при подключении из настроек или перезапуске приложения, постоянного фонового перебора нет.

Список кэшируется на 6 часов; при недоступности каталога допускается кэш не старше суток. Повторный предварительный опрос одного endpoint ограничен интервалом 15 минут. Из списка исключаются закрытые/IFAC-сети, локальные и служебные адреса, Tor/I2P/Yggdrasil, отключённые транспорты и известный RMAP, который [не разрешает Go-реализации](https://rmap.world/). Из записей используются только проверенные адрес и порт, чужие конфигурации не запускаются.

**Локальный Muninn из `scripts/run-rns-muninn.sh` по умолчанию не имеет интернет-uplink.** Для теста за пределами LAN подключите и Muninn к доступному публичному TCP-узлу либо используйте Muninn, уже доступный в этой RNS-сети. Транспортная нода из каталога сама по себе не предоставляет сервис Muninn. Проверка вернёт ошибку, если TCP открыт, но RNS-маршрута к вашему серверу нет.

Скрипт поддерживает необязательный uplink, сохраняя прежний адрес и данные Muninn:

```sh
RNS_UPLINK_HOST=<host-or-IP> RNS_UPLINK_PORT=4242 scripts/run-rns-muninn.sh
```

Остановите прежний процесс перед запуском. Для ручного теста 3 декабря 2026 года проверен `95.31.3.184:4242` (SDVS-MSK-RU): временный Go Muninn и Flutter достигли друг друга только через этот транспорт. Доступность публичного узла со временем может измениться. Автоматический подбор работает в Flutter; серверу этим параметром задаётся исходный uplink.

Новые артефакты: `build/rns-artifacts/1.0.2-rns.3+5/huginn-rns-public-macos.zip` и `huginn-rns-public-android.apk`. Они обновляют только предыдущую RNS-сборку с тем же отдельным ID приложения.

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
flutter build macos --release --build-name=1.0.2 --build-number=5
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

Тест запускает локальный Muninn, проверяет RNS-маршрут через новый автоматический connector с тестовым каталогом, подключает Flutter service через FFI, меняет имя, создаёт группу и повторно открывает сохранённую identity. Проверка не заменяет ручной прогон на физическом Android.

Для отдельной проверки через настоящий публичный транспорт задайте `HUGINN_RNS_PUBLIC_HOST=<публичный IP>` и `HUGINN_RNS_PUBLIC_PORT=<порт>`, уберите `HUGINN_RNS_SERVER_AUTO` и выберите первый тест через `--plain-name 'Go RNS FFI connects, renames and reopens the same identity'`. В этом режиме временный сервер и клиент имеют только указанный публичный uplink; проверяются соединение и создание группы. Используйте доступный узел, разрешающий вашу реализацию RNS. Это отдельный тест маршрута; каталог в нём заменён фиксированной записью выбранного узла.
