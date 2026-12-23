import Charts
import NetworkExtension
import SwiftUI

@main
struct KnotlessApp: App {
    @AppStorage("privacyNoticeAcknowledged") private var privacyNoticeAcknowledged = false

    @AppStorage("appLanguage") private var language = "system"

    var body: some Scene {
        WindowGroup {
            Group {
                if privacyNoticeAcknowledged {
                    ClientView()
                } else {
                    NavigationStack {
                        PrivacyNoticeView { privacyNoticeAcknowledged = true }
                    }
                }
            }
            .environment(\.locale, language == "system" ? Locale.current : Locale(identifier: language))
        }
    }
}

struct ClientView: View {
    @StateObject private var model = ClientModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appLanguage") private var language = "system"
    @State private var search = ""
    @AppStorage("serverOrder") private var serverOrder = "original"
    @State private var sheet: ClientSheet?
    @State private var confirmingDataDeletion = false

    private var servers: [ServerEntry] {
        let filtered = model.data.servers.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.endpoint.localizedCaseInsensitiveContains(search)
        }
        if serverOrder == "name" {
            return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        guard serverOrder == "https" || serverOrder == "tcp" else { return filtered }
        let delay = serverOrder == "tcp" ? model.delays : model.httpsDelays
        return filtered.enumerated().sorted {
            let lhs = delay[$0.element.id] ?? Int.max
            let rhs = delay[$1.element.id] ?? Int.max
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map { $0.element }
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let capture = UserDefaults.standard.string(forKey: "captureScreen")
        #endif
        TabView {
            NavigationStack { serverPage }
                .tabItem { Label("Сервера", systemImage: "server.rack") }
            NavigationStack { routingPage }
                .tabItem { Label("Маршрутизация", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            NavigationStack { settingsPage }
                .tabItem { Label("Настройки", systemImage: "gearshape") }
        }
        .preferredColorScheme(model.data.theme == "dark" ? .dark : model.data.theme == "light" ? .light : nil)
        .sheet(item: $sheet, content: sheetContent)
        #if DEBUG && targetEnvironment(simulator)
        .onChange(of: model.ready) { loaded in
            if loaded, capture == "routing", let route = model.data.routes.first { sheet = .route(route) }
        }
        #endif
        .alert("Knotless", isPresented: Binding(
            get: { model.error != nil || model.notice != nil },
            set: { if !$0 { model.error = nil; model.notice = nil } }
        )) {
            if !model.ready { Button("Повторить") { Task { await model.load() } } }
            Button("OK", role: .cancel) {}
        } message: { Text(model.error ?? model.notice ?? "") }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.watchSubscriptions() }
        }
        .task { await model.observeStatus() }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.watchHealth() }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.watchTraffic() }
        }
    }

    private var serverPage: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: model.connected ? "shield.lefthalf.filled" : "shield")
                        .foregroundStyle(model.connected ? Color.green : Color.secondary)
                        .font(.title2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(connectionStatus).font(.headline)
                        if model.connected, let health = model.health {
                            Text(LocalizedStringKey(health)).font(.caption).foregroundStyle(.secondary)
                        }
                        if let server = model.selectedServer {
                            Text(server.name).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.busy { ProgressView() }
                }
                Button(LocalizedStringKey(model.idle ? "Подключить" : "Отключить")) { Task { await model.toggleVPN() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || !model.ready || (model.idle && model.selectedServer == nil))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            if let progress = model.tcpProgress {
                HStack {
                    ProgressView()
                    Text(progress).monospacedDigit()
                    Spacer()
                    Button("Остановить") { model.cancelTCP() }
                }
            }
            if let traffic = model.traffic {
                Section("Трафик VPN") {
                    if let rate = model.rates.last {
                        HStack {
                            Label(formatBytes(Int(rate.down)) + "/с", systemImage: "arrow.down")
                            Spacer()
                            Label(formatBytes(Int(rate.up)) + "/с", systemImage: "arrow.up")
                        }.font(.subheadline.monospacedDigit())
                    }
                    if model.rates.count > 1 {
                        Chart(model.rates, id: \.time) { point in
                            LineMark(x: .value("Время", point.time), y: .value("Байт/с", point.down))
                                .foregroundStyle(by: .value("Направление", "Входящий"))
                            LineMark(x: .value("Время", point.time), y: .value("Байт/с", point.up))
                                .foregroundStyle(by: .value("Направление", "Исходящий"))
                        }.frame(height: 110).chartXAxis(.hidden)
                    }
                    LabeledContent("Получено", value: formatBytes(traffic.downloaded))
                    LabeledContent("Отправлено", value: formatBytes(traffic.uploaded))
                }
            }
            Section("Серверы") {
                if servers.isEmpty {
                    if model.data.servers.isEmpty {
                        Button { sheet = .links } label: { Label("Добавить VLESS-сервер", systemImage: "plus") }
                            .disabled(!model.ready)
                    } else { Text("Серверы не найдены").foregroundStyle(.secondary) }
                }
                ForEach(servers) { server in
                    Button { Task { await model.selectServer(server) } } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(server.name).foregroundStyle(.primary)
                                Text("\(server.endpoint) · \(server.transport.uppercased()) · \(server.security.uppercased())")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing) {
                            if let delay = model.httpsDelays[server.id] {
                                Text("HTTPS \(delay) мс").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if let delay = model.delays[server.id] {
                                Text("TCP \(delay) мс").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            }
                            if model.data.selectedServer == server.id {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Выбран")
                            }
                        }
                    }
                    .disabled(model.busy)
                    .contextMenu { serverActions(server) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { sheet = .server(server) } label: { Label("Действия", systemImage: "ellipsis") }
                    }
                }
            }
            Section("Подписки") {
                ForEach(model.data.subscriptions) { sub in
                    Button {
                        sheet = .subscription(sub)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sub.name).foregroundStyle(.primary)
                            if let error = sub.error {
                                Text(error).font(.caption).foregroundStyle(.secondary)
                            } else if let date = sub.updated {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        Button { Task { await model.updateSubscription(sub) } } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }.disabled(model.busy)
                    }
                }
                Button { sheet = .subscription(Subscription()) } label: { Label("Добавить подписку", systemImage: "plus") }
                    .disabled(!model.ready)
            }
        }
        .navigationTitle("Сервера")
        .searchable(text: $search, prompt: "Имя или адрес сервера")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { sheet = .links } label: { Label("Импорт VLESS", systemImage: "link") }
                    Button { sheet = .subscription(Subscription()) } label: {
                        Label("Подписка", systemImage: "arrow.clockwise")
                    }
                    Button { Task { await model.testHTTPS(servers) } } label: {
                        Label("Проверить HTTPS у серверов", systemImage: "timer")
                    }.disabled(servers.isEmpty || model.busy)
                    Button { Task { await model.testAllTCP(servers) } } label: {
                        Label("Проверить TCP у серверов", systemImage: "stopwatch")
                    }.disabled(servers.isEmpty || !model.canTestTCP || model.busy)
                    Picker("Сортировка", selection: $serverOrder) {
                        Text("В порядке добавления").tag("original")
                        Text("По имени").tag("name")
                        Text("По задержке HTTPS").tag("https")
                        Text("По задержке TCP").tag("tcp")
                    }
                } label: { Label("Добавить или сортировать", systemImage: "plus") }
                .disabled(!model.ready)
            }
        }
    }

    private func formatBytes(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary)
    }

    private var connectionStatus: LocalizedStringKey {
        switch model.status {
        case .connected: return "VPN подключён"
        case .connecting: return "Подключение…"
        case .reasserting: return "Восстановление соединения…"
        case .disconnecting: return "Отключение…"
        default: return "VPN отключён"
        }
    }

    @ViewBuilder private func serverActions(_ server: ServerEntry) -> some View {
        Button { sheet = .share(server) } label: { Label("Поделиться", systemImage: "square.and.arrow.up") }
        Button { Task { await model.testTCP(server) } } label: { Label("Проверить TCP", systemImage: "timer") }
            .disabled(!model.canTestTCP || model.busy)
        Button { Task { await model.testHTTPS([server]) } } label: { Label("Проверить HTTPS", systemImage: "network") }
            .disabled(model.busy)
        if server.subscriptionID == nil {
            Button { sheet = .server(server) } label: { Label("Изменить", systemImage: "pencil") }
            Button(role: .destructive) { sheet = .deleteServer(server) } label: { Label("Удалить", systemImage: "trash") }
        }
    }

    private var routingPage: some View {
        List {
            Section {
                routeRow("По умолчанию", id: nil)
                ForEach(model.data.routes) { route in
                    routeRow(route.name, id: route.id)
                        .contextMenu {
                            Button { sheet = .route(route) } label: { Label("Открыть правила", systemImage: "doc.text") }
                            if !route.id.hasPrefix("subscription:") {
                                Button(role: .destructive) { sheet = .deleteRoute(route) } label: { Label("Удалить", systemImage: "trash") }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { sheet = .route(route) } label: { Label("Правила", systemImage: "doc.text") }
                        }
                }
            } header: {
                Text("Профиль RoutingA")
            } footer: {
                Text("Правила проверяются сверху вниз. Действия: через VPN (proxy), напрямую (direct) или блокировать (block).")
            }
        }
        .navigationTitle("Маршрутизация")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { sheet = .route(RouteProfile(name: "", source: model.defaultRules)) } label: {
                    Label("Добавить профиль", systemImage: "plus")
                }.disabled(!model.ready || model.busy)
            }
        }
    }

    private func routeRow(_ name: String, id: String?) -> some View {
        Button { Task { await model.selectRoute(id) } } label: {
            HStack {
                Group { if id == nil { Text("По умолчанию") } else { Text(name) } }.foregroundStyle(.primary)
                Spacer()
                if model.data.selectedRoute == id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel("Выбран")
                }
            }
        }.disabled(!model.ready || model.busy)
    }

    private var settingsPage: some View {
        Form {
            Section("VPN") {
                NavigationLink("DNS и фрагментация TCP") {
                    NetworkOptionsView(model: model, dns: model.data.dns, fragment: model.data.fragment)
                }.disabled(!model.ready)
                NavigationLink("Проверка соединения") {
                    ProbeSettings(model: model, options: model.probes)
                }.disabled(!model.ready)
                Button("Проверить системный HTTPS") { Task { await model.checkConnection() } }
                    .disabled(!model.connected || model.busy)
                NavigationLink("Журнал сеанса") {
                    List {
                        if model.diagnostics.isEmpty { Text("Событий пока нет").foregroundStyle(.secondary) }
                        ForEach(model.diagnostics.indices, id: \.self) { i in
                            Text(model.diagnostics[i]).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }.navigationTitle("Журнал")
                    .toolbar {
                        Button("Очистить") { model.clearLog() }.disabled(model.diagnostics.isEmpty)
                    }
                }
            }
            Section("Приложение") {
                NavigationLink("Конфиденциальность") { PrivacyNoticeView() }
                Picker("Язык", selection: $language) {
                    Text("Как на iPhone").tag("system")
                    Text(verbatim: "Русский").tag("ru")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "简体中文").tag("zh-Hans")
                }
                Picker("Оформление", selection: Binding(
                    get: { model.data.theme },
                    set: { theme in Task { await model.selectTheme(theme) } }
                )) {
                    Text("Системное").tag("system")
                    Text("Светлое").tag("light")
                    Text("Тёмное").tag("dark")
                }.disabled(!model.ready || model.busy)
                LabeledContent("Ядро Xray", value: HTTPSProbe.coreVersion)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    LabeledContent("Версия", value: version)
                }
            }
            Section {
                Button("Удалить данные приложения", role: .destructive) {
                    confirmingDataDeletion = true
                }.disabled(!model.ready || model.busy)
            }
        }.navigationTitle("Настройки")
            .confirmationDialog("Удалить данные приложения?", isPresented: $confirmingDataDeletion, titleVisibility: .visible) {
                Button("Удалить данные", role: .destructive) {
                    serverOrder = "original"
                    language = "system"
                    Task { await model.clearLocalData() }
                }
            } message: {
                Text("VPN отключится, а серверы, подписки, правила и локальные настройки будут удалены с этого iPhone.")
            }
    }

    @ViewBuilder private func sheetContent(_ item: ClientSheet) -> some View {
        switch item {
        case .links:
            ImportLinksView { input in
                sheet = nil
                Task { await model.importLinks(input) }
            }
        case .server(let server):
            ServerDetailsView(model: model, server: server,
                              onSave: { name in perform { await model.renameServer(server, name: name) } },
                              onTest: { Task { await model.testTCP(server) } },
                              onHTTPS: { Task { await model.testHTTPS([server]) } },
                              onDelete: { sheet = .deleteServer(server) })
        case .share(let server):
            ShareServerView(server: server)
        case .subscription(let sub):
            SubscriptionView(value: sub, save: { value in perform { await model.updateSubscription(value) } },
                             remove: { sheet = .deleteSubscription(sub) })
        case .route(let route):
            RouteEditorView(route: route, defaults: model.defaultRules, validate: model.ruleCount, load: model.routeText,
                            save: { value in perform { await model.saveRoute(value) } })
        case .deleteServer(let server):
            DeleteSheet(name: server.name, remove: { perform { await model.deleteServer(server) } })
        case .deleteRoute(let route):
            DeleteSheet(name: route.name, remove: { perform { await model.deleteRoute(route) } })
        case .deleteSubscription(let sub):
            DeleteSheet(name: sub.name, detail: "Серверы и правила этой подписки будут удалены.",
                        remove: { perform { await model.deleteSubscription(sub) } })
        }
    }

    private func perform(_ operation: @escaping @MainActor () async -> Void) {
        sheet = nil
        Task { await operation() }
    }
}

private enum ClientSheet: Identifiable {
    case links, server(ServerEntry), share(ServerEntry), subscription(Subscription), route(RouteProfile)
    case deleteServer(ServerEntry), deleteRoute(RouteProfile), deleteSubscription(Subscription)

    var id: String {
        switch self {
        case .links: return "links"
        case .server(let server): return "server:" + server.id
        case .share(let server): return "share:" + server.id
        case .subscription(let sub): return "sub:" + sub.id.uuidString
        case .route(let route): return "route:" + route.id
        case .deleteServer(let server): return "delete-server:" + server.id
        case .deleteRoute(let route): return "delete-route:" + route.id
        case .deleteSubscription(let sub): return "delete-sub:" + sub.id.uuidString
        }
    }
}
