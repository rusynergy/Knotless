# Knotless для iPhone

Вкладки «Сервера», «Маршрутизация» и «Настройки» используют системные компоненты SwiftUI. Клиент хранит серверы, HTTPS-подписки и правила в Keychain и переносит профиль из первой сборки при обновлении. Расширение Packet Tunnel использует встроенный Xray v26.12.22 и Network Extension. Целевая версия приложения начинается с iOS 16.

- Сервера принимают несколько VLESS-ссылок, QR-коды и подписки в обычном тексте или Base64. Клиент сохраняет прежний список при ошибке обновления подписки. Автообновление работает, пока приложение открыто.
- Маршрутизация поддерживает именованные профили RoutingA, импорт по HTTPS и правила Happ из заголовка `routing`. При применении правил к активному VPN клиент переподключается и при ошибке пробует восстановить прежнее подключение.
- В настройках доступны DNS через TCP или HTTPS, фильтрация IPv6-ответов DNS, фрагментация TCP, оформление и журнал сеанса.
- Замер TCP работает и при включённом VPN через расширение. Проверка задержки HTTPS использует отдельный экземпляр Xray и выбранный сервер. График считает IP-трафик, переданный через Packet Tunnel.

## Сборка

Требуется Go 1.27.3 или новее. Скрипт собирает LibXray из исходников для iPhone и симулятора на Apple Silicon с закреплённой ревизией Xray-core.

Workflow `iOS build` проверяет компиляцию на Mac в GitHub Actions при коммитах в `codex/ios-testflight`. Эту проверку можно запустить без аккаунта Apple. На Mac с Xcode 26, Node.js и XcodeGen эквивалентная команда из корня репозитория выглядит так:

```bash
npm ci
bash ios/prepare-apple.sh
xcodebuild -project ios/Knotless.xcodeproj -scheme Knotless -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Внутренний TestFlight

1. В Apple Developer зарегистрируйте два явных Bundle ID. Предлагаемые ID для первого выпуска — `app.knotless.ios` для приложения и `app.knotless.ios.tunnel` для расширения. Включите Network Extensions в обоих App ID и выпустите для них профили App Store с сертификатом Apple Distribution.
2. Создайте запись Knotless в App Store Connect с Bundle ID приложения. Добавьте учётную запись тестировщика в группу внутреннего тестирования.
3. В GitHub создайте environment `ios-testflight` и настройте его для ветки, из которой будут загружаться сборки. В **Variables** добавьте `APPLE_TEAM_ID`, `KNOTLESS_BUNDLE_ID`, `ASC_KEY_ID` и `ASC_ISSUER_ID`. В **Secrets** добавьте пароль сертификата как `APPLE_CERTIFICATE_PASSWORD` и закодированные Base64 файлы `APPLE_CERTIFICATE_BASE64` (.p12), `APPLE_APP_PROFILE_BASE64`, `APPLE_TUNNEL_PROFILE_BASE64` (.mobileprovision) и `ASC_KEY_BASE64` (.p8).
4. Когда workflow станет доступен для ручного запуска, выберите `testflight`. После обработки сборки в App Store Connect может потребоваться заполнить сведения об экспортном контроле. Затем назначьте сборку внутренней группе и установите Knotless из TestFlight.

На iPhone проверьте реальное подключение и внешний IP для `proxy` и `direct`, блокировку при `block`, срабатывание правил по доменам и IPv6, а также переход между Wi‑Fi и мобильной сетью. Ссылку VLESS вводите прямо в приложение.
