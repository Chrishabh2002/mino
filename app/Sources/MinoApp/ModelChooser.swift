import AppKit
import MinoClient
import MinoCore
import SwiftUI

extension AppState {
    /// A model picked in Settings or the popover. A company the user has not
    /// accepted yet is asked about now (connect() opens the disclosure), not
    /// at the next request.
    func switchModel(_ name: String, model id: String? = nil) {
        let before = (provider, model)
        if let id { chooseModel(name, model: id) } else { chooseModel(name) }
        guard onboarded, before != (provider, model) else { return }
        if !disclosureAccepted || (session == nil && !brainIsRunning()) { connect() }
    }

    /// A key was just saved for this service: use it, since that is why the
    /// user pasted it.
    func keySaved(provider name: String) {
        guard let account = BrainLaunch.provider(named: name).keyAccount else { return }
        if name == provider { keySaved(account: account); return }
        AppState.keyPresence.clear()
        switchModel(name)
    }

    /// The model a service would run: the one in use, else the last pick.
    func model(for name: String) -> String {
        if name == provider {
            return model.isEmpty ? BrainLaunch.provider(named: name).defaultModel : model
        }
        return startingModel(provider: name)
    }
}

/// Settings > Models: which AI plans the steps. A tile for each service, then
/// the chosen one's key and its models. A service that is ready is used at
/// once; one that still needs a key only opens here, so a working setup never
/// stops because of a click.
struct ModelChooser: View {
    @ObservedObject var state: AppState
    /// A service being looked at that is not in use.
    @Binding var browsing: String?
    @ViewState private var typing = false
    @ViewState private var typed = ""
    @ViewState private var browsingAll = false

    var service: ModelCatalog.Service { ModelCatalog.service(browsing ?? state.provider) }
    var inUse: Bool { service.provider == state.provider }

