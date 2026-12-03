# Обновление основного Huginn

`main` объединяет HTTP/WebRTC и встроенный Go RNS. При обновлении существующая установка загружает свою SQLite-конфигурацию, identity, историю и список Muninn без изменения транспорта. RNS включается пользователем через Settings → RNS network. Ветка `reticulum` сохраняет отдельные тестовые ID `.rns`, отдельные данные и независимые prerelease `rns-v*`.

## Контракт выпуска

Проверено по опубликованным APK и macOS PKG [v1.0.9](https://github.com/killbane1232/huginn-messenger-flutter/releases/tag/v1.0.9), build 60. Машиночитаемые значения находятся в `release/compatibility.json`.

| Свойство | Значение основного релиза |
| --- | --- |
| Android applicationId | `com.example.huginn_messenger` |
| Android SHA-256 сертификата | `2fe6ef85d492cceb07f5289e52cc7b5ea961b27ed18022c39e2f581b64d4c6e0` |
| macOS bundle ID | `com.huginn.huginnMessenger` |
| macOS подпись | ad-hoc, без TeamIdentifier и Developer ID |
| macOS путь установки | `/Applications/huginn_messenger.app` |
| База ядра | `huginn.db`, прежний Documents-каталог приложения |
| Данные интерфейса | `frontend.sqlite`, прежний Application Support-каталог |

Android использует прежний постоянный ключ из `AndroidEnv`. Сборка release без ключа завершается ошибкой. Проверка готового APK сверяет ID, сертификат и рост versionCode. Для macOS сохраняются bundle ID и режим ad-hoc; хеш подписи нового бинарника закономерно отличается. PKG не удаляет пользовательские каталоги.

Не удаляйте установленное приложение перед обновлением. Изолированные данные тестового Huginn RNS автоматически в основной Huginn не переносятся.

## Проверки данных

`test/production_upgrade_native_test.dart` создаёт временную базу через нативное ядро опубликованного v1.0.9 и открывает её новым ядром в отдельном процессе. Проверяются ключ и имя пользователя, сообщения, группы, настройки, превью, отметки уведомлений, стикеры, а также отмена первого поиска RNS с восстановлением HTTP-конфигурации и peer ID. Реальные пользовательские каталоги тест не открывает.

Проверка выполняется в Apple CI. Вручную можно передать `HUGINN_UPGRADE_FIXTURE_DIR` (новый временный каталог), `HUGINN_UPGRADE_PHASE=write` и `HUGINN_LIBRARY_PATH` к ядру v1.0.9, затем запустить тот же тест с `HUGINN_UPGRADE_PHASE=read` и новым ядром.

## Сборка для обновления

После слияния в `main` запустите `Build & Release` (`build.yml`) на `main` с пустым `release_tag`. Workflow соберёт подписанный APK, Linux DEB и macOS PKG, проверит совместимость и сохранит артефакты без публикации релиза. AndroidEnv разрешён только для `main`. Номер сборки берётся из возрастающего GitHub run number.

Для публикации используется обычный тег `v<SemVer>`, уже включённый в `main`, и тот же workflow. Нормальный канал обновлений приложения сохранён.
