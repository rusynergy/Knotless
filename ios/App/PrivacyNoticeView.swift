import SwiftUI

struct PrivacyNoticeView: View {
    var onContinue: (() -> Void)? = nil

    var body: some View {
        List {
            Section("Данные на устройстве") {
                Text("Ссылки VLESS и подписок, профили маршрутизации и настройки VPN сохраняются в связке ключей iPhone. Счётчики трафика и журнал текущего сеанса отображаются локально.")
            }
            Section("Сетевые запросы") {
                Text("Трафик VPN обрабатывает сервер, который вы добавили. DNS-запросы получает выбранный DNS-провайдер. Подписки и правила загружаются с указанных вами адресов, а проверка HTTPS выполняет запрос к тестовому сайту.")
                Text("Если вы включите отправку идентификатора для конкретной подписки, её сервер получит постоянный случайный идентификатор установки в хешированном виде. Настройку можно отключить в карточке подписки.")
            }
            Section("Разработчик") {
                Text("В клиенте нет аналитики, рекламы или регистрации. Разработчик не получает журналы VPN и не продаёт данные пользователей. Для удаления сохранённых серверов и подписок используйте их настройки.")
                if let policy = URL(string: "https://rusynergy.github.io/knotless-ios/privacy.html") {
                    Link("Политика конфиденциальности", destination: policy)
                }
            }
        }
        .navigationTitle("Конфиденциальность")
        .safeAreaInset(edge: .bottom) {
            if let onContinue {
                Button("Продолжить", action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.bar)
            }
        }
    }
}