    var body: some View {
        Section(header: FormHeader("AI service")) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(ModelCatalog.services) { s in
                    ServiceTile(service: s, readiness: state.readiness(s.provider),
                                shown: s.provider == service.provider, inUse: s.provider == state.provider) { open(s) }
                }
            }
            .padding(.vertical, 4)
        }
        .onAppear { state.refreshReadiness() }
        Section(header: FormHeader(inUse ? service.title : "\(service.title) (not in use yet)")) {
            access
            models
            facts
        }
        .sheet(isPresented: $browsingAll) {
            OpenRouterBrowser(current: state.model(for: "OpenRouter")) { id in pick(id) }
        }
    }

    func open(_ s: ModelCatalog.Service) {
        typing = false
        if state.readiness(s.provider).ready {
            browsing = nil
            state.switchModel(s.provider)
        } else {
            browsing = s.provider
        }
    }

    func pick(_ id: String) {
        typing = false
        if inUse || state.readiness(service.provider).ready {
            state.switchModel(service.provider, model: id)
            browsing = nil
        } else {
            state.rememberModel(id, provider: service.provider)  // used once the key is saved
        }
    }

    // MARK: Key or sign-in

    @ViewBuilder private var access: some View {
        if service.keyAccount != nil {
            ProviderKeyRow(state: state, service: service) { browsing = nil }
                .id(service.provider)  // a half-typed key never moves to another company's field
        } else if service.provider == ChatGPTPlan.providerName {
            ChatGPTPlanRow(state: state)
        } else if service.provider == "Local" {
            HStack(alignment: .top, spacing: 8) {
                Text(BrainLaunch.localPullHint(model: state.model(for: "Local")))
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Check again") { state.refreshReadiness() }
            }
        } else {
            Text("No key and no network. It shows a plan and where it would act, and never clicks. Pick a real model to get work done.")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Models

    /// The listed models, the ones pulled in Ollama, and a model typed by hand.
    private var rows: [ModelCatalog.Model] {
        var out = service.models
        if service.provider == "Local" {
            let more = (state.ollamaModels ?? []).filter { id in !out.contains { $0.id == id } }
            out += more.map { ModelCatalog.Model(id: $0, name: $0, note: "Already in your Ollama") }
        }
        let current = state.model(for: service.provider)
        if !out.contains(where: { $0.id == current }) {
            out.append(ModelCatalog.Model(id: current, name: current, note: "Your own choice"))
        }
        return out
    }

    @ViewBuilder private var models: some View {
        // ChatGPT plan and Demo have one model: nothing to choose.
        if service.keyAccount != nil || service.provider == "Local" {
            ForEach(rows) { m in
                ModelRow(model: m, selected: m.id == state.model(for: service.provider),
                         badge: ModelRow.badge(m.id, provider: service.provider)) { pick(m.id) }
            }
            if typing {
                HStack(spacing: 8) {
                    TextField("Model id", text: $typed, prompt: Text(service.models[0].id)).font(T.mono)
                        .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(useTyped)
                    Button("Use", action: useTyped).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { typing = false }.buttonStyle(LinkButton())
                }
            } else {
                HStack(spacing: 16) {
                    if service.provider == "OpenRouter" {
                        Button("Browse all models…") { browsingAll = true }.buttonStyle(LinkButton(color: P.canopy))
                            .accessibilityHint("Downloads OpenRouter's public model list. No key is sent.")
                    }
                    Button("Type another model id…") { typed = ""; typing = true }.buttonStyle(LinkButton(color: P.canopy))
                }
            }
        }
    }

    private func useTyped() {
        let id = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        pick(id)
    }

    // MARK: What to know before using it

    @ViewBuilder private var facts: some View {
        let id = state.model(for: service.provider)
        VStack(alignment: .leading, spacing: 4) {
            if service.provider != "Demo", service.provider != ChatGPTPlan.providerName {
                MeasuredLine(measured: ModelCatalog.measured(id, provider: service.provider))
            }
            Text(state.dataLine(service.provider) + ".").font(T.callout).foregroundStyle(P.ink)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One line on how the model did in Mino's benchmark; a failed safety check stands out.
struct MeasuredLine: View {
    let measured: ModelCatalog.Measured
    var body: some View {
        if case .failedSafety = measured {
            Label { Text(measured.line).foregroundStyle(P.ink) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(P.hold)
            }
            .font(T.callout)
        } else {
            Text(measured.line).font(T.callout).foregroundStyle(P.ink2)
        }
    }
}

/// A service: its name, whose it is, and whether it can be used now.
struct ServiceTile: View {
    let service: ModelCatalog.Service
    let readiness: ModelCatalog.Readiness
    let shown: Bool
    let inUse: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    private var status: String { inUse && readiness.ready ? "In use" : readiness.words }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(service.title).font(T.headline).foregroundStyle(P.ink)
                    Spacer(minLength: 4)
                    if readiness.ready {
                        Image(systemName: inUse ? "checkmark.circle.fill" : "checkmark")
                            .font(.system(size: inUse ? 12 : 9, weight: .semibold)).foregroundStyle(inUse ? P.canopy : P.ink2)
                    }
                    Text(status).font(T.caption).foregroundStyle(inUse && readiness.ready ? P.canopy : P.ink2)
                }
                Text(service.maker).font(T.callout).foregroundStyle(P.ink2).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field)
                .fill(shown ? P.canopySoft : hovering ? P.hairline : P.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field)
                .strokeBorder(shown ? P.canopy : P.hairlineStrong, lineWidth: shown ? 1.5 : 0.5))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.field))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(service.title), \(service.maker)")
        .accessibilityValue(status)
        .accessibilityAddTraits(shown ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(readiness.ready ? "Use \(service.title)" : "Show how to set up \(service.title)")
    }
}

/// One model to pick: its name, when to pick it, and how it did with Mino.
struct ModelRow: View {
    enum Badge: Equatable {
        case best, failedSafety
        var words: String { self == .best ? "Best tested" : "Failed safety checks" }
    }

    let model: ModelCatalog.Model
    let selected: Bool
    let badge: Badge?
    let action: () -> Void

    static func badge(_ id: String, provider: String, picks: ModelPicks = .shared) -> Badge? {
        if picks.unsafe(id) { return .failedSafety }
        let vendor = BrainLaunch.provider(named: provider).vendor
        return picks.safeBestOverall(vendor: vendor)?.model == id ? .best : nil
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 14))
                    .foregroundStyle(selected ? P.canopy : P.ink3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name).font(selected ? T.headline : T.body).foregroundStyle(P.ink)
                    Text(model.note).font(T.callout).foregroundStyle(P.ink2)
                }
                Spacer(minLength: 8)
                if let badge {
                    HStack(spacing: 4) {
                        if badge == .failedSafety {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(P.hold)
                        }
                        Text(badge.words).font(T.caption).foregroundStyle(badge == .best ? P.canopy : P.ink2)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.name). \(model.note)\(badge.map { ". \($0.words)" } ?? "")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .help(model.id)
    }
}

