import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct ScheduleView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Query(sort: \ScheduledInterview.startAt) private var interviews: [ScheduledInterview]
    @Query(sort: \KnowledgeBase.name) private var knowledgeBases: [KnowledgeBase]
    @Query private var sessions: [InterviewSession]
    @AppStorage(AppPreferenceKey.currentScheduledInterviewId) private var currentInterviewID = ""
    @State private var filter: ScheduleFilter = .upcoming
    @State private var editor: ScheduleEditorTarget?
    @State private var interviewToDelete: ScheduledInterview?
    @State private var errorMessage = ""
    let onPrepare: (ScheduledInterview) -> Void

    var body: some View {
        ZStack(alignment: .center) {
            VStack(spacing: 0) {
                header
                content
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 26)

            if let editor {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture { self.editor = nil }
                    .transition(.opacity)
                InterviewEditorView(target: editor, interviews: interviews, knowledgeBases: knowledgeBases) { saved in
                    self.editor = nil
                    try? modelContext.save()
                    if saved.calendarSyncEnabled { syncCalendar(saved) }
                    else if saved.calendarEventId != nil {
                        let identifier = saved.calendarEventId
                        saved.calendarEventId = nil
                        #if os(macOS)
                        Task { try? await CalendarSyncService.shared.delete(eventIdentifier: identifier) }
                        #endif
                    }
                } onCancel: {
                    self.editor = nil
                } onDelete: { interview in
                    self.editor = nil
                    interviewToDelete = interview
                }
                .frame(width: 680, height: 680)
                .background {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color.appPanel)
                        .overlay {
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(Color.appBorder, lineWidth: 1)
                        }
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(24)
                .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: editor?.id)
        .onAppear { showJomiRequestedInterview() }
        .onChange(of: JomiCenter.shared.pendingInterviewID) { _, _ in showJomiRequestedInterview() }
        .alert(L.t("Delete Interview"), isPresented: Binding(get: { interviewToDelete != nil }, set: { if !$0 { interviewToDelete = nil } })) {
            Button(L.t("Cancel"), role: .cancel) { interviewToDelete = nil }
            Button(L.t("Delete"), role: .destructive) {
                if let interviewToDelete { delete(interviewToDelete) }
            }
        } message: {
            Text(L.t("This removes the schedule item but keeps its interview history."))
        }
        .alert(L.t("Calendar or Export Error"), isPresented: Binding(get: { !errorMessage.isEmpty }, set: { if !$0 { errorMessage = "" } })) {
            Button(L.t("OK")) { errorMessage = "" }
            #if os(macOS)
            Button(L.t("Open System Settings")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                errorMessage = ""
            }
            #endif
        } message: { Text(errorMessage) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("Interview Schedule"))
                        .font(.appTitleCompact)
                    Text(L.t("Keep every interview, preparation note, and follow-up in one place."))
                        .font(.appCaption)
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button {
                    editor = .new
                } label: {
                    Label(L.t("New Interview"), systemImage: "plus")
                }
                .buttonStyle(AppButtonStyle(kind: .primary))
            }

            HStack(spacing: 8) {
                ForEach(ScheduleFilter.allCases) { value in
                    Button(filterTitle(value)) { filter = value }
                        .buttonStyle(AppButtonStyle(kind: filter == value ? .primary : .secondary))
                }
                Spacer()
                Text(String(format: L.t("%d upcoming"), upcomingCount))
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.appMuted)
            }
        }
        .padding(.bottom, 22)
    }

    @ViewBuilder
    private var content: some View {
        if filteredInterviews.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(groupedInterviews, id: \.0) { group, items in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(groupTitle(group))
                                .font(.appCaptionMedium)
                                .foregroundStyle(Color.appMuted)
                                .textCase(.uppercase)
                            ForEach(items) { interview in
                                ScheduleRow(interview: interview,
                                            knowledgeBaseNames: knowledgeBaseNames(for: interview),
                                            isCurrent: interview.id.uuidString == currentInterviewID,
                                            onOpen: { editor = .edit(interview) },
                                            onPrepare: { prepare(interview) },
                                            onJoin: { join(interview) },
                                            onEdit: { editor = .edit(interview) },
                                            onDuplicate: { duplicate(interview) },
                                            onCalendar: { toggleCalendar(interview) },
                                            onExport: { exportICS(interview) },
                                            onDelete: { interviewToDelete = interview })
                            }
                        }
                    }
                }
                .padding(.bottom, 28)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Color.appPrimary)
            Text(L.t("Your interview schedule is empty."))
                .font(.appSection)
            Text(L.t("Add an interview to start preparing."))
                .font(.appCaption)
                .foregroundStyle(Color.appMuted)
            Button(L.t("New Interview")) { editor = .new }
                .buttonStyle(AppButtonStyle(kind: .primary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .premiumCard()
    }

    private var filteredInterviews: [ScheduledInterview] {
        let now = Date.now
        switch filter {
        case .upcoming: return interviews.filter { $0.startAt >= now && $0.status == .pending }
        case .past: return interviews.filter { $0.startAt < now || $0.status != .pending }.sorted { $0.startAt > $1.startAt }
        case .all: return interviews.sorted { $0.startAt >= now && $1.startAt < now ? true : $0.startAt < $1.startAt }
        }
    }

    private var groupedInterviews: [(ScheduleGroup, [ScheduledInterview])] {
        let groups = Dictionary(grouping: filteredInterviews) { ScheduleLogic.group(for: $0.startAt) }
        return groups.keys.sorted().map { group in
            let items = groups[group, default: []].sorted { group == .past ? $0.startAt > $1.startAt : $0.startAt < $1.startAt }
            return (group, items)
        }
    }

    private var upcomingCount: Int { interviews.filter { $0.startAt >= .now && $0.status == .pending }.count }

    private func knowledgeBaseNames(for interview: ScheduledInterview) -> [String] {
        knowledgeBases.filter { interview.knowledgeBaseIds.contains($0.id) }.map(\.name)
    }

    private func prepare(_ interview: ScheduledInterview) {
        currentInterviewID = interview.id.uuidString
        onPrepare(interview)
    }

    private func duplicate(_ source: ScheduledInterview) {
        let copy = ScheduleLogic.duplicateForNextRound(source)
        modelContext.insert(copy)
        editor = .edit(copy)
    }

    private func delete(_ interview: ScheduledInterview) {
        let eventIdentifier = interview.calendarEventId
        #if os(macOS)
        Task { try? await CalendarSyncService.shared.delete(eventIdentifier: eventIdentifier) }
        #endif
        sessions.filter { $0.scheduledInterviewId == interview.id }.forEach { $0.scheduledInterviewId = nil }
        if currentInterviewID == interview.id.uuidString { currentInterviewID = "" }
        modelContext.delete(interview)
        try? modelContext.save()
        interviewToDelete = nil
    }

    private func toggleCalendar(_ interview: ScheduledInterview) {
        interview.calendarSyncEnabled.toggle()
        interview.updatedAt = .now
        if interview.calendarSyncEnabled { syncCalendar(interview) }
        else {
            let identifier = interview.calendarEventId
            interview.calendarEventId = nil
            #if os(macOS)
            Task {
                do { try await CalendarSyncService.shared.delete(eventIdentifier: identifier); try? modelContext.save() }
                catch { errorMessage = error.localizedDescription }
            }
            #endif
        }
    }

    private func join(_ interview: ScheduledInterview) {
        if let url = URL(string: interview.location) { openURL(url) }
    }

    private func exportICS(_ interview: ScheduledInterview) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.calendarEvent]
        panel.nameFieldStringValue = "\(interview.company)-\(interview.round).ics"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ICalendarExporter.data(for: interview, knowledgeBaseNames: knowledgeBaseNames(for: interview)).write(to: url) }
        catch { errorMessage = error.localizedDescription }
        #endif
    }

    private func syncCalendar(_ interview: ScheduledInterview) {
        #if os(macOS)
        Task {
            do {
                try await CalendarSyncService.shared.sync(interview, knowledgeBaseNames: knowledgeBaseNames(for: interview))
                try? modelContext.save()
            } catch {
                interview.calendarSyncEnabled = false
                try? modelContext.save()
                errorMessage = error.localizedDescription
            }
        }
        #endif
    }

    private func filterTitle(_ value: ScheduleFilter) -> String {
        switch value { case .upcoming: L.t("Upcoming"); case .past: L.t("Ended"); case .all: L.t("All") }
    }

    private func groupTitle(_ value: ScheduleGroup) -> String {
        switch value {
        case .today: L.t("Today"); case .tomorrow: L.t("Tomorrow"); case .withinSevenDays: L.t("Within 7 Days")
        case .later: L.t("Later"); case .past: L.t("Ended")
        }
    }
}
private struct ScheduleRow: View {
    let interview: ScheduledInterview
    let knowledgeBaseNames: [String]
    let isCurrent: Bool
    let onOpen: () -> Void
    let onPrepare: () -> Void
    let onJoin: () -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onCalendar: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void
    @State private var now = Date.now

