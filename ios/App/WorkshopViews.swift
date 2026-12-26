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

    var body: some View {
        let workshop = model.workshop
        if let state = workshop.state, !state.open.isEmpty {
            HStack(spacing: 0) {
                Button { workshop.showSheet = true } label: {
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

    func makeBody(configuration: Configuration) -> some View {
        Face(fill: fill, configuration: configuration)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var enabled
        var fill: Color?
        var configuration: Configuration

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fill == nil ? softCoral : Color.black)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(fill ?? Color.white.opacity(0.06), in: shape)
                .overlay { if fill == nil { shape.strokeBorder(softCoral.opacity(0.45), lineWidth: 1) } }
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