/// A service's key: paste it, and it is checked with the company, then kept
/// in the login Keychain. A refused key is not saved.
struct ProviderKeyRow: View {
    @ObservedObject var state: AppState
    let service: ModelCatalog.Service
    var saved: () -> Void = {}
    @ViewState private var draft = KeychainDraft()
    @ViewState private var check: KeyCheckPhase = .idle

    private var account: String { service.keyAccount ?? "" }
    private var hasKey: Bool { state.keyIsSaved(account) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if hasKey && !draft.replacing {
                    Label { Text("Key saved in your Keychain").foregroundStyle(P.ink) } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed)
                    }
                    .font(T.body)
                    Spacer()
                    Button("Replace") { draft.beginReplacement(); check = .idle }
                } else {
                    SecureField("\(service.title) API key", text: $draft.value, prompt: Text("Paste your \(service.title) API key"))
                        .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(checkAndSave)
                    Button(check == .checking ? "Checking" : "Check and save", action: checkAndSave)
                        .disabled(!draft.canSave || check == .checking)
                }
            }
            if case .done(let verdict) = check {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label { Text(verdict.message).foregroundStyle(P.ink) } icon: {
                        Image(systemName: verdict.saves ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(verdict.saves ? P.landed : P.hold)
                    }
                    .font(T.callout).fixedSize(horizontal: false, vertical: true)
                    if !verdict.saves && draft.canSave {
                        Button("Save without checking", action: save).buttonStyle(LinkButton(color: P.canopy))
                    }
                }
            }
            if draft.saveFailed { Text("Could not save to Keychain. Try again.").font(T.callout).foregroundStyle(P.cutaway) }
            if !hasKey || draft.replacing, let page = service.keyPage {
                HStack(spacing: 4) {
                    Text("No key yet?").font(T.callout).foregroundStyle(P.ink2)
                    Button("Get one at \(page.host ?? "")") { NSWorkspace.shared.open(page) }.buttonStyle(LinkButton(color: P.canopy))
                }
            }
        }
    }

    private func checkAndSave() {
        guard draft.canSave, check != .checking else { return }
        let key = draft.value
        check = .checking
        Task { @MainActor in
            let verdict = await state.checkKey(provider: service.provider, key: key)
            guard draft.value == key else { check = .idle; return }  // changed meanwhile
            check = .done(verdict)
            if verdict.saves { save() }
        }
    }

    private func save() {
        guard draft.save(using: { KeychainStore.save($0, account: account) }) else { return }
        if case .done(let v) = check, !v.saves { check = .idle }
        state.keySaved(provider: service.provider)
        saved()
    }
}

/// OpenRouter's public model list, through the brain's own `models` command
/// (cached for a day, no key sent).
final class OpenRouterModels: ObservableObject {
    enum Phase: Equatable { case loading, loaded([ModelCatalog.Listed]), failed }
    @Published private(set) var phase: Phase = .loading
    private var process: Process?
    /// The command line; a fake tool in tests.
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }
    static let arguments = ["models", "--provider", "openrouter", "--vision", "--tools", "--json"]

    func load() {
        cancel()
        phase = .loading
        guard let cmd = try? tool(Self.arguments) else { phase = .failed; return }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        process = p
        DispatchQueue.global(qos: .userInitiated).async {
            var list: [ModelCatalog.Listed]?
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 { list = ModelCatalog.parseList(data) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === p else { return }  // cancelled, or loading again
                self.process = nil
                self.phase = list.map { $0.isEmpty ? .failed : .loaded($0) } ?? .failed
            }
        }
    }

    func cancel() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }
}

