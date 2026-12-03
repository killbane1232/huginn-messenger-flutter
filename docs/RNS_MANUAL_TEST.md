# Huginn RNS: macOS + Android

Ветка `reticulum`. Flutter использует встроенный Go RNS-core и собственную доставку Huginn поверх Reticulum. Python и отдельный `rnsd` на клиенте не нужны.

## Установка рядом с релизом

| Платформа | ID тестового приложения | Имя |
| --- | --- | --- |
| macOS | `com.huginn.huginnMessenger.rns` | Huginn RNS |
| Android | `com.example.huginn_messenger.rns` | Huginn RNS |

У приложения отдельный контейнер данных. База core называется `huginn-rns.db`; RNS-настройки находятся в Application Support / `rns`. Обновления из основного release-канала отключены. На Mac переносите именно `Huginn RNS.app`, сохраняя это имя.

Локальные артефакты после сборки: `build/rns-artifacts/Huginn RNS.app`, `build/rns-artifacts/huginn-rns-macos.zip`, `build/rns-artifacts/huginn-rns-android.apk`. APK подписан тестовым ключом, macOS-приложение — ad-hoc.

## Быстрый тест

1. На Mac запустите из Flutter-репозитория:

   ```sh
   scripts/run-rns-muninn.sh
   ```

   Нужен Go из `go.mod` и соседний репозиторий `../muninn` на ветке `reticulum`. Скрипт собирает актуальный Muninn, открывает TCP-порт `4242` и печатает `Muninn native RNS listening on rns://…`. Оставьте терминал открытым. Данные и identity сервера сохраняются в `build/rns-muninn`; повторный запуск сохраняет его адрес. Для другого каталога/порта задайте `RNS_TEST_STATE` / `RNS_TCP_PORT`.

2. Откройте Huginn RNS на Mac и Android. На первом экране укажите:

   | Поле | macOS | Android на том же Wi-Fi |
   | --- | --- | --- |
   | Muninn destination | один и тот же `rns://…` из лога | тот же адрес |
   | TCP node host | `127.0.0.1` | LAN IP Mac, например `192.168.1.10` |
   | TCP node port | `4242` | `4242` |

   В Android Emulator вместо LAN IP используйте `10.0.2.2`. На физическом телефоне `127.0.0.1` указывает на сам телефон. Если firewall Mac спрашивает, разрешите входящее соединение Muninn. Настройки можно изменить в Settings → RNS network.

3. Выберите разные имена, например `alice-rns` и `bob-rns`. Дождитесь подключённого состояния Muninn; первый поиск маршрута и регистрация могут занять около минуты. Найдите второго пользователя, отправьте сообщения в обе стороны, затем небольшой файл. Закройте и снова запустите приложение: имя, identity и история должны сохраниться.

Для проверки доставки после отсутствия получателя выключите один клиент, отправьте сообщение и включите получателя снова, оставив отправителя работающим. Для проверки доставки после выключения отправителя нужен ещё один доступный узел хранения с подходящим peer flag; обычные Flutter-клиенты используют `thin`. RNS-маршрутизация сама по себе не хранит сообщения.

### Адрес RNS и IP

`rns://…` — destination hash, привязанный к криптографической identity и сервису Muninn. Поиск маршрута и защищённые Links выполняет RNS. IP в форме относится только к выбранному TCP-интерфейсу входа в сеть. IP адресата не нужен. Эта тестовая форма настраивает TCP; автоматическое обнаружение через AutoInterface и радиоинтерфейсы в неё пока не добавлены.

## Сборка

Требуются Flutter 3.47.6, Go из `src/huginn-messenger/go.mod`, для macOS — Xcode/CocoaPods, для Android — JDK 17, SDK 36 и NDK 28.2.13676358.

```sh
git submodule update --init --recursive
flutter pub get
flutter analyze
flutter test

# macOS
scripts/build-apple-core.sh macos
flutter build macos --release --build-name=1.0.2 --build-number=3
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

## Проверка FFI с настоящим Go RNS

Соберите Muninn, затем выполните:

```sh
HUGINN_RNS_MUNINN=/absolute/path/to/muninn \
HUGINN_LIBRARY_PATH="$PWD/macos/Frameworks/huginn_messenger.framework/huginn_messenger" \
flutter test test/rns_native_test.dart
```

Тест запускает локальный Muninn, подключает Flutter service через FFI, меняет имя, создаёт группу и повторно открывает сохранённую identity. Проверка не заменяет ручной прогон на физическом Android.
