# Knotless для iPhone

Первая сборка поддерживает один профиль VLESS с правилами RoutingA. Приложение хранит ссылку и настройки в Keychain. Расширение Packet Tunnel использует встроенный Xray v26.11.9 и системный интерфейс Network Extension. DNS-запросы на порт 53, попавшие в туннель, направляются к Quad9 через выбранный VLESS-сервер. Целевая версия приложения начинается с iOS 16.

## Сборка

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