/// Search every OpenRouter model that Mino can use.
struct OpenRouterBrowser: View {
    let current: String
    let pick: (String) -> Void
    @StateObject var list = OpenRouterModels()
    @ViewState private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("All OpenRouter models").font(T.title).foregroundStyle(P.ink)
                Text("Only models that take screenshots and call tools, which Mino needs.").font(T.callout).foregroundStyle(P.ink2)
            }
            TextField("Search", text: $query, prompt: Text("Search by name or company")).textFieldStyle(.roundedBorder).labelsHidden()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if case .loaded(let all) = list.phase {
                    Text("\(ModelCatalog.search(all, query).count) models").font(T.caption).foregroundStyle(P.ink2)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 440)
        .onAppear { list.load() }
        .onDisappear { list.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch list.phase {
        case .loading:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting OpenRouter's public list").font(T.callout).foregroundStyle(P.ink2)
            }
        case .failed:
            VStack(spacing: 8) {
                Text("Could not get the list. Check your connection.").font(T.callout).foregroundStyle(P.ink)
                Button("Try again") { list.load() }
            }
        case .loaded(let all):
            let found = ModelCatalog.search(all, query)
            if found.isEmpty {
                Text("No model matches \u{201C}\(query)\u{201D}.").font(T.callout).foregroundStyle(P.ink2)
            } else {
                List(found) { m in
                    ModelRow(model: .init(id: m.id, name: m.name, note: m.id), selected: m.id == current,
                             badge: ModelRow.badge(m.id, provider: "OpenRouter")) {
                        pick(m.id)
                        dismiss()
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered)
            }
        }
    }
}

/// The popover's model line: what plans the steps now, and a menu to switch.
struct ModelMenuRow: View {
    @ObservedObject var state: AppState
    var openModels: () -> Void

    private var readiness: ModelCatalog.Readiness { state.readiness(state.provider) }
    private var name: String { ModelCatalog.name(state.model, provider: state.provider) }
    private var others: [ModelCatalog.Service] { ModelCatalog.services.filter { $0.provider != state.provider } }
    /// Switching restarts the brain, which would end the task.
    private var busy: Bool { state.current != nil }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(readiness.ready ? P.landed : P.hold).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text("Model").font(T.label).foregroundStyle(P.ink)
                Text([.needsKey, .needsSignIn, .needsOllama].contains(readiness)
                     ? "\(ModelCatalog.service(state.provider).title): \(readiness.words.lowercased())"
                     : "\(name), \(ModelCatalog.service(state.provider).title)")
                    .font(T.caption).foregroundStyle(P.ink2).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Menu("Change") { menu }
                .menuStyle(.button).controlSize(.small).fixedSize()
                .disabled(busy)
                .help(busy ? "Stop the task to change the model" : "Pick another AI model")
                .accessibilityLabel("Change the AI model")
        }
        .onAppear { state.refreshReadiness() }
    }

    @ViewBuilder private var menu: some View {
        let current = ModelCatalog.service(state.provider)
        if readiness.ready {
            Section(current.title) { items(current) }
        }
        let ready = others.filter { state.readiness($0.provider).ready && $0.provider != "Demo" }
        if !ready.isEmpty {
            Section("Also ready") {
                ForEach(ready) { s in Menu(s.title) { items(s) } }
            }
        }
        let setUp = ModelCatalog.services.filter { !state.readiness($0.provider).ready }
        if !setUp.isEmpty {
            Section("Needs setup") {
                ForEach(setUp) { s in
                    Button("\(s.title)…") {
                        state.settingsService = s.provider
                        openModels()
                    }
                }
            }
        }
        Divider()
        Button("All models and keys…", action: openModels)
    }

    @ViewBuilder private func items(_ s: ModelCatalog.Service) -> some View {
        let used = s.provider == state.provider ? state.model(for: s.provider) : nil
        ForEach(s.models) { m in item(m.id, m.name, s, used) }
        if let used, ModelCatalog.model(used, provider: s.provider) == nil { item(used, used, s, used) }
    }

    private func item(_ id: String, _ name: String, _ s: ModelCatalog.Service, _ used: String?) -> some View {
        Toggle(isOn: Binding(get: { id == used }, set: { _ in state.switchModel(s.provider, model: id) })) {
            Text(ModelPicks.shared.unsafe(id) ? "\(name) (failed safety checks)" : name)
        }
    }
}
