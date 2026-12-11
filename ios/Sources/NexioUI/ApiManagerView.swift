import SwiftUI
import NexioDomain

struct ApiManagerView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var adding = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text(tr("connect_api_keystore_note")).font(.footnote).foregroundStyle(.secondary)
                Live(initial: [AIProvider](), stream: { app.providers.observeProviders() }) { providers in
                    if providers.isEmpty {
                        Card { VStack(alignment: .leading) { Text(tr("connect_api_empty_title")).font(.headline); Text(tr("connect_api_empty_message")).foregroundStyle(.secondary) } }
                    }
                    ForEach(providers) { p in
                        NavigationLink { ProviderDetailView(provider: p) } label: {
                            Card {
                                AdaptiveStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(p.name).font(.headline)
                                        Text(p.type.label).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if p.isDefault { Chip(text: tr("connect_chip_default")) }
                                    if !p.enabled { Chip(text: tr("connect_chip_off"), color: .secondary) }
                                    else if p.lastTestOk == true { Chip(text: tr("connect_connected"), color: Nexio.success) }
                                    else if p.lastTestOk == false { Chip(text: tr("connect_failed"), color: Nexio.danger) }
                                    else { Chip(text: tr("connect_chip_not_tested"), color: .secondary) }
                                }
                            }
                        }.foregroundStyle(.primary)
                    }
                }
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_section_api"))
        .toolbar { Button { adding = true } label: { Label(tr("connect_add_provider"), systemImage: "plus") } }
        .sheet(isPresented: $adding) { AddProviderView() }
    }
}

