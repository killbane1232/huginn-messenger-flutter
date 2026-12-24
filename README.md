# Huginn Messenger на Rust

[Скачать Huginn для Android, macOS и Linux](https://github.com/killbane1232/huginn-messenger-flutter/releases/latest)

Исходники клиента находятся в [crates/mobile](crates/mobile). Общие экраны
описаны на Slint, прикладная логика и работа с сетью написаны на Rust.
Ядро подключено как [подмодуль с закреплённой ревизией](src/huginn-messenger).
Android использует Java и JNI для системных вызовов, iOS и macOS — Objective-C.
Для сборки нужны Rust stable, C/C++, CMake и инструменты целевой
платформы. Flutter SDK и Go не требуются.

[Совместимость обновления](docs/RELEASE_COMPATIBILITY.md) · [Снимки и отличия от клиента Flutter](docs/ui-parity.md)

| Вход | Чаты | Избранное |
| --- | --- | --- |
| ![Вход](docs/welcome.png) | ![Список чатов](docs/chats.png) | ![Ответ и вложение](docs/messages.png) |

## Первый запуск

- При первом запуске настройте Reticulum или выберите «Работать без сети». Затем введите логин. В «Избранном» сразу можно сохранять сообщения и файлы, отвечать, редактировать и проверять историю после перезапуска.
- Для изменения подключения нажмите на статус Muninn или откройте «Настройки» → «Соединение» → «Сеть RNS». Введите `rns://` и 32 шестнадцатеричные цифры из журнала своего Muninn. Укажите TCP-узел и его порт или включите поиск по локальной сети. Адрес Muninn и адрес TCP-узла задаются отдельно.
- При выборе публичного узла приложение запрашивает список с `directory.rns.recipes` и кэширует его на шесть часов. Выбор из каталога ручной. Сканирование QR-кода или импорт JSON заполняет поля, затем пользователь подтверждает действие.
- Вставьте ссылку `huginn://peer/…` в поиск чатов или считайте QR-код и нажмите на найденный контакт. Своя ссылка и QR-код находятся в «Настройки» → «Мой профиль» → «Поделиться пиром». Для создания группы нажмите «Новая группа».
- Проведите по списку вбок для смены папки. Удерживайте чат для управления папками, переименования или удаления. В переписке проведите по сообщению влево для ответа. Нажатие на сообщение открывает меню действий. Скрепка позволяет выбрать несколько файлов.
- Для переноса аккаунта настройте оба устройства на один Muninn. На источнике откройте «Настройки» → «Мой профиль» → «Перенос аккаунта» и создайте код. На новом устройстве выберите «Ввести ключ» или отсканируйте QR-код на экране входа. Если профиль уже создан, используйте меню «Перенос аккаунта». Нажмите «Получить и открыть». Код действует две минуты, используется один раз и **даёт доступ к ключам и истории**. Не передавайте его третьим лицам. Получатель создаёт новую базу, прежний профиль можно выбрать в том же меню. Проверен сценарий между двумя клиентами Rust.

## Сборка

Выполните из корня проекта в bash или zsh. На первой сборке нужны доступ
к зависимостям Cargo и загрузка Skia для платформ Apple.

```bash
git submodule update --init --recursive --checkout
source ./env.sh
```

### macOS

На Mac с Xcode соберите универсальный пакет для macOS 13 и новее.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./scripts/macos.sh
```

Пакет в `dist/` обновляет `/Applications/huginn_messenger.app`. Приложение
подписано ad hoc с правами прежней песочницы. Для запуска с временным
профилем без импорта данных используйте отдельную команду.

```bash
HUGINN_DATA_DIR="$(mktemp -d)" cargo run --locked --release --bin huginn-mobile
```

### Android

Укажите `JAVA_HOME` для JDK 17, `ANDROID_HOME` для SDK 36 с Build Tools 36.0.0
и `ANDROID_NDK_HOME` для NDK r30 (`30.0.16248370`). Запустите команды из новой оболочки после
задания переменных. Отладочный APK arm64 ставится отдельно с локальным ключом.
Команда подготовки обновления создаёт неподписанный универсальный APK.
Для установки обновления используйте только [проверенную сборку с подписью](docs/RELEASE_COMPATIBILITY.md).

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
./scripts/android.sh
./scripts/android.sh --prepare-release
python3 scripts/verify-android-linkage.py dist/Huginn-unsigned-universal.apk
```

### iOS

Для iOS 15 и новее используйте Xcode на Apple Silicon.

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./scripts/ios.sh simulator
./scripts/ios.sh device
```

Симулятор использует ad hoc. Для установки на устройство нужен профиль и
сертификат владельца приложения. По умолчанию используется TCP. Автопоиск
через multicast требует разрешения Apple. Доставка через APNs отсутствует.

### Linux

На Ubuntu 24.04 установите библиотеки для сборки.

```bash
sudo apt-get install build-essential cmake pkg-config libfontconfig1-dev libxkbcommon-dev libwayland-dev libx11-dev libdbus-1-dev fonts-dejavu-core
```

Для x86_64 соберите пакет командой
`./scripts/package-linux.sh 1.1.9 x64`. Для сборки на arm64 укажите
`arm64` вторым аргументом. Установочный пакет лежит в `dist/`.

## Тесты

```bash
python3 -m unittest discover -s scripts
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets --no-deps -- -D warnings
cargo test --locked --workspace -- --test-threads=1
```

Тесты Slint отрисовывают интерфейс в памяти и имитируют ввод. Проверки
миграции создают временные базы SQLite. Отдельно можно выполнить
[проверку с библиотекой предыдущего релиза](docs/RELEASE_COMPATIBILITY.md).

Лицензия [GPL-3.0-only](LICENSE).
