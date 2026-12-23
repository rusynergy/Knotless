import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import VisionKit

struct ImportLinksView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var scanning = false
    @State private var cameraError = false
    let save: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Ссылки VLESS") {
                    TextEditor(text: $input)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 160)
                        .accessibilityLabel("Ссылки VLESS")
                    PasteButton(payloadType: String.self) { values in
                        input += (input.isEmpty ? "" : "\n") + values.joined(separator: "\n")
                    }
                    if DataScannerViewController.isSupported {
                        Button { openScanner() } label: { Label("Сканировать QR-код", systemImage: "qrcode.viewfinder") }
                    }
                }
            }
            .navigationTitle("Импорт VLESS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") { save(input) }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $scanning) {
                NavigationStack {
                    QRScanner { code in
                        input += (input.isEmpty ? "" : "\n") + code
                        scanning = false
                    }
                    .navigationTitle("QR-код")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { scanning = false } } }
                }
            }
            .alert("Камера недоступна", isPresented: $cameraError) {
                Button("OK", role: .cancel) {}
            } message: { Text("Проверьте доступ к камере в настройках iPhone или вставьте ссылку.") }
        }
    }

    private func openScanner() {
        Task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let granted: Bool
            if status == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: .video) }
            else { granted = status == .authorized }
            if granted && DataScannerViewController.isAvailable { scanning = true }
            else { cameraError = true }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let capture: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(capture: capture) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               qualityLevel: .balanced, recognizesMultipleItems: false,
                                               isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let capture: (String) -> Void
        init(capture: @escaping (String) -> Void) { self.capture = capture }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue,
                   payload.lowercased().hasPrefix("vless://") {
                    scanner.stopScanning()
                    capture(payload)
                    return
                }
            }
        }
    }
}

struct ShareServerView: View {
    @Environment(\.dismiss) private var dismiss
    let server: ServerEntry

    var body: some View {
        NavigationStack {
            Form {
                if let qr {
                    Section {
                        Image(decorative: qr, scale: 1)
                            .interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 250).padding(14).background(.white)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR-код ссылки VLESS")
                    }
                }
                Section("Ссылка VLESS") {
                    Text(server.link).font(.footnote.monospaced()).textSelection(.enabled)
                    ShareLink(item: server.link)
                }
            }
            .navigationTitle(server.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }

    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(server.link.utf8)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

struct ServerDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ClientModel
    let server: ServerEntry
    private var delay: Int? { model.delays[server.id] }
    private var httpsDelay: Int? { model.httpsDelays[server.id] }
    private var canTest: Bool { model.canTestTCP }
    private var busy: Bool { model.busy }
    let onSave: (String) -> Void
    let onTest: () -> Void
    let onHTTPS: () -> Void
    let onDelete: () -> Void
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Сервер") {
                    if server.subscriptionID == nil { TextField("Имя", text: $name) }
                    LabeledContent("Адрес", value: server.endpoint)
                    LabeledContent("Транспорт", value: server.transport.uppercased())
                    LabeledContent("Защита", value: server.security.uppercased())
                    if let delay { LabeledContent("TCP", value: "\(delay) мс") }
                    if let httpsDelay { LabeledContent("HTTPS", value: "\(httpsDelay) мс") }
                }
                Section {
                    NavigationLink("QR-код и ссылка") { ShareServerView(server: server) }
                    Button("Проверить TCP", action: onTest).disabled(!canTest || busy)
                    Button("Проверить HTTPS", action: onHTTPS).disabled(busy)
                    if server.subscriptionID == nil { Button("Удалить сервер", role: .destructive, action: onDelete) }
                }
            }
            .navigationTitle(server.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                if server.subscriptionID == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Сохранить") { onSave(name) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear { name = server.name }
        }
    }
}

struct SubscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    @State var value: Subscription
    let save: (Subscription) -> Void
    let remove: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Источник") {
                    TextField("Название", text: $value.name)
                    TextField("HTTPS URL", text: $value.url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("Отправлять идентификатор устройства", isOn: $value.sendHardwareID)
                }
                Section {
                    Toggle("Автообновление", isOn: $value.automatic)
                    if value.automatic { Stepper("Каждые \(value.interval) ч", value: $value.interval, in: 1...168) }
                } footer: { Text("Подписки обновляются, когда Knotless открыт.") }
                if value.attempted != nil {
                    Section { Button("Удалить подписку", role: .destructive, action: remove) }
                }
            }
            .navigationTitle("Подписка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey(value.attempted == nil ? "Добавить" : "Обновить")) { save(value) }
                        .disabled(value.name.trimmingCharacters(in: .whitespaces).isEmpty || value.url.isEmpty)
                }
            }
        }
    }
}

struct ProbeSettings: View {
    @ObservedObject var model: ClientModel
    @State var options: ProbeOptions
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("HTTPS URL", text: $options.address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("Ожидаемый HTTP-код", selection: $options.expected) {
                    ForEach(200...299, id: \.self) { code in Text(String(code)).tag(code) }
                }
            } header: {
                Text("Тестовый адрес")
            } footer: {
                Text("Адрес используется для проверки серверов и системного соединения. Код ответа проверяется только для системного HTTPS. Выбирайте стабильный адрес без личных данных.")
            }
            Section {
                Toggle("Проверять каждые 30 секунд", isOn: $options.monitoring)
                if options.monitoring {
                    Toggle("Восстанавливать VPN при сбое", isOn: $options.recovery)
                }
            } header: {
                Text("Контроль соединения")
            } footer: {
                Text("Работает, пока приложение открыто и VPN подключён. После двух сетевых ошибок подряд клиент может переподключить VPN до трёх раз. Во время переподключения трафик может идти напрямую.")
            }
            Section {
                Text("При TCP-проверке приложение обращается к адресам серверов вне VPN. При остановке завершается текущий замер.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Вернуть стандартные настройки") { options = ProbeOptions(); error = nil }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("Проверка соединения")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Сохранить") {
                if !options.monitoring { options.recovery = false }
                do { try model.saveProbes(options); dismiss() }
                catch { self.error = error.localizedDescription }
            }.disabled(model.busy)
        }
    }
}