struct AddProviderView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @State private var type: ProviderType = .anthropic
    @State private var name = ""
    @State private var baseUrl = ""
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            NexioForm {
                Picker(tr("connect_add_provider"), selection: $type) { ForEach(ProviderType.allCases, id: \.self) { Text($0.label).tag($0) } }
                TextField(tr("connect_name_optional"), text: $name)
                TextField(tr("connect_base_address"), text: $baseUrl, prompt: Text(type.defaultBaseUrl)).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(tr("connect_paste_key"), text: $key)
                if let error { Text(error).foregroundStyle(Nexio.danger) }
            }
            .navigationTitle(tr("connect_add_provider"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("connect_add")) { add() } }
            }
        }
    }

    private func add() {
        let base = baseUrl.trimmingCharacters(in: .whitespaces).isEmpty ? type.defaultBaseUrl : baseUrl.trimmingCharacters(in: .whitespaces)
        guard base.hasPrefix("https://") else { error = tr("connect_api_https_required"); return }
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { error = tr("connect_enter_key"); return }
        let provider = AIProvider(type: type, name: name.isEmpty ? type.label : name, baseUrl: base)
        let secret = key.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                var p = provider
                p.isDefault = (try await app.providers.providers()).isEmpty
                p.id = try await app.providers.saveProvider(p)
                try await app.credentials.put(CredentialAlias.provider(p.id), secret)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct ProviderDetailView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State var provider: AIProvider
    @State private var masked: String?
    @State private var newKey = ""
    @State private var testing = false
    @State private var message: String?
    @State private var models: [AIModel] = []
    @State private var confirmRemove = false
    @State private var confirmRemoveKey = false

    var body: some View {
        NexioForm {
            Section(tr("connect_section_api_key")) {
                Text(masked ?? tr("connect_no_key_saved")).font(.system(.body, design: .monospaced))
                SecureField(masked == nil ? tr("connect_paste_key") : tr("connect_replace_key"), text: $newKey)
                Button(tr("connect_save_key")) { saveKey() }.disabled(newKey.isEmpty)
                if masked != nil { Button(t("Remove key", "Удалить ключ", "Kalitni o'chirish"), role: .destructive) { confirmRemoveKey = true } }
            }
            Section {
                Button { test() } label: { testing ? AnyView(ProgressView()) : AnyView(Text(tr("connect_test_connection"))) }.disabled(testing || masked == nil)
                Text(tr("connect_listing_free")).font(.footnote).foregroundStyle(.secondary)
                if let message { Text(message).font(.footnote) }
                Toggle(tr("connect_chip_default"), isOn: Binding(get: { provider.isDefault }, set: { if $0 { makeDefault() } })).disabled(provider.isDefault)
                Toggle(t("Enabled", "Включён", "Yoqilgan"), isOn: Binding(get: { provider.enabled }, set: { provider.enabled = $0; persist() }))
                if !provider.isDefault {
                    // The default provider runs first; the others are tried in this order when it fails.
                    Stepper(t("Fallback order: \(provider.fallbackOrder)", "Порядок резерва: \(provider.fallbackOrder)", "Zaxira tartibi: \(provider.fallbackOrder)"),
                            value: Binding(get: { provider.fallbackOrder }, set: { provider.fallbackOrder = $0; persist() }), in: 0...20)
                    Text(t("Lower numbers are tried first when the default provider fails.", "Меньшие номера пробуются первыми, если основной провайдер не отвечает.", "Asosiy provayder ishlamasa, kichik raqamlilar birinchi sinaladi.")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Text(t("Model names come from the provider's own model list when you test the connection. Prices are entered by you from the provider's official pricing page; none are built in, so a cost without a price is shown as unpriced.",
                       "Названия моделей берутся из списка самого провайдера при проверке соединения. Цены вводите вы со страницы тарифов провайдера; встроенных цен нет, поэтому расход без цены помечается как неоценённый.",
                       "Model nomlari ulanishni tekshirganda provayderning o'z ro'yxatidan olinadi. Narxlarni provayderning rasmiy narxlar sahifasidan o'zingiz kiritasiz; o'rnatilgan narxlar yo'q, narxsiz xarajat 'narxsiz' deb belgilanadi.")).font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                if models.isEmpty {
                    Text(t("No models yet. Save the key, then tap “Test connection”: the model list is loaded from the provider.", "Моделей пока нет. Сохраните ключ и нажмите «Проверить соединение»: список моделей загружается у провайдера.", "Hozircha modellar yo'q. Kalitni saqlang va «Ulanishni tekshirish»ni bosing: model ro'yxati provayderdan olinadi.")).font(.footnote).foregroundStyle(.secondary)
                } else if !models.contains(where: \.selected) {
                    Text(t("No model is turned on. Agents only use models you switch on below.", "Ни одна модель не включена. Агенты используют только включённые ниже модели.", "Hech bir model yoqilmagan. Agentlar faqat quyida yoqilgan modellardan foydalanadi.")).font(.footnote.weight(.semibold)).foregroundStyle(Nexio.warning)
                }
                ForEach($models) { $m in
                    NavigationLink {
                        ModelEditorView(model: m)
                    } label: {
                        HStack {
                            Toggle(isOn: Binding(get: { m.selected }, set: { m.selected = $0; let saved = m; Task { try? await app.providers.saveModel(saved) } })) {
                                VStack(alignment: .leading) {
                                    Text(m.displayName)
                                    Text(CostCalculator.hasPrice(m, .text) || m.pricePerImage != nil ? tr("connect_model_price_set") : tr("connect_model_no_price")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } header: { Text(tr("connect_models")) }
            Section { Button(tr("connect_remove_provider"), role: .destructive) { confirmRemove = true } }
        }
        .navigationTitle(provider.name)
        .confirmationDialog(tr("connect_remove_provider"), isPresented: $confirmRemove) {
            Button(tr("connect_remove_provider"), role: .destructive) { Task { try? await app.providers.removeProvider(provider); dismiss() } }
        }
        .confirmationDialog(t("Remove the saved key?", "Удалить сохранённый ключ?", "Saqlangan kalit o'chirilsinmi?"), isPresented: $confirmRemoveKey, titleVisibility: .visible) {
            Button(t("Remove key", "Удалить ключ", "Kalitni o'chirish"), role: .destructive) {
                Task { try? await app.credentials.delete(CredentialAlias.provider(provider.id)); masked = nil }
            }
        }
        .task { masked = try? await app.credentials.masked(CredentialAlias.provider(provider.id)) }
        .task { for await all in app.providers.observeModels() { models = all.filter { $0.providerId == provider.id } } }
    }

    private func persist() { let p = provider; Task { try? await app.providers.saveProvider(p) } }
    private func makeDefault() { Task { try? await app.providers.setDefault(provider.id); provider.isDefault = true } }

    private func saveKey() {
        let secret = newKey.trimmingCharacters(in: .whitespaces)
        Task {
            try? await app.credentials.put(CredentialAlias.provider(provider.id), secret)
            masked = try? await app.credentials.masked(CredentialAlias.provider(provider.id))
            newKey = ""; message = tr("connect_api_key_saved")
        }
    }

    private func test() {
        testing = true; message = nil
        Task {
            switch await app.gateway.testConnection(provider) {
            case .success(let found):
                try? await app.providers.addDiscoveredModels(providerId: provider.id, modelIds: found.map(\.id))
                message = tr("connect_models_found", found.count) + " " + t("Switch on the model you want to use below.", "Включите ниже нужную модель.", "Quyida kerakli modelni yoqing.")
                if let fresh = try? await app.providers.provider(provider.id) { provider = fresh }
            case .failure(let e):
                message = e.message
                if let fresh = try? await app.providers.provider(provider.id) { provider = fresh }
            }
            testing = false
        }
    }
}

struct ModelEditorView: View {
    @EnvironmentObject private var app: AppContainer
    @State var model: AIModel

    var body: some View {
        NexioForm {
            Section {
                Toggle(tr("connect_cap_text"), isOn: $model.supportsText)
                Toggle(tr("connect_cap_image_analysis"), isOn: $model.supportsVision)
                Toggle(tr("connect_cap_image_generation"), isOn: $model.supportsImage)
                Toggle(tr("connect_cap_video_generation"), isOn: $model.supportsVideo)
                Toggle(tr("connect_cap_speech"), isOn: $model.supportsSpeech)
            }
            Section {
                Text(tr("connect_model_pricing_note")).font(.footnote).foregroundStyle(.secondary)
                price(tr("connect_price_input"), $model.inputPricePerMTok)
                price(tr("connect_price_output"), $model.outputPricePerMTok)
                price(tr("connect_price_image"), $model.pricePerImage)
                price(tr("connect_price_video_second"), $model.pricePerVideoSecond)
                price(tr("connect_price_speech_chars"), $model.pricePerMChar)
                TextField(tr("connect_currency"), text: $model.currency).textInputAutocapitalization(.characters)
            }
        }
        .navigationTitle(model.displayName)
        .onDisappear {
            var m = model; m.priceUpdatedAt = NexioClock.system.now()
            let saved = m
            Task { try? await app.providers.saveModel(saved) }
        }
    }

    private func price(_ label: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            TextField("—", value: value, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(minWidth: 90, maxWidth: 180)
        }
    }
}