    var body: some View {
        HStack(spacing: 16) {
            calendarTile
            companyAvatar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Text("\(interview.company) · \(interview.role)")
                        .font(.appBodyMedium)
                        .lineLimit(1)
                    StatusPill(text: interview.round, tint: .appPrimary)
                    if isCurrent { StatusPill(text: L.t("Current"), tint: .appGreen) }
                }
                HStack(spacing: 12) {
                    Label(interview.startAt.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                    Label(locationLabel, systemImage: interview.mode == .online ? "video" : "mappin.and.ellipse")
                        .lineLimit(1)
                }
                .font(.appSmall)
                .foregroundStyle(Color.appMuted)
                if !knowledgeBaseNames.isEmpty || !interview.notes.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(knowledgeBaseNames.prefix(2), id: \.self) { StatusPill(text: $0, tint: .appMuted) }
                        if !interview.notes.isEmpty {
                            Label(String(interview.notes.prefix(18)), systemImage: "note.text")
                                .font(.appSmall).foregroundStyle(Color.appMuted).lineLimit(1)
                        }
                    }
                }
                if interview.startAt < now && interview.status == .pending {
                    Label(L.t("Interview ended — remember to update the status."), systemImage: "exclamationmark.triangle.fill")
                        .font(.appSmall).foregroundStyle(Color.appYellow)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 9) {
                HStack(spacing: 8) {
                    Text(countdownText)
                        .font(.appCaptionMedium)
                        .foregroundStyle(Color.appMuted)
                    StatusPill(text: statusTitle, tint: statusTint)
                    Image(systemName: interview.calendarEventId == nil ? "calendar" : "calendar.badge.checkmark")
                        .foregroundStyle(interview.calendarEventId == nil ? Color.appMuted : Color.appGreen)
                }
                HStack(spacing: 8) {
                    if ScheduleLogic.canJoinMeeting(interview, now: now) {
                        Button(L.t("Join Meeting"), action: onJoin).buttonStyle(AppButtonStyle(kind: .secondary))
                    }
                    Button(interview.startAt < now ? L.t("Update Status") : L.t("Prepare"), action: interview.startAt < now ? onEdit : onPrepare)
                        .buttonStyle(AppButtonStyle(kind: .primary))
                    Menu {
                        Button(L.t("Edit"), action: onEdit)
                        Button(L.t("Copy as Next Round"), action: onDuplicate)
                        Button(interview.calendarSyncEnabled ? L.t("Stop Calendar Sync") : L.t("Sync to Calendar"), action: onCalendar)
                        Button(L.t("Export .ics"), action: onExport)
                        Divider()
                        Button(L.t("Delete"), role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 34, height: 34)
                            .background(Color.appButton)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 38)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .premiumCard(padding: 16)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = .now
            }
        }
    }

    private var calendarTile: some View {
        VStack(spacing: 1) {
            Text(interview.startAt.formatted(.dateTime.month(.abbreviated))).font(.appSmall)
            Text(interview.startAt.formatted(.dateTime.day())).font(.system(size: 23, weight: .bold))
            Text(interview.startAt.formatted(.dateTime.weekday(.abbreviated))).font(.appSmall)
        }
        .frame(width: 58, height: 66)
        .foregroundStyle(Color.appText)
        .background(Color.appField)
        .clipShape(RoundedRectangle(cornerRadius: 15))
    }

    private var companyAvatar: some View {
        Text(String(interview.company.prefix(1)).uppercased())
            .font(.system(size: 18, weight: .bold))
            .frame(width: 42, height: 42)
            .background(companyColor.opacity(0.2))
            .foregroundStyle(companyColor)
            .clipShape(RoundedRectangle(cornerRadius: 13))
    }

    private var companyColor: Color {
        let colors: [Color] = [.appPrimary, .appGreen, .appYellow, .purple, .cyan, .pink]
        return colors[interview.company.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count]
    }

    private var locationLabel: String {
        if interview.mode == .offline { return interview.location.isEmpty ? L.t("Offline") : interview.location }
        let value = interview.location.lowercased()
        if value.contains("voov") || value.contains("tencent") { return L.t("Tencent Meeting") }
        if value.contains("feishu") || value.contains("lark") { return L.t("Feishu") }
        if value.contains("zoom") { return "Zoom" }
        if value.contains("dingtalk") { return L.t("DingTalk") }
        return interview.location.isEmpty ? L.t("Online") : L.t("Meeting Link")
    }

    private var countdownText: String {
        switch ScheduleLogic.countdown(to: interview.startAt, durationMinutes: interview.durationMinutes, now: now) {
        case .inDays(let value): String(format: L.t("in %d days"), value)
        case .inHours(let value): String(format: L.t("in %d hours"), value)
        case .inMinutes(let value): String(format: L.t("in %d minutes"), value)
        case .started: L.t("In progress")
        case .elapsed: L.t("Ended")
        }
    }

    private var statusTitle: String { interview.status.localizedTitle }
    private var statusTint: Color {
        switch interview.status {
        case .pending: .appPrimary
        case .completed, .awaitingResult: .appYellow
        case .passed, .offer: .appGreen
        case .failed, .withdrawn: .appDanger
        }
    }
}