struct RouteEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State var route: RouteProfile
    @State private var url = ""
    @State private var downloading = false
    @State private var error: String?
    @State private var count: Int?
    @State private var syntaxError: String?
    @State private var validatedSource: String?
    @State private var confirmReset = false
    let defaults: String
    let validate: (String) async throws -> Int
    let load: (String) async throws -> String
    let save: (RouteProfile) -> Void

    private var readOnly: Bool { route.id.hasPrefix("subscription:") }

    var body: some View {
        NavigationStack {
            Form {
                if !readOnly {
                    TextField("Название профиля", text: $route.name)
                    Section("Импорт RoutingA") {
                        TextField("HTTPS URL", text: $url)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Загрузить правила") {
                            downloading = true
                            Task {
                                defer { downloading = false }
                                do { route.source = try await load(url) }
                                catch { self.error = error.localizedDescription }
                            }
                        }.disabled(url.isEmpty || downloading)
                        if downloading { ProgressView() }
                        if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section("Правила RoutingA") {
                    if readOnly {
                        Text(route.source).font(.body.monospaced()).textSelection(.enabled)
                    } else {
                        TextEditor(text: $route.source)
                            .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .frame(minHeight: 240).accessibilityLabel("Правила RoutingA")
                    }
                    if let syntaxError {
                        Label(syntaxError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    } else if validatedSource == route.source, let count {
                        Label("Синтаксис проверен · правил: \(count)", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    } else {
                        ProgressView("Проверка правил")
                    }
                }
                if !readOnly {
                    Section {
                        DisclosureGroup("Примеры RoutingA") {
                            Text("Срабатывает первое подходящее правило. Задайте действие по умолчанию через default.")
                            Text(verbatim: "default: proxy\ndomain(domain:example.com) -> direct\nnetwork(udp) && port(443) -> block\nip(geoip:private) -> direct")
                                .font(.footnote.monospaced()).textSelection(.enabled)
                        }
                        Button("Сбросить редактор", role: .destructive) { confirmReset = true }
                            .disabled(downloading || route.source == defaults)
                    }
                }
            }
            .task(id: route.source) {
                let input = route.source
                validatedSource = nil
                syntaxError = nil
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    let result = try await validate(input)
                    guard !Task.isCancelled, input == route.source else { return }
                    count = result
                    validatedSource = input
                } catch {
                    guard !Task.isCancelled, input == route.source else { return }
                    syntaxError = error.localizedDescription
                }
            }
            .confirmationDialog("Вернуть стандартные правила?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Сбросить редактор", role: .destructive) {
                    route.source = defaults
                    error = nil
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Изменения профиля вступят в силу после сохранения.") }
            .navigationTitle(readOnly ? Text(route.name) : Text("Профиль RoutingA"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(readOnly ? "Закрыть" : "Отмена") { dismiss() } }
                if !readOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Сохранить") { save(route) }
                            .disabled(validatedSource != route.source || downloading || route.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}

struct DeleteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    var detail = ""
    let remove: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Text(name)
                if !detail.isEmpty { Text(LocalizedStringKey(detail)).foregroundStyle(.secondary) }
                Button("Удалить", role: .destructive, action: remove)
            }
            .navigationTitle("Подтверждение удаления")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
        }.presentationDetents([.medium])
    }
}

struct NetworkOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ClientModel
    @State var dns: DNSOptions
    @State var fragment: FragmentOptions
    private let providers = [
        ("Quad9", "9.9.9.9", "https://dns.quad9.net/dns-query"),
        ("Google", "8.8.8.8", "https://dns.google/dns-query"),
        ("Cloudflare", "1.1.1.1", "https://1.1.1.1/dns-query"),
        ("OpenDNS", "208.67.222.222", "https://doh.opendns.com/dns-query"),
        ("Yandex", "77.88.8.8", "https://common.dot.dns.yandex.net/dns-query")
    ]

    var body: some View {
        Form {
            Section("DNS через VPN") {
                Menu("Выбрать провайдера") {
                    ForEach(providers.indices, id: \.self) { i in
                        Button(providers[i].0) { dns.address = providers[i].1; dns.dohUrl = providers[i].2 }
                    }
                }
                Picker("Протокол", selection: $dns.transport) {
                    Text("TCP").tag("tcp")
                    Text("HTTPS").tag("doh")
                }
                if dns.transport == "tcp" {
                    TextField("IP-адрес DNS", text: $dns.address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    TextField("HTTPS URL DNS", text: $dns.dohUrl)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Toggle("IPv6 в ответах DNS", isOn: $dns.ipv6)
            }
            Section("Фрагментация TCP") {
                Toggle("Включить", isOn: $fragment.enabled)
                if fragment.enabled {
                    Picker("Фрагментировать", selection: $fragment.packets) {
                        Text("TLS ClientHello").tag("tlshello")
                        Text("Первые три записи").tag("1-3")
                    }
                    TextField("Размер, байты", text: $fragment.length).keyboardType(.numbersAndPunctuation)
                    TextField("Задержка, мс", text: $fragment.delay).keyboardType(.numbersAndPunctuation)
                }
            }
        }
        .navigationTitle("Параметры VPN")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить") {
                    Task {
                        await model.saveNetworkOptions(dns: dns, fragment: fragment)
                        if model.error == nil { dismiss() }
                    }
                }.disabled(model.busy)
            }
        }
    }
}
