import OlympiaCore
import SwiftUI

private let gold = RGB(0xFFD479).color()
private let coral = RGB(0xE0584D).color()

private func clock(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    return "\(total / 60):" + String(format: "%02d", total % 60)
}

private func quoted(_ text: String) -> String { "« \(text) »" }

private func buildQuestion(_ request: WorkshopRequest) -> String {
    "Lancer la construction de \(quoted(request.capability)) ?"
}

private let buildExplanation = "Un agent écrit l'outil sur le Mac : une à quelques minutes, et du quota de modèle. "
    + "Rien ne sera activé sans ton accord."

/// One line under the orb, only when the workshop holds something. It says
/// in words what the strand says in light, and opens the sheet.
struct WorkshopChip: View {
    @Environment(DialogueModel.self) private var model
    @State private var confirming: WorkshopRequest?
    /// Where the line leads; nil: the sheet. The Mac's window sends it to
    /// the "Outils" tab of its side panel.
    var open: (() -> Void)?

    var body: some View {
        let workshop = model.workshop
        if let state = workshop.state, !state.open.isEmpty {
            HStack(spacing: 0) {
                Button { if let open { open() } else { workshop.showSheet = true } } label: {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        let (text, tint) = workshop.problem.map { ($0, coral) } ?? summary(state, now: timeline.date)
                        HStack(spacing: 7) {
                            Image(systemName: workshop.problem == nil ? "sparkle" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(text)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(tint)
                        .padding(.leading, 13)
                        .padding(.trailing, 11)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Atelier")
                .accessibilityValue(workshop.problem ?? summary(state, now: Date()).0)

                // Starts the oldest waiting request, after a confirmation.
                if let next = workshop.nextToBuild {
                    Rectangle().fill(gold.opacity(0.25)).frame(width: 1, height: 16)
                    Button { confirming = next } label: {
                        HStack(spacing: 5) {
                            if workshop.working.contains(next.id) {
                                ProgressView().controlSize(.mini).tint(gold)
                            } else {
                                Image(systemName: "hammer.fill").font(.system(size: 11, weight: .semibold))
                            }
                            Text("Construire").font(.system(size: 13, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(gold)
                        .padding(.leading, 10)
                        .padding(.trailing, 13)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .disabled(workshop.working.contains(next.id))
                    .accessibilityLabel("Construire \(quoted(next.capability))")
                }
            }
            .background(Capsule().fill(Color(white: 0.09)))
            .overlay(Capsule().strokeBorder(gold.opacity(0.3), lineWidth: 1))
            .transition(.opacity)
            .alert(confirming.map(buildQuestion) ?? "",
                   isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                   presenting: confirming) { request in
                Button("Construire") { workshop.build(request) }
                Button("Annuler", role: .cancel) {}
            } message: { _ in
                Text(buildExplanation)
            }
        }
    }

    private func summary(_ state: WorkshopState, now: Date) -> (String, Color) {
        let ready = state.ready
        let queued = state.requests(in: .queued)
        if let building = state.building {
            var text = "construction de \(quoted(building.capability))"
            if let start = building.buildingSince { text += " · \(clock(now.timeIntervalSince(start)))" }
            if !ready.isEmpty { text += " · \(ready.count) prêt\(ready.count > 1 ? "s" : "")" }
            return (text, gold)
        }
        let waiting = queued.isEmpty ? "" : " · \(queued.count) en attente"
        if ready.count == 1 { return ("\(quoted(ready[0].capability)) attend ton feu vert" + waiting, gold) }
        if ready.count > 1 { return ("\(ready.count) outils attendent ton feu vert" + waiting, gold) }
        if let failed = state.requests(in: .failed).first {
            return ("échec de \(quoted(failed.capability))" + waiting, coral)
        }
        if queued.count == 1 { return ("\(quoted(queued[0].capability)) en attente", Color(white: 0.6)) }
        return ("\(queued.count) demandes en attente", Color(white: 0.6))
    }
}

/// The workshop as a sheet of the window.
struct WorkshopSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WorkshopList()
                .navigationTitle("Atelier")
                .sheetChrome()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Terminé") { dismiss() }
                    }
                }
        }
    }
}

/// The workshop in full: every request with where it stands, and the two
/// decisions a person can take, each behind a confirmation. In the sheet,
/// and in the Mac's floating panel.
struct WorkshopList: View {
    @Environment(DialogueModel.self) private var model
    /// The Mac's floating panel: cards in place of the list, smaller text
    /// in colours set by hand, buttons drawn by hand. The sheet keeps the
    /// list.
    var compact = false

    private enum Decision: Identifiable {
        case build(WorkshopRequest)
        case approve(WorkshopRequest)
        case dismiss(WorkshopRequest)

        var id: String {
            switch self {
            case .build(let request): return "build-\(request.id)"
            case .approve(let request): return "approve-\(request.id)"
            case .dismiss(let request): return "dismiss-\(request.id)"
            }
        }
    }

    @State private var decision: Decision?

    var body: some View {
        let workshop = model.workshop
        Group {
            if compact {
                cards(workshop)
            } else {
                list(workshop)
            }
        }
        .alert(title, isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
               presenting: decision) { decision in
            switch decision {
            case .build(let request):
                Button("Construire") { workshop.build(request) }
            case .approve(let request):
                Button("Activer") { workshop.approve(request) }
            case .dismiss(let request):
                Button("Écarter", role: .destructive) { workshop.dismiss(request) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { decision in
            Text(explanation(decision))
        }
    }

    /// The floating panel: what needs a decision in a card of its own, then
    /// the tools already in use, then the log.
    private func cards(_ workshop: WorkshopModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let problem = workshop.problem {
                    PanelNote(text: problem, icon: "exclamationmark.triangle.fill", tint: softCoral)
                } else if let notice = workshop.notice {
                    PanelNote(text: notice, icon: "checkmark.circle.fill", tint: OrbLook.green.color())
                }
                if let state = workshop.state {
                    if state.open.isEmpty {
                        PanelNote(text: "Rien à l'atelier.", icon: nil, tint: Ink.soft)
                    }
                    ForEach(ordered(state)) { request in
                        WorkshopCard(request: request, state: state,
                                     busy: workshop.working.contains(request.id),
                                     build: { decision = .build(request) },
                                     approve: { decision = .approve(request) },
                                     discard: { decision = .dismiss(request) })
                    }
                    let tools = state.requests(in: .active)
                    if !tools.isEmpty { ActiveTools(tools: tools) }
                    if !state.log.isEmpty { PanelLog(lines: state.log) }
                } else {
                    PanelNote(text: "L'atelier ne répond pas.", icon: nil, tint: Ink.soft)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func list(_ workshop: WorkshopModel) -> some View {
        List {
            if let problem = workshop.problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(coral) }
            } else if let notice = workshop.notice {
                Section { Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(OrbLook.green.color()) }
            }

            if let state = workshop.state {
                if state.open.isEmpty {
                    Section { Text("Rien à l'atelier.").foregroundStyle(.secondary) }
                }
                ForEach(ordered(state)) { request in
                    Section {
                        WorkshopRow(request: request, state: state,
                                    busy: workshop.working.contains(request.id),
                                    build: { decision = .build(request) },
                                    approve: { decision = .approve(request) },
                                    discard: { decision = .dismiss(request) })
                    }
                }
                let tools = state.requests(in: .active)
                if !tools.isEmpty {
                    Section("Fabriqués ici, actifs") {
                        ForEach(tools) { tool in
                            LabeledContent(tool.capability, value: tool.slug ?? "")
                                .font(.system(size: 14))
                        }
                    }
                }
                if !state.log.isEmpty {
                    Section {
                        DisclosureGroup("Journal de l'atelier") {
                            Text(state.log.joined(separator: "\n"))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            } else {
                Section { Text("L'atelier ne répond pas.").foregroundStyle(.secondary) }
            }
        }
    }

    /// What moves or needs a decision comes first; within a stage, the
    /// newest first.
    private func ordered(_ state: WorkshopState) -> [WorkshopRequest] {
        let order: [WorkshopStage] = [.building, .ready, .failed, .queued]
        return order.flatMap { state.requests(in: $0) }
    }

    private var title: String {
        switch decision {
        case .build(let request): return buildQuestion(request)
        case .approve(let request): return "Activer \(quoted(request.capability)) ?"
        case .dismiss(let request): return "Écarter \(quoted(request.capability)) ?"
        case nil: return ""
        }
    }

    private func explanation(_ decision: Decision) -> String {
        switch decision {
        case .build:
            return buildExplanation
        case .approve(let request):
            let author = request.worker.map { "par \($0)" } ?? "par un agent"
            return "Ce code a été écrit \(author) et a passé les contrôles automatiques de l'atelier. "
                + "Personne ne l'a relu. Olympia s'en servira dès la prochaine conversation."
        case .dismiss(let request):
            switch model.workshop.state?.stage(of: request) {
            case .ready: return "Le candidat est rejeté : il ne pourra plus être activé, ni ici ni à la voix."
            case .failed: return "L'échec est effacé de la liste."
            default: return "La demande est annulée : rien ne sera construit."
            }
        }
    }
}

private struct WorkshopRow: View {
    var request: WorkshopRequest
    var state: WorkshopState
    var busy: Bool
    var build: () -> Void
    var approve: () -> Void
    var discard: () -> Void

    var body: some View {
        let stage = state.stage(of: request)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(request.capability)
                    .font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 12)
                StageBadge(stage: stage)
            }
            if let said = request.userRequest {
                Text(quoted(said))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }

            Steps(stage: stage)

            detail(stage)

            Text(facts(stage))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)

            if stage != .building {
                HStack(spacing: 12) {
                    if stage == .queued {
                        Button("Construire", systemImage: "hammer.fill", action: build)
                            .buttonStyle(.borderedProminent)
                            .tint(gold.opacity(0.9))
                            .foregroundStyle(.black)
                            .disabled(state.building != nil)
                    }
                    if stage == .ready, request.slug != nil {
                        Button("Activer", action: approve)
                            .buttonStyle(.borderedProminent)
                            .tint(OrbLook.green.color().opacity(0.85))
                            .foregroundStyle(.black)
                    }
                    Button(stage == .queued ? "Annuler la demande" : "Écarter", role: .destructive, action: discard)
                        .buttonStyle(.bordered)
                    if busy { ProgressView() }
                }
                .disabled(busy)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func detail(_ stage: WorkshopStage) -> some View {
        switch stage {
        case .queued:
            Text(state.building == nil
                 ? "Rien ne démarre tout seul : lance la construction ici, ou dis « Olympia, lance la fabrication »."
                 : "Une autre construction est en cours : celle-ci pourra être lancée ensuite.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        case .building:
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let elapsed = request.buildingSince.map { "depuis \(clock(timeline.date.timeIntervalSince($0)))" }
                let worker = state.currentWorker.map { "au travail : \($0)" }
                VStack(alignment: .leading, spacing: 4) {
                    Text([elapsed, worker].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 14, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(gold)
                    Text("Pas de pourcentage : l'agent ne dit rien avant d'avoir fini. Limite : 15 minutes par agent.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                Text("A passé les contrôles automatiques. Attend ta décision.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                if let slug = request.slug, let notes = state.notes(forSlug: slug) {
                    DisclosureGroup("Ce que l'agent dit de son travail") {
                        Text("… " + notes)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .font(.system(size: 14))
                }
            }
        case .failed:
            Text(state.failure(of: request) ?? "Aucun agent n'a produit un candidat valable. Détails dans le journal.")
                .font(.system(size: 13))
                .foregroundStyle(coral)
        case .active:
            EmptyView()
        }
    }

    private func facts(_ stage: WorkshopStage) -> String {
        var parts: [String] = []
        if let slug = request.slug { parts.append(slug) }
        if let worker = request.worker { parts.append("par \(worker)") }
        if let asked = request.requestedAt {
            parts.append("demandé \(asked.formatted(date: .abbreviated, time: .shortened))")
        }
        if let duration = request.buildDuration, duration > 0 {
            parts.append(stage == .failed ? "arrêté après \(clock(duration))" : "construit en \(clock(duration))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Where a request stands, in a word.
private struct StageBadge: View {
    var stage: WorkshopStage

    var body: some View {
        let (text, tint): (String, Color) = switch stage {
        case .queued: ("en attente", Color(white: 0.55))
        case .building: ("construction", gold)
        case .ready: ("prêt", gold)
        case .active: ("actif", OrbLook.green.color())
        case .failed: ("échec", coral)
        }
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

// MARK: The floating panel (Mac)

/// The panel's greys, set by hand: the system's secondary and tertiary
/// come out too dim on its near-black.
private enum Ink {
    static let strong = Color(white: 0.96)
    static let body = Color(white: 0.84)
    static let soft = Color(white: 0.7)
    static let faint = Color(white: 0.58)
}

/// Coral light enough to be read as text on the panel.
private let softCoral = RGB(0xFF8A80).color()

#if DEBUG
/// `OLYMPIA_TEST_WORKSHOP_OPEN=1`: the folds start open, for a picture.
private let foldsStartOpen = ProcessInfo.processInfo.environment["OLYMPIA_TEST_WORKSHOP_OPEN"] == "1"
#else
private let foldsStartOpen = false
#endif

private extension View {
    /// A block of the panel: a shade lighter than its ground.
    func panelCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
    }
}

/// A button drawn by hand. The system's coloured button loses its colour
/// in a window that does not have the keyboard, and this panel takes it
/// only to type: "Activer" was black on dark grey there.
private struct PanelButtonStyle: ButtonStyle {
    /// Filled with this colour under black text; nil: an outline and coral
    /// text, for what discards.
    var fill: Color?
    /// With no fill: a pale outline, for the second thing to do.
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Face(fill: fill, quiet: quiet, configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        var fill: Color?
        var quiet: Bool
        var configuration: Configuration

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fill != nil ? Color.black : quiet ? Ink.strong : softCoral)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(fill ?? Color.white.opacity(0.06), in: shape)
                .overlay {
                    if fill == nil {
                        shape.strokeBorder(quiet ? Color.white.opacity(0.22) : softCoral.opacity(0.45), lineWidth: 1)
                    }
                }
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .contentShape(shape)
        }
    }
}

/// A line that opens what is under it, with its arrow.
private struct Fold<Content: View>: View {
    var title: String
    @State private var open = foldsStartOpen
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 10)
                    Text(title).font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Ink.body)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "ouvert" : "fermé")
            if open { content }
        }
    }
}

/// A word from the workshop itself: a problem, a thing done, nothing to show.
private struct PanelNote: View {
    var text: String
    var icon: String?
    var tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
            Text(text)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .panelCard()
    }
}

/// One request in the floating panel. What to read first on top: its
/// name, where it stands, what there is to decide and the buttons for it.
/// The small print (file name, agent, times) under the buttons.
private struct WorkshopCard: View {
    var request: WorkshopRequest
    var state: WorkshopState
    var busy: Bool
    var build: () -> Void
    var approve: () -> Void
    var discard: () -> Void

    var body: some View {
        let stage = state.stage(of: request)
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(request.capability)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Ink.strong)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    StageBadge(stage: stage)
                }
                if let said = request.userRequest {
                    Text(quoted(said))
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Steps(stage: stage)

            detail(stage)

            if stage != .building {
                HStack(spacing: 8) {
                    if stage == .queued {
                        Button(action: build) { Label("Construire", systemImage: "hammer.fill") }
                            .buttonStyle(PanelButtonStyle(fill: gold))
                            .disabled(state.building != nil)
                    }
                    if stage == .ready, request.slug != nil {
                        Button("Activer", action: approve)
                            .buttonStyle(PanelButtonStyle(fill: OrbLook.green.color()))
                    }
                    Button(stage == .queued ? "Annuler la demande" : "Écarter", role: .destructive, action: discard)
                        .buttonStyle(PanelButtonStyle(fill: nil))
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
            }

            small(stage)
        }
        .padding(14)
        .panelCard()
        .accessibilityElement(children: .contain)
    }

    private func sentence(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Ink.body)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func detail(_ stage: WorkshopStage) -> some View {
        switch stage {
        case .queued:
            sentence(state.building == nil
                     ? "Rien ne démarre tout seul : lance la construction ici, ou dis « Olympia, lance la fabrication »."
                     : "Une autre construction est en cours : celle-ci pourra être lancée ensuite.")
        case .building:
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let elapsed = request.buildingSince.map { "depuis \(clock(timeline.date.timeIntervalSince($0)))" }
                let worker = state.currentWorker.map { "au travail : \($0)" }
                VStack(alignment: .leading, spacing: 4) {
                    Text([elapsed, worker].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(gold)
                    sentence("Pas de pourcentage : l'agent ne dit rien avant d'avoir fini. Limite : 15 minutes par agent.")
                }
            }
        case .ready:
            VStack(alignment: .leading, spacing: 9) {
                sentence("A passé les contrôles automatiques. Attend ta décision.")
                if let slug = request.slug, let notes = state.notes(forSlug: slug) {
                    Fold(title: "Ce que l'agent dit de son travail") {
                        Text("… " + notes)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ink.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
        case .failed:
            Text(state.failure(of: request) ?? "Aucun agent n'a produit un candidat valable. Détails dans le journal.")
                .font(.system(size: 13))
                .foregroundStyle(softCoral)
                .fixedSize(horizontal: false, vertical: true)
        case .active:
            EmptyView()
        }
    }

    /// The file's name on a line of its own (it can be long), then who and
    /// when in plain words.
    @ViewBuilder
    private func small(_ stage: WorkshopStage) -> some View {
        let line = facts(stage)
        if request.slug != nil || !line.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if let slug = request.slug {
                    Text(slug)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.soft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !line.isEmpty {
                    Text(line)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func facts(_ stage: WorkshopStage) -> String {
        var parts: [String] = []
        if let worker = request.worker { parts.append("par \(worker)") }
        if let asked = request.requestedAt {
            parts.append("demandé \(asked.formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
        }
        if let duration = request.buildDuration, duration > 0 {
            parts.append(stage == .failed ? "arrêté après \(clock(duration))" : "construit en \(clock(duration))")
        }
        return parts.joined(separator: " · ")
    }
}

/// The tools the workshop made that Olympia uses now.
private struct ActiveTools: View {
    var tools: [WorkshopRequest]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Fabriqués ici, actifs")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Ink.soft)
                .padding(.bottom, 4)
            ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
                if index > 0 { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(OrbLook.green.color()).frame(width: 6, height: 6)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                    Text(tool.capability)
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.strong)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(tool.slug ?? "")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.vertical, 7)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 5)
        .panelCard()
    }
}

/// The workshop's log, folded.
private struct PanelLog: View {
    var lines: [String]

    var body: some View {
        Fold(title: "Journal de l'atelier") {
            Text(lines.joined(separator: "\n"))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Ink.soft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }
}

/// Demandé → construction → prêt → actif, lit up to where the request is.
private struct Steps: View {
    var stage: WorkshopStage

    private static let names = ["demandé", "construction", "prêt", "actif"]

    var body: some View {
        let reached: Int = switch stage {
        case .queued: 0
        case .building, .failed: 1
        case .ready: 2
        case .active: 3
        }
        HStack(spacing: 0) {
            ForEach(Self.names.indices, id: \.self) { index in
                let lit = index <= reached
                let tint: Color = stage == .failed && index == 1 ? coral : (lit ? gold : Color(white: 0.3))
                if index > 0 {
                    Rectangle()
                        .fill(lit ? gold.opacity(0.6) : Color(white: 0.22))
                        .frame(height: 1.5)
                        .frame(maxWidth: 46)
                        .padding(.horizontal, 6)
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(lit ? tint : .clear)
                        .overlay(Circle().strokeBorder(tint, lineWidth: 1.5))
                        .frame(width: 9, height: 9)
                    Text(stage == .failed && index == 1 ? "échec" : Self.names[index])
                        .font(.system(size: 12, weight: index == reached ? .semibold : .regular, design: .rounded))
                        .foregroundStyle(index == reached ? tint : (lit ? Color(white: 0.6) : Color(white: 0.35)))
                        .fixedSize()
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Étape")
        .accessibilityValue(stage == .failed ? "échec" : Self.names[reached])
    }
}

// MARK: The "Outils" tab of the Mac window's side panel

/// Where a line of the tools list stands. One more than `WorkshopStage`:
/// approved, but not in the conversation that is on.
private enum ToolStep {
    case queued, building, failed, ready, approved, live

    var tint: Color {
        switch self {
        case .queued: Ink.soft
        case .building, .ready: gold
        case .failed: softCoral
        case .approved, .live: OrbLook.green.color()
        }
    }
}

/// The sign at the head of a line: who has to move, at a glance.
private struct ToolGlyph: View {
    var step: ToolStep
    /// A step of the row of five that is not reached yet.
    var hollow = false

    var body: some View {
        Group {
            if hollow {
                Circle().strokeBorder(Color(white: 0.3), lineWidth: 1.5)
            } else {
                switch step {
                case .queued: Circle().strokeBorder(Ink.faint, lineWidth: 1.5)
                case .building: Spinner()
                case .ready:
                    Circle().fill(gold).padding(1.5)
                        .background(Circle().fill(gold.opacity(0.22)).padding(-1.5))
                case .approved: Circle().strokeBorder(OrbLook.green.color(), lineWidth: 1.5)
                case .live: Circle().fill(OrbLook.green.color()).padding(2.5)
                case .failed:
                    RoundedRectangle(cornerRadius: 1.5).fill(softCoral).padding(2.5).rotationEffect(.degrees(45))
                }
            }
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

/// The arc that turns while a tool is being built. Its angle comes from
/// the clock: a repeating animation started on appearance also animated the
/// sign's place in the list.
private struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { timeline in
            let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(gold, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(still ? 0 : turn * 360))
                .background(Circle().stroke(gold.opacity(0.28), lineWidth: 1.5))
                .padding(0.75)
        }
    }
}

/// Demandé → construit → contrôlé → approuvé → en service, in five signs.
private struct FiveSteps: View {
    var step: ToolStep
    /// A failure after the code was written: the third step is the one hit.
    var failedAtChecks = false

    private static let names = ["demandé", "construit", "contrôlé", "approuvé", "en service"]

    var body: some View {
        // How many are behind, and what the one in hand looks like.
        let (done, label): (Int, String) = switch step {
        case .queued: (1, "étape 2 sur 5")
        case .building: (1, "étape 2 sur 5")
        case .failed: failedAtChecks ? (2, "arrêté au contrôle") : (1, "arrêté à la construction")
        case .ready: (3, "étape 4 sur 5")
        case .approved: (4, "étape 5 sur 5")
        case .live: (5, "")
        }
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { index in
                if index > 0 {
                    Rectangle().fill(Color.white.opacity(0.16)).frame(width: 14, height: 1.5)
                }
                if index < done {
                    ToolGlyph(step: .live)
                } else if index == done {
                    // What waits on a person is drawn full, in gold.
                    ToolGlyph(step: step == .queued ? .ready : step)
                } else {
                    ToolGlyph(step: step, hollow: true)
                }
            }
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .padding(.leading, 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Étape")
        .accessibilityValue(done < 5 ? "\(label), prochaine : \(Self.names[done])" : "en service")
    }
}

/// Names for Olympia's original tools, which no request describes. A tool
/// that is not here shows its file name.
private let originalNames: [String: String] = [
    "sonos_controle": "Sonos · contrôle", "sonos_musique": "Sonos · musique",
    "home_assistant": "Maison · lumières", "family_lists": "Listes du foyer",
    "brain_search": "Cerveau familial · chercher", "brain_remember": "Cerveau familial · retenir",
    "ask_openclaw": "OpenClaw", "web_search": "Recherche web",
    "request_feature": "Atelier · noter une demande", "build_skill": "Atelier · lancer une construction",
    "approve_skill": "Atelier · approuver à la voix", "workshop_status": "Atelier · dire où ça en est",
]

private func titled(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst()
}

/// Olympia's tools, in the side panel of the Mac's window (Fred,
/// 2026-12-27: "a panel to list them, see what's waiting for activation,
/// what's waiting for approval"). Sorted by who moves next; one line open
/// at a time, with what the tool waits for and what can be done about it.
/// Every decision goes through a confirmation, as in the sheet.
struct ToolsList: View {
    @Environment(DialogueModel.self) private var model

    private enum Decision: Identifiable {
        case build(WorkshopRequest)
        case approve(WorkshopRequest)
        case dismiss(WorkshopRequest)
        case revert(WorkshopRequest)

        var id: String {
            switch self {
            case .build(let request): "build-\(request.id)"
            case .approve(let request): "approve-\(request.id)"
            case .dismiss(let request): "dismiss-\(request.id)"
            case .revert(let request): "revert-\(request.id)"
            }
        }
    }

    /// The line that is open: a request's id, or `tool-<file>` for an
    /// original tool.
    @State private var open: String?
    @State private var chosen = false
    @State private var decision: Decision?

    var body: some View {
        let workshop = model.workshop
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let problem = workshop.problem {
                            note(problem, icon: "exclamationmark.triangle.fill", tint: softCoral)
                        } else if let notice = workshop.notice {
                            note(notice, icon: "checkmark.circle.fill", tint: OrbLook.green.color())
                        }
                        if let state = workshop.state, let board = workshop.board {
                            sections(board, state, workshop)
                        } else {
                            Text("L'atelier ne répond pas.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Ink.soft)
                                .padding(.horizontal, 10)
                                .padding(.top, 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 10)
                }
                // The bench is tall: each of its moments brings its line to
                // the top, so the form, the question and the result are in view.
                .onChange(of: workshop.bench?.step) {
                    guard workshop.bench != nil, let open else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("line-\(open)", anchor: .top) }
                }
                #if DEBUG
                .task {
                    guard ProcessInfo.processInfo.environment["OLYMPIA_TEST_BENCH"] != nil
                        || ProcessInfo.processInfo.environment["OLYMPIA_TEST_REVISION"] != nil
                    else { return }
                    try? await Task.sleep(for: .milliseconds(400))
                    if let open { proxy.scrollTo("line-\(open)", anchor: .top) }
                }
                #endif
            }

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Un nouvel outil se demande à Olympia, à la voix ou par écrit.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                // The sheet has what this list leaves out: the workshop's log.
                Button("Journal") { workshop.showSheet = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RGB(0x8FBFFF).color())
                    .accessibilityLabel("Ouvrir l'atelier complet, avec son journal")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .onAppear {
            workshop.showTab = true
            openFirst(workshop.board)
        }
        .onDisappear { workshop.showTab = false }
        .onChange(of: workshop.board?.mine.first?.id) { openFirst(workshop.board) }
        .alert(title, isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
               presenting: decision) { decision in
            switch decision {
            case .build(let request):
                Button("Construire") { workshop.build(request) }
            case .approve(let request):
                Button("Approuver") { workshop.approve(request) }
            case .dismiss(let request):
                Button("Écarter", role: .destructive) { workshop.dismiss(request) }
            case .revert(let request):
                Button(isReverted(request) ? "Remettre la révision" : "Revenir") { workshop.revert(request) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { decision in
            Text(explanation(decision))
        }
    }

    /// Until the person picks a line, the first one that waits on them is
    /// the one open.
    private func openFirst(_ board: WorkshopBoard?) {
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["OLYMPIA_TEST_TOOL"] {
            if !chosen { open = id == "none" ? nil : id }
            chosen = true
            return
        }
        #endif
        guard !chosen else { return }
        open = board?.mine.first?.id
    }

    @ViewBuilder
    private func sections(_ board: WorkshopBoard, _ state: WorkshopState, _ workshop: WorkshopModel) -> some View {
        if board.mine.isEmpty {
            Text("Rien n'attend ton accord.")
                .font(.system(size: 12.5))
                .foregroundStyle(Ink.soft)
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .padding(.bottom, 2)
        } else {
            head("À toi", count: board.mine.count, tint: gold)
            ForEach(board.mine) { request in
                line(request, step(of: request, in: state), state, workshop)
            }
        }
        if !board.underway.isEmpty {
            head("En route", count: board.underway.count)
            ForEach(board.underway) { request in
                let step: ToolStep = switch state.stage(of: request) {
                case .building: .building
                case .queued: .queued
                default: .approved
                }
                line(request, step, state, workshop)
            }
        }
        head("En service", count: board.inService)
        if !board.made.isEmpty {
            sub("Fabriqués à l'atelier")
            ForEach(board.made) { tool in
                if let request = tool.request { line(request, .live, state, workshop, tool: tool) }
            }
        }
        if !board.original.isEmpty {
            sub("D'origine")
            ForEach(board.original) { tool in
                let id = "tool-\(tool.slug)"
                let isOpen = open == id
                let name = originalNames[tool.slug] ?? tool.slug
                ToolLine(step: .live, title: name,
                         status: Text(originalNames[tool.slug] == nil ? "outil d'origine" : tool.slug),
                         statusTint: Ink.faint, open: isOpen) { toggle(id) }
                    .id("line-\(id)")
                if isOpen {
                    OriginalDetail(slug: tool.slug, title: name, workshop: workshop)
                }
            }
        }
    }

    private func step(of request: WorkshopRequest, in state: WorkshopState) -> ToolStep {
        switch state.stage(of: request) {
        case .queued: .queued
        case .building: .building
        case .ready: .ready
        case .failed: .failed
        case .active: .live
        }
    }

    private func toggle(_ id: String) {
        chosen = true
        withAnimation(.easeOut(duration: 0.15)) { open = open == id ? nil : id }
    }

    /// The tool runs the version from before its revision: someone went back.
    private func isReverted(_ request: WorkshopRequest) -> Bool {
        request.slug.map { model.workshop.state?.reverted.contains($0) ?? false } ?? false
    }

    /// `tool`: the line is a tool in service, with the revision on its way.
    @ViewBuilder
    private func line(_ request: WorkshopRequest, _ step: ToolStep, _ state: WorkshopState,
                      _ workshop: WorkshopModel, tool: WorkshopTool? = nil) -> some View {
        let isOpen = open == request.id
        // A revision is named after its tool: say which of the two lines it is.
        let revision = request.revises != nil && step != .live
        ToolLine(step: step, title: titled(request.capability) + (revision ? " · révision" : ""),
                 status: status(request, step, state, tool),
                 statusTint: step == .ready || step == .building ? RGB(0xE8C877).color()
                     : step == .failed ? softCoral : Ink.faint,
                 open: isOpen) { toggle(request.id) }
            .id("line-\(request.id)")
        if isOpen {
            ToolDetail(request: request, step: step, state: state, workshop: workshop, tool: tool,
                       build: { decision = .build(request) },
                       approve: { decision = .approve(request) },
                       discard: { decision = .dismiss(request) },
                       revert: { decision = .revert(request) },
                       reconnect: model.dialogue.isConnected ? { model.connect() } : nil)
        }
    }

    private func status(_ request: WorkshopRequest, _ step: ToolStep, _ state: WorkshopState,
                        _ tool: WorkshopTool?) -> Text {
        let revision = request.revises != nil
        switch step {
        case .queued:
            return Text(revision ? "Révision demandée · attend ton feu vert" : "Demandé · attend ton feu vert")
        case .building:
            let worker = state.currentWorker.map { " · " + ($0.split(separator: " ").first.map(String.init) ?? $0) } ?? ""
            guard let start = request.buildingSince else { return Text("En construction" + worker) }
            // A clock that runs by itself.
            return Text("En construction\(worker) · depuis ") + Text(start, style: .timer)
        case .failed:
            return Text(state.failedAtChecks(request) ? "Échec · refusé au contrôle" : "Échec · aucun candidat")
        case .ready:
            if revision { return Text("À approuver · remplace l'outil en service") }
            return Text("À approuver" + (request.worker.map { " · construit par \($0)" } ?? ""))
        case .approved:
            return Text(revision ? "Approuvée · remplace l'outil à la prochaine conversation"
                : "Approuvé · en service à la prochaine conversation")
        case .live:
            guard let coming = tool?.revision else { return Text(request.slug ?? "") }
            switch state.stage(of: coming) {
            case .ready: return Text("En service · une révision attend ton accord")
            case .active: return Text("En service · révisé à la prochaine conversation")
            default: return Text("En service · une révision est en route")
            }
        }
    }

    private func head(_ title: String, count: Int, tint: Color = Ink.faint) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .textCase(.uppercase)
                .kerning(1)
                .foregroundStyle(tint)
            Text("\(count)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Ink.faint)
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func sub(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5))
            .foregroundStyle(Ink.faint)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func note(_ text: String, icon: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.top, 12)
    }

    private var title: String {
        switch decision {
        case .build(let request): buildQuestion(request)
        case .approve(let request):
            request.revises == nil ? "Approuver \(quoted(request.capability)) ?"
                : "Approuver la révision de \(quoted(request.capability)) ?"
        case .dismiss(let request):
            request.revises == nil ? "Écarter \(quoted(request.capability)) ?"
                : "Écarter la révision de \(quoted(request.capability)) ?"
        case .revert(let request):
            isReverted(request) ? "Remettre la révision de \(quoted(request.capability)) ?"
                : "Revenir à la version d'avant de \(quoted(request.capability)) ?"
        case nil: ""
        }
    }

    private func explanation(_ decision: Decision) -> String {
        switch decision {
        case .build:
            return buildExplanation
        case .approve(let request):
            let author = request.worker.map { "par \($0)" } ?? "par un agent"
            if request.revises != nil {
                return "Ce code a été écrit \(author) et a passé les contrôles automatiques de l'atelier. "
                    + "Personne ne l'a relu. Il remplace l'outil en service dès la prochaine conversation. "
                    + "La version d'avant est gardée : tu peux y revenir."
            }
            return "Ce code a été écrit \(author) et a passé les contrôles automatiques de l'atelier. "
                + "Personne ne l'a relu. Olympia s'en servira dès la prochaine conversation."
        case .revert(let request):
            return isReverted(request)
                ? "L'outil reprend sa version révisée, dès la prochaine conversation. Celle d'avant reste gardée."
                : "L'outil reprend le code d'avant sa dernière révision, dès la prochaine conversation. "
                    + "La révision reste gardée : tu peux la remettre de la même façon."
        case .dismiss(let request):
            if request.revises != nil, model.workshop.state?.stage(of: request) != .failed {
                return "La révision est abandonnée. L'outil en service ne change pas."
            }
            switch model.workshop.state?.stage(of: request) {
            case .ready: return "Le candidat est rejeté : il ne pourra plus être approuvé, ni ici ni à la voix."
            case .failed: return "L'échec est effacé de la liste."
            default: return "La demande est annulée : rien ne sera construit."
            }
        }
    }
}

/// One line: sign, name, where it stands. A line with `toggle` opens.
private struct ToolLine: View {
    var step: ToolStep
    var title: String
    var status: Text
    var statusTint: Color
    /// Nil: a line that does not open.
    var open: Bool?
    var toggle: (() -> Void)?

    @State private var hovered = false

    var body: some View {
        let face = HStack(spacing: 10) {
            ToolGlyph(step: step)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.strong)
                    .lineLimit(1)
                status
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(open == true ? 0.11 : hovered && toggle != nil ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())

        if let toggle {
            Button(action: toggle) { face }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .accessibilityValue(open == true ? "ouvert" : "fermé")
        } else {
            face.accessibilityElement(children: .combine)
        }
    }
}

/// What an open line shows: the five steps, what the tool waits for, the
/// request it came from, and the one or two things to do about it.
private struct ToolDetail: View {
    var request: WorkshopRequest
    var step: ToolStep
    var state: WorkshopState
    var workshop: WorkshopModel
    /// The line of a tool in service: the tool, with the revision on its way.
    var tool: WorkshopTool?
    var build: () -> Void
    var approve: () -> Void
    var discard: () -> Void
    var revert: () -> Void
    /// Starts a new conversation, which has the approved tool; nil when
    /// none is on.
    var reconnect: (() -> Void)?

    private var busy: Bool { workshop.working.contains(request.id) }
    private var revision: Bool { request.revises != nil }

    /// The bench, when it holds this line's tool: the version in service
    /// on the line of a tool, the candidate on the line that waits.
    private var bench: ToolBench? {
        guard let bench = workshop.bench, bench.slug == request.slug else { return nil }
        switch step {
        case .live: return bench.candidate ? nil : bench
        case .ready: return bench.candidate ? bench : nil
        default: return nil
        }
    }

    /// Why this tool cannot be revised now; nil when it can.
    private var noRevision: String? {
        if let coming = tool?.revision, state.stage(of: coming) != .active {
            return "Une révision de cet outil est déjà en route."
        }
        if state.building != nil { return "Une construction est en cours : la révision pourra être demandée ensuite." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FiveSteps(step: step, failedAtChecks: state.failedAtChecks(request))

            Text(next)
                .font(.system(size: 12.5))
                .foregroundStyle(step == .failed ? softCoral : Ink.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Text(asked)
                .font(.system(size: 12.5))
                .foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)

            if step == .ready, let slug = request.slug, let notes = state.notes(forSlug: slug) {
                Fold(title: "Ce que l'agent dit de son travail") {
                    Text("… " + notes)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }

            let small = facts
            if !small.isEmpty {
                Text(small)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Ink.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if let bench {
                BenchView(bench: bench, workshop: workshop, canRevise: step == .live && noRevision == nil)
            }

            if step == .live, bench == nil, let slug = request.slug {
                HStack(spacing: 8) {
                    Button("Essayer") { workshop.openTry(slug: slug, candidate: false, title: request.capability) }
                        .buttonStyle(PanelButtonStyle(fill: gold))
                    Button("Modifier") { workshop.openPrompt(slug: slug, title: request.capability) }
                        .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
                        .disabled(noRevision != nil)
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
                .padding(.top, 2)
                if let noRevision {
                    Text(noRevision)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state.revertible.contains(slug) {
                    Button(state.reverted.contains(slug) ? "Remettre la révision" : "Revenir à la version d'avant",
                           action: revert)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(RGB(0x8FBFFF).color())
                        .disabled(busy)
                }
            }

            if hasButtons {
                HStack(spacing: 8) {
                    switch step {
                    case .queued:
                        Button("Construire", action: build)
                            .buttonStyle(PanelButtonStyle(fill: gold))
                            .disabled(state.building != nil)
                        Button("Écarter", role: .destructive, action: discard)
                            .buttonStyle(PanelButtonStyle(fill: nil))
                    case .ready:
                        if let slug = request.slug {
                            Button("Approuver", action: approve)
                                .buttonStyle(PanelButtonStyle(fill: gold))
                            if bench == nil {
                                Button("Essayer") {
                                    workshop.openTry(slug: slug, candidate: true, title: request.capability)
                                }
                                .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
                            }
                        }
                        Button("Écarter", role: .destructive, action: discard)
                            .buttonStyle(PanelButtonStyle(fill: nil))
                    case .failed:
                        Button("Écarter", role: .destructive, action: discard)
                            .buttonStyle(PanelButtonStyle(fill: nil))
                    case .approved:
                        if let reconnect {
                            Button("Reconnecter maintenant", action: reconnect)
                                .buttonStyle(PanelButtonStyle(fill: gold))
                        }
                    case .building, .live:
                        EmptyView()
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
                .padding(.top, 2)
            }
        }
        .padding(.leading, 32)
        .padding(.trailing, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 2)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }

    private var hasButtons: Bool {
        switch step {
        case .queued, .ready, .failed: true
        case .approved: reconnect != nil
        case .building, .live: false
        }
    }

    /// What the tool waits for, in a sentence.
    private var next: String {
        switch step {
        case .queued:
            state.building == nil
                ? "Attend ton feu vert. Rien ne se construit tant que tu ne le dis pas, ici ou à la voix."
                : "Une autre construction est en cours : celle-ci pourra être lancée ensuite."
        case .building:
            revision
                ? "Un agent révise l'outil sur le Mac. La version actuelle reste en service en attendant. "
                    + "Il ne dit rien avant d'avoir fini, 15 minutes au plus par agent."
                : "Un agent y travaille sur le Mac. Rien à faire pour l'instant : il ne dit rien avant d'avoir fini, "
                    + "15 minutes au plus par agent."
        case .failed:
            (state.failure(of: request) ?? "Aucun agent n'a produit un candidat valable. Détails dans le journal.")
                + (revision ? "\nL'outil en service n'a pas changé." : "")
        case .ready:
            revision
                ? "Attend ton accord. Si tu approuves, elle remplace l'outil en service ; la version d'avant est gardée. "
                    + "Contrôles automatiques passés, mais personne n'a relu le code."
                : "Attend ton accord. Contrôles automatiques passés, mais personne n'a relu le code."
        case .approved:
            revision
                ? "Approuvée. Elle remplace l'outil à la prochaine conversation : celle en cours garde la version d'avant."
                : "Approuvé. Olympia s'en servira à sa prochaine conversation : celle en cours a commencé avant."
        case .live:
            live
        }
    }

    private var live: String {
        guard let slug = request.slug, state.revertible.contains(slug) else { return "En service, fabriqué à l'atelier." }
        return state.reverted.contains(slug)
            ? "En service, dans sa version d'avant la révision."
            : "En service, dans sa version révisée."
    }

    private var asked: String {
        let label = revision ? "Révision demandée le" : "Demandé le"
        let when = request.requestedAt.map { "\(label) \($0.formatted(.dateTime.day().month(.abbreviated).hour().minute()))" }
        let said = request.userRequest.map(quoted)
        return [when, said].compactMap { $0 }.joined(separator: " — ")
    }

    private var facts: String {
        var parts: [String] = []
        // A tool in service already shows its file name on its line.
        if step != .live, let slug = request.slug { parts.append(slug) }
        if let worker = request.worker, step != .building { parts.append("par \(worker)") }
        if let duration = request.buildDuration, duration > 0 {
            parts.append(step == .failed ? "arrêté après \(clock(duration))" : "construit en \(clock(duration))")
        }
        return parts.joined(separator: " · ")
    }
}

/// What opens under one of Olympia's original tools: it can be tried, not
/// revised (no request of the workshop describes it).
private struct OriginalDetail: View {
    var slug: String
    var title: String
    var workshop: WorkshopModel

    /// The workshop's own voice tools act on the conversation they are
    /// called from. The server refuses them too.
    private static let needConversation: Set<String> = ["request_feature", "build_skill", "approve_skill"]

    private var bench: ToolBench? {
        guard let bench = workshop.bench, bench.slug == slug, !bench.candidate else { return nil }
        return bench
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.needConversation.contains(slug)
                ? "Outil d'origine. Il agit sur la conversation en cours : il s'essaie en parlant à Olympia."
                : "Outil d'origine : il s'essaie ici, mais ne se modifie pas depuis l'atelier.")
                .font(.system(size: 12.5))
                .foregroundStyle(Ink.body)
                .fixedSize(horizontal: false, vertical: true)
            if let bench {
                BenchView(bench: bench, workshop: workshop, canRevise: false)
            } else if !Self.needConversation.contains(slug) {
                Button("Essayer") { workshop.openTry(slug: slug, candidate: false, title: title) }
                    .buttonStyle(PanelButtonStyle(fill: gold))
                    .padding(.top, 2)
            }
        }
        .padding(.leading, 32)
        .padding(.trailing, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 2)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }
}

/// The bench: a tool being tried outside any conversation, or the words
/// that ask the workshop to revise it (Fred, 2026-12-28: "work on a tool
/// within the app… test it, and possibly update it with a prompt"). A try
/// runs the tool for real, so it asks first.
private struct BenchView: View {
    var bench: ToolBench
    var workshop: WorkshopModel
    /// "Modifier…" is offered from a result.
    var canRevise: Bool

    @State private var askNoMore = false
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.top, 2)
            switch bench.step {
            case .form: form
            case .confirm: confirm
            case .running: waiting("L'outil travaille…")
            case .result: result
            case .prompt: prompt
            case .sending: waiting("Envoi à l'atelier…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String { bench.spec?.summary(of: bench.values) ?? "" }

    private func head(_ text: String, tint: Color = Ink.faint) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.8)
            .foregroundStyle(tint)
    }

    private func small(_ text: String, tint: Color = Ink.faint) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func mono(_ text: String, tint: Color = Ink.soft) -> some View {
        Text(text)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var problem: some View {
        if let problem = bench.problem { small(problem, tint: softCoral).textSelection(.enabled) }
    }

    // MARK: Trying

    @ViewBuilder
    private var form: some View {
        head(bench.candidate ? "Essai de la version à approuver" : "Essai")
        if let spec = bench.spec {
            if spec.needsConversation {
                small("Cet outil agit sur la conversation en cours : il s'essaie en parlant à Olympia.", tint: Ink.body)
                Button("Fermer") { workshop.closeBench() }
                    .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
            } else {
                if spec.params.isEmpty {
                    small("Cet outil ne prend aucun paramètre.", tint: Ink.body)
                }
                ForEach(spec.params) { field($0) }
                problem
                HStack(spacing: 8) {
                    Button("Lancer") { workshop.askToRun() }
                        .buttonStyle(PanelButtonStyle(fill: gold))
                    Button("Annuler") { workshop.closeBench() }
                        .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
                }
                .padding(.top, 2)
            }
        } else if bench.problem != nil {
            problem
            Button("Fermer") { workshop.closeBench() }
                .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
        } else {
            waiting("Lecture des paramètres…")
        }
    }

    private func field(_ param: ToolParam) -> some View {
        let value = Binding(get: { bench.values[param.name] ?? "" },
                            set: { workshop.setValue($0, for: param.name) })
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(param.name)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Ink.body)
                if param.required {
                    Text("obligatoire").font(.system(size: 10.5)).foregroundStyle(RGB(0xE8C877).color())
                }
            }
            if param.choices.isEmpty {
                TextField(param.hint, text: value)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.strong)
                    .focused($focus, equals: param.name)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(focus == param.name ? 0.4 : 0.14), lineWidth: 1)
                    }
                    .onSubmit { workshop.askToRun() }
                    .accessibilityLabel(param.name)
            } else {
                Picker(param.name, selection: value) {
                    Text("—").tag("")
                    ForEach(param.choices, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            if !param.about.isEmpty {
                Text(param.about)
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var confirm: some View {
        head("Avant de lancer", tint: RGB(0xE8C877).color())
        small("L'outil s'exécute pour de vrai avec ces valeurs.", tint: Ink.body)
        mono(summary, tint: Ink.strong)
        if bench.candidate {
            small("Personne n'a relu le code de cette version.")
        } else {
            Button { askNoMore.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: askNoMore ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13))
                        .foregroundStyle(askNoMore ? gold : Ink.faint)
                    Text("Ne plus demander pour cet outil")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.soft)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(askNoMore ? .isSelected : [])
        }
        HStack(spacing: 8) {
            Button("Lancer pour de vrai") { workshop.run(askNoMore: askNoMore) }
                .buttonStyle(PanelButtonStyle(fill: gold))
            Button("Annuler") { workshop.backToForm() }
                .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
        }
        .padding(.top, 2)
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 8) {
            Spinner().frame(width: 12, height: 12)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Ink.body)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var result: some View {
        if let trial = bench.trial {
            if trial.ok {
                head("Essai · réponse en \(trial.took)", tint: OrbLook.green.color())
            } else {
                head(trial.ran ? "Essai · échec après \(trial.took)" : "Essai · rien n'a été lancé", tint: softCoral)
            }
            if !trial.summary.isEmpty { mono(trial.summary, tint: Ink.faint) }
            if let error = trial.error { small(error, tint: softCoral).textSelection(.enabled) }
            if !trial.said.isEmpty {
                small("Dit en attendant : " + trial.said.map(quoted).joined(separator: " "), tint: Ink.soft)
            }
            if !trial.lines.isEmpty {
                small("Ce que l'outil renvoie à Olympia :", tint: Ink.soft)
                Text(trial.lines.joined(separator: "\n"))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Ink.body)
                    .lineLimit(16)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if trial.background > 0 {
                small("Ce qu'il avait lancé pour plus tard (une sonnerie de minuteur, par exemple) a été arrêté à la fin de l'essai.")
            }
            HStack(spacing: 8) {
                Button("Réessayer") { workshop.backToForm() }
                    .buttonStyle(PanelButtonStyle(fill: gold))
                if canRevise {
                    Button("Modifier…") { workshop.openPrompt(slug: bench.slug, title: bench.title) }
                        .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
                }
                Button("Fermer") { workshop.closeBench() }
                    .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
            }
            .padding(.top, 2)
        }
    }

    // MARK: Revising

    @ViewBuilder
    private var prompt: some View {
        let words = Binding(get: { bench.instruction }, set: { workshop.setInstruction($0) })
        head("Modifier")
        small("Ce qui ne va pas, ou ce qu'il faut changer :", tint: Ink.body)
        TextEditor(text: words)
            .font(.system(size: 13))
            .foregroundStyle(Ink.strong)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(height: 84)
            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1) }
            .overlay(alignment: .topLeading) {
                if bench.instruction.isEmpty {
                    Text("Par exemple : annonce aussi le vent.")
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.faint.opacity(0.7))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Ce qu'il faut changer")
        if bench.attached, let trial = bench.trial {
            HStack(spacing: 6) {
                Text("Essai joint · \(trial.summary)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button { workshop.detachTrial() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ne pas joindre l'essai")
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Color.white.opacity(0.08), in: Capsule())
        }
        small("La version actuelle reste en service pendant la révision. Un agent s'y met tout de suite : "
            + "quelques minutes, et du quota de modèle.")
        problem
        HStack(spacing: 8) {
            Button("Envoyer à l'atelier") { workshop.sendRevision() }
                .buttonStyle(PanelButtonStyle(fill: gold))
                .disabled(bench.instruction.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
            Button("Annuler") { workshop.closeBench() }
                .buttonStyle(PanelButtonStyle(fill: nil, quiet: true))
        }
        .padding(.top, 2)
    }
}