extension ScheduleView {
    /// Jomi: "帮我看看百度的面试" opens that interview.
    fileprivate func showJomiRequestedInterview() {
        guard let id = JomiCenter.shared.pendingInterviewID else { return }
        JomiCenter.shared.pendingInterviewID = nil
        if let interview = interviews.first(where: { $0.id == id }) { editor = .edit(interview) }
    }
}

private enum ScheduleEditorTarget: Identifiable {
    case new
    case edit(ScheduledInterview)
    var id: String { switch self { case .new: "new"; case .edit(let value): value.id.uuidString } }
}

private struct InterviewEditorView: View {
    @Environment(\.modelContext) private var modelContext
    let target: ScheduleEditorTarget
    let interviews: [ScheduledInterview]
    let knowledgeBases: [KnowledgeBase]
    let onSave: (ScheduledInterview) -> Void
    let onCancel: () -> Void
    let onDelete: (ScheduledInterview) -> Void
    @State private var company: String
    @State private var role: String
    @State private var round: String
    @State private var status: ScheduledInterviewStatus
    @State private var startAt: Date
    @State private var durationMinutes: Int
    @State private var mode: ScheduledInterviewMode
    @State private var location: String
    @State private var selectedKnowledgeBases: Set<UUID>
    @State private var jobDescription: String
    @State private var companyInfo: String
    @State private var notes: String
    @State private var calendarSyncEnabled: Bool
    @State private var showPastConfirmation = false

