import SwiftUI
import PhotosUI
import NexioDomain

/// One saved edit of the Brand Profile: when, and which fields changed. Kept in app settings, newest first.
private struct BrandEdit: Codable, Identifiable {
    var at: Int64
    var fields: [String]
    var id: Int64 { at }
}

private let brandHistoryKey = "brand_edit_history"
private let historyLimit = 30

/// Brand Profile, in three modes:
/// - plain: every answer on one screen, with logo, edit history and a preview of what the agents read;
/// - `interview`: one section per step, saved as it goes, so closing the app and coming back resumes;
/// - `monthly`: only the facts that usually change month to month, or "nothing changed".
struct BrandProfileView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var interview = false
    var monthly = false

    @State private var profile = BrandProfile()
    @State private var saved = BrandProfile()
    @State private var loaded = false
    @State private var showSaved = false
    @State private var step = 0
    @State private var history: [BrandEdit] = []
    @State private var logo: UIImage?
    @State private var logoPick: PhotosPickerItem?
    @State private var logoError: String?

    /// Fields an owner's month usually changes: offers, goals, budget, cadence, look.
    private static let monthlyIds: Set<String> = ["products", "services", "goals", "budget", "frequency", "formats", "visual"]

    private var sections: [String] { BrandFields.sections }
    private func fields(in section: String) -> [BrandField] {
        BrandFields.all.filter { $0.section == section && (!monthly || Self.monthlyIds.contains($0.id)) }
    }
    private var visibleSections: [String] { sections.filter { !fields(in: $0).isEmpty } }

    var body: some View {
        Form {
          Group {
            if monthly { Section { Text(tr("shell_monthly_question")).font(.subheadline) } }
            if interview {
                Section {
                    Text(tr("shell_step_of", step + 1, visibleSections.count)).font(.footnote).foregroundStyle(.secondary)
                    ProgressView(value: Double(step + 1), total: Double(max(visibleSections.count, 1)))
                }
            }
            ForEach(Array(visibleSections.enumerated()), id: \.element) { index, section in
                if !interview || index == step {
                    Section(section) { ForEach(fields(in: section), id: \.id) { fieldRow($0) } }
                }
            }
            if !interview && !monthly { logoSection }
            footer
            if !interview && !monthly {
                agentPreview
                historySection
            }
          }.listRowBackground(Nexio.card(scheme))
        }
        .scrollContentBackground(.hidden)
        .background(Nexio.background(scheme))
        .navigationTitle(monthly ? tr("shell_route_monthly") : tr("shell_section_brand"))
        .task { await load() }
        .onChange(of: logoPick) { _, item in if let item { Task { await importLogo(item) } } }
    }

    // MARK: Fields

    private func fieldRow(_ field: BrandField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label).font(.subheadline.weight(.medium))
                + Text(field.required ? " · " + tr("shell_required") : (interview ? " · " + tr("shell_optional") : "")).font(.caption).foregroundColor(.secondary)
            if interview || monthly { Text(field.question).font(.caption).foregroundStyle(.secondary) }
            TextField("…", text: Binding(get: { field.read(profile) }, set: { profile = field.write(profile, $0) }), axis: field.singleLine ? .horizontal : .vertical)
                .lineLimit(field.singleLine ? 1...1 : 1...6)
                .accessibilityLabel(field.label)
        }
    }

    // MARK: Buttons

    @ViewBuilder private var footer: some View {
        Section {
            if interview {
                let last = step >= visibleSections.count - 1
                HStack {
                    if step > 0 { Button(tr("shell_back")) { step -= 1 }.buttonStyle(.bordered) }
                    Spacer()
                    Button(last ? tr("shell_finish") : tr("shell_next")) { advance(last: last) }.buttonStyle(.nexioProminent)
                }
                if last, !BrandFields.missingRequired(profile).isEmpty {
                    Text(tr("shell_still_empty", BrandFields.missingRequired(profile).map(\.label).joined(separator: ", ") as NSString)).font(.footnote).foregroundStyle(Nexio.warning)
                }
            } else if monthly {
                Button(tr("shell_save_changes")) { finishMonthly() }.buttonStyle(.nexioProminent)
                Button(tr("shell_nothing_changed")) { finishMonthly(unchanged: true) }
            } else {
                Button(tr("shell_save_brand_profile")) { save() }.buttonStyle(.nexioProminent)
                if showSaved { Text(tr("shell_saved")).foregroundStyle(Nexio.success) }
            }
        }
    }

    // MARK: Logo

    @ViewBuilder private var logoSection: some View {
        Section(tr("shell_logo")) {
            let pickerTitle = logo == nil ? tr("shell_add_logo") : tr("shell_change_logo")
            HStack(spacing: 12) {
                if let logo {
                    Image(uiImage: logo).resizable().scaledToFit().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(tr("shell_logo"))
                }
                PhotosPicker(selection: $logoPick, matching: .images) { Text(pickerTitle) }
            }
            if let logoError { Text(logoError).font(.footnote).foregroundStyle(Nexio.danger) }
        }
    }

    private func importLogo(_ item: PhotosPickerItem) async {
        logoError = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                logoError = t("This image could not be read.", "Не удалось прочитать изображение.", "Rasmni o'qib bo'lmadi."); return
            }
            let isPng = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let file = try await app.media.store(bytes: data, kind: .image, mimeType: isPng ? "image/png" : "image/jpeg", name: "logo", source: .uploaded)
            profile.logoMediaId = file.id
            logo = image
            try? await app.activity.log(tr("shell_logo_added"))
            save(silent: true)
        } catch { logoError = error.localizedDescription }
        logoPick = nil
    }

    private func loadLogo() async {
        guard let id = profile.logoMediaId, let file = try? await app.media.byId(id) else { logo = nil; return }
        logo = UIImage(contentsOfFile: app.media.absolutePath(file))
    }

    // MARK: Agent preview and history

    /// Exactly what is sent to the agents as business context: only answered fields, nothing implied.
    private var agentPreview: some View {
        Section {
            let context = BrandFields.context(profile)
            Text(context.isEmpty ? t("Nothing yet. Agents will have no business context.", "Пока пусто. У агентов не будет контекста о бизнесе.", "Hozircha bo'sh. Agentlarda biznes haqida ma'lumot bo'lmaydi.") : context)
                .font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        } header: { Text(t("What the agents read", "Что читают агенты", "Agentlar nimani o'qiydi")) }
    }

    @ViewBuilder private var historySection: some View {
        if !history.isEmpty {
            Section(t("Edit history", "История изменений", "O'zgartirishlar tarixi")) {
                ForEach(history) { edit in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Date(timeIntervalSince1970: Double(edit.at) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.footnote.weight(.medium))
                        Text(edit.fields.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: Persistence

    private func load() async {
        guard !loaded else { return }
        profile = (try? await app.brand.get()) ?? BrandProfile()
        saved = profile
        if let json = try? await app.settings.get(brandHistoryKey), let data = json.data(using: .utf8),
           let edits = try? JSONDecoder().decode([BrandEdit].self, from: data) { history = edits }
        // Resume the interview at the first step that still lacks a required answer.
        if interview {
            let missing = Set(BrandFields.missingRequired(profile).map(\.section))
            step = visibleSections.firstIndex(where: missing.contains) ?? 0
        }
        loaded = true
        await loadLogo()
    }

    private func changedFields(_ a: BrandProfile, _ b: BrandProfile) -> [String] {
        BrandFields.all.filter { $0.read(a) != $0.read(b) }.map(\.label) + (a.logoMediaId != b.logoMediaId ? [tr("shell_logo")] : [])
    }

    /// Writes the profile and, when something changed, one history entry with the field names (never the values).
    private func persist(_ p: BrandProfile) async {
        let changed = changedFields(saved, p)
        try? await app.brand.save(p)
        profile = p
        if !changed.isEmpty {
            history.insert(BrandEdit(at: NexioClock.system.now(), fields: changed), at: 0)
            history = Array(history.prefix(historyLimit))
            if let data = try? JSONEncoder().encode(history), let json = String(data: data, encoding: .utf8) {
                try? await app.settings.set(brandHistoryKey, json)
            }
            try? await app.activity.log(tr("shell_log_details_updated"), detail: changed.joined(separator: ", "))
        }
        saved = p
    }

    private func save(silent: Bool = false) {
        let p = profile
        Task { await persist(p); if !silent { showSaved = true } }
    }

    private func advance(last: Bool) {
        var p = profile
        if last {
            guard BrandFields.missingRequired(p).isEmpty else { save(silent: true); return }
            if p.interviewCompletedAt == nil { p.interviewCompletedAt = NexioClock.system.now() }
            p.lastMonthlyReview = NexioClock.system.currentYearMonth().description
        }
        let toSave = p
        // Saved at every step, so an interrupted interview resumes where it stopped.
        Task {
            await persist(toSave)
            if last { try? await app.activity.log(tr("shell_log_interview_finished")); dismiss() } else { step += 1 }
        }
    }

    private func finishMonthly(unchanged: Bool = false) {
        // "Nothing changed" drops any edits typed so far and only records that this month was reviewed.
        var p = unchanged ? saved : profile
        p.lastMonthlyReview = NexioClock.system.currentYearMonth().description
        let toSave = p
        Task {
            await persist(toSave)
            try? await app.activity.log(tr("shell_log_monthly_done"))
            dismiss()
        }
    }
}