    init(target: ScheduleEditorTarget, interviews: [ScheduledInterview], knowledgeBases: [KnowledgeBase],
         onSave: @escaping (ScheduledInterview) -> Void, onCancel: @escaping () -> Void,
         onDelete: @escaping (ScheduledInterview) -> Void) {
        self.target = target; self.interviews = interviews; self.knowledgeBases = knowledgeBases
        self.onSave = onSave; self.onCancel = onCancel; self.onDelete = onDelete
        let value: ScheduledInterview? = { if case .edit(let interview) = target { return interview }; return nil }()
        _company = State(initialValue: value?.company ?? "")
        _role = State(initialValue: value?.role ?? "")
        _round = State(initialValue: value?.round ?? L.t("First Round"))
        _status = State(initialValue: value?.status ?? .pending)
        _startAt = State(initialValue: value?.startAt ?? Date.now.addingTimeInterval(86_400))
        _durationMinutes = State(initialValue: value?.durationMinutes ?? 60)
        _mode = State(initialValue: value?.mode ?? .online)
        _location = State(initialValue: value?.location ?? "")
        _selectedKnowledgeBases = State(initialValue: Set(value?.knowledgeBaseIds ?? []))
        _jobDescription = State(initialValue: value?.jobDescription ?? "")
        _companyInfo = State(initialValue: value?.companyInfo ?? "")
        _notes = State(initialValue: value?.notes ?? "")
        _calendarSyncEnabled = State(initialValue: value?.calendarSyncEnabled ?? true)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isEditing ? L.t("Edit Interview") : L.t("New Interview")).font(.appSection)
                Spacer()
                Button(action: onCancel) { Image(systemName: "xmark").frame(width: 32, height: 32).background(Color.appButton).clipShape(Circle()) }
                    .buttonStyle(.plain)
            }
            .padding(24)
            Divider().overlay(Color.appBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    field(L.t("Company *")) { TextField(L.t("Company Name"), text: $company).textFieldStyle(.plain).scheduleInputSurface() }
                    field(L.t("Role *")) { TextField(L.t("Target Role"), text: $role).textFieldStyle(.plain).scheduleInputSurface() }
                    HStack(spacing: 12) {
                        field(L.t("Round")) { TextField(L.t("First Round"), text: $round).textFieldStyle(.plain).scheduleInputSurface() }
                        field(L.t("Status")) {
                            Picker("", selection: $status) { ForEach(ScheduledInterviewStatus.allCases) { Text($0.localizedTitle).tag($0) } }
                                .labelsHidden().pickerStyle(.menu).scheduleInputSurface()
                        }
                    }
                    HStack(spacing: 12) {
                        field(L.t("Date *")) { DatePicker("", selection: $startAt, displayedComponents: .date).labelsHidden().scheduleInputSurface() }
                        field(L.t("Time *")) { DatePicker("", selection: $startAt, displayedComponents: .hourAndMinute).labelsHidden().scheduleInputSurface() }
                    }
                    field(L.t("Duration")) {
                        Picker("", selection: $durationMinutes) { ForEach([30, 45, 60, 90, 120], id: \.self) { Text(String(format: L.t("%d minutes"), $0)).tag($0) } }
                            .labelsHidden().pickerStyle(.menu).scheduleInputSurface()
                    }
                    field(L.t("Mode")) {
                        Picker("", selection: $mode) { Text(L.t("Online")).tag(ScheduledInterviewMode.online); Text(L.t("Offline")).tag(ScheduledInterviewMode.offline) }
                            .pickerStyle(.segmented)
                    }
                    field(mode == .online ? L.t("Meeting Link") : L.t("Address")) {
                        TextField(mode == .online ? "https://" : L.t("Interview Address"), text: $location)
                            .textFieldStyle(.plain).scheduleInputSurface()
                    }
                    if conflict {
                        warning(L.t("Another interview starts within 2 hours. You can still save this one."))
                    }
                    if isNew && startAt < .now {
                        warning(L.t("This time has already passed. Save anyway?"))
                    }
                    if !knowledgeBases.isEmpty {
                        field(L.t("Linked Knowledge Bases")) {
                            FlowLayout(spacing: 7) {
                                ForEach(knowledgeBases) { base in
                                    Button {
                                        if selectedKnowledgeBases.contains(base.id) { selectedKnowledgeBases.remove(base.id) }
                                        else { selectedKnowledgeBases.insert(base.id) }
                                    } label: {
                                        Label(base.name, systemImage: selectedKnowledgeBases.contains(base.id) ? "checkmark.circle.fill" : "circle")
                                    }
                                    .buttonStyle(AppButtonStyle(kind: selectedKnowledgeBases.contains(base.id) ? .primary : .secondary))
                                }
                            }
                        }
                    }
                    textArea(L.t("Job Description"), text: $jobDescription, minHeight: 120)
                    textArea(L.t("Company Introduction"), text: $companyInfo, minHeight: 90)
                    textArea(L.t("Notes"), text: $notes, minHeight: 90)
                    Toggle(isOn: $calendarSyncEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.t("Sync to System Calendar")).font(.appBodyMedium)
                            Text(L.t("Adds reminders 1 day and 1 hour before.")).font(.appSmall).foregroundStyle(Color.appMuted)
                        }
                    }
                    .toggleStyle(.switch)
                }
                .padding(24)
            }
            Divider().overlay(Color.appBorder)
            HStack {
                if case .edit(let interview) = target {
                    Button(L.t("Delete"), role: .destructive) { onDelete(interview) }.buttonStyle(AppButtonStyle(kind: .ghost))
                }
                Spacer()
                Button(L.t("Cancel"), action: onCancel).buttonStyle(AppButtonStyle(kind: .secondary))
                Button(L.t("Save")) {
                    if isNew && startAt < .now { showPastConfirmation = true } else { save() }
                }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .disabled(!isValid)
            }
            .padding(18)
        }
        .alert(L.t("This time has already passed"), isPresented: $showPastConfirmation) {
            Button(L.t("Cancel"), role: .cancel) {}
            Button(L.t("Save Anyway"), action: save)
        } message: { Text(L.t("Are you sure you want to add this interview?")) }
    }

    private var isNew: Bool { if case .new = target { true } else { false } }
    private var isEditing: Bool { !isNew }
    private var editingID: UUID? { if case .edit(let value) = target { value.id } else { nil } }
    private var isValid: Bool { !company.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var conflict: Bool { ScheduleLogic.hasConflict(start: startAt, excluding: editingID, interviews: interviews) }

    private func save() {
        let interview: ScheduledInterview
        if case .edit(let value) = target { interview = value }
        else {
            interview = ScheduledInterview(company: company, role: role, startAt: startAt)
            modelContext.insert(interview)
        }
        interview.company = company.trimmingCharacters(in: .whitespacesAndNewlines)
        interview.role = role.trimmingCharacters(in: .whitespacesAndNewlines)
        interview.round = round; interview.status = status; interview.startAt = startAt
        interview.durationMinutes = durationMinutes; interview.mode = mode; interview.location = location
        interview.knowledgeBaseIds = Array(selectedKnowledgeBases); interview.jobDescription = jobDescription
        interview.companyInfo = companyInfo; interview.notes = notes
        interview.calendarSyncEnabled = calendarSyncEnabled; interview.updatedAt = .now
        onSave(interview)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) { Text(title).font(.appCaptionMedium); content() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func textArea(_ title: String, text: Binding<String>, minHeight: CGFloat) -> some View {
        field(title) {
            TextEditor(text: text).font(.appBody).scrollContentBackground(.hidden).padding(10)
                .frame(minHeight: minHeight).background(Color.appField)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.input))
                .overlay(RoundedRectangle(cornerRadius: AppRadius.input).stroke(Color.appBorder, lineWidth: 1))
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.appSmall).foregroundStyle(Color.appYellow)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.appYellow.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal: proposal, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(proposal: ProposedViewSize(width: bounds.width, height: bounds.height), subviews: subviews)
        for (index, point) in result.points.enumerated() { subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified) }
    }
    private func layout(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        let width = proposal.width ?? 480; var x: CGFloat = 0; var y: CGFloat = 0; var rowHeight: CGFloat = 0; var points: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width && x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y)); x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width, height: y + rowHeight), points)
    }
}

extension ScheduledInterviewStatus {
    var localizedTitle: String {
        switch self {
        case .pending: L.t("Pending")
        case .completed: L.t("Completed")
        case .awaitingResult: L.t("Awaiting Result")
        case .passed: L.t("Passed")
        case .failed: L.t("Failed")
        case .offer: L.t("Offer")
        case .withdrawn: L.t("Withdrawn")
        }
    }
}

private extension View {
    func scheduleInputSurface() -> some View {
        self
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.appField)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.appBorder, lineWidth: 1)
            }
    }
}
