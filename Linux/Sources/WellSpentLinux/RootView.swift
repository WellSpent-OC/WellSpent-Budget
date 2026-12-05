import Foundation
import Observation
import SwiftCrossUI
import WellSpentAppCore
import WellSpentCrypto
import WellSpentModel
import WellSpentExtensionKitLinux
#if canImport(WellSpentPropertiesLinux)
import WellSpentPropertiesLinux
#endif

#if canImport(WellSpentPropertiesLinux)
/// Properties' one feed, made again when signing in or out gives the window
/// another AppModel, so Houses and the NOI section read that person's groups.
@MainActor
final class OpenProperties {
    private var made: (model: ObjectIdentifier, properties: PropertiesLinux)?

    func properties(for model: AppModel) -> PropertiesLinux {
        if let made, made.model == ObjectIdentifier(model) { return made.properties }
        // A PriceLabs key goes in the desktop keyring, so it outlasts the app.
        // With no keyring answering, nil: it's kept in memory, as before.
        let secrets = KeyringSecretStore.reachable(service: LinuxSetup.environment.keychainService + ".extensions")
        let properties = PropertiesLinux(host: AppExtensionHost(model: model), secrets: secrets,
                                         offersPriceLabs: LinuxSetup.features().isPriceLabsEnabled)
        made = (ObjectIdentifier(model), properties)
        return properties
    }
}
#endif

/// The window, drawn from MainScreen: groups and budgets on the left, the
/// chosen budget, a group's page or an invite link's page on the right, and
/// the sheets over them. The rules and words are the Mac's, from the shared
/// code. This is layout only.
struct RootView: View {
    var workspace: Workspace
    @State var screen: MainScreen
    @State var showingAccount = false
    /// Choose a plan, from the plan card's See Plans.
    @State var showingPlans = false
    /// Pick what stays open, while it shows.
    @State var picking: PickOpenScreen?
    /// The locked group Choose a plan was opened to pay for, from its lock card.
    @State var payingFor: GroupID?
    /// The sheet a menu or a button asked for.
    @State var sheet: MainScreen.Action?
    /// The Add sheet, and an entry opened to change, move or delete.
    @State var entrySheets = EntrySheets()
    /// A budget's repeats, or one of them, while that sheet shows.
    @State var repeats: RepeatsSheet?
    /// The people on the group's page, while one shows.
    @State var openPage = OpenGroupPage()
    @State var warTable: WarTableScreen
    @State var activeExtension: ActiveExtension = .budgets
    @State var isWarTableInstalled = false
    @State var isPropertiesInstalled = false
    #if canImport(WellSpentPropertiesLinux)
    /// Properties' screens on one feed: Houses on the rail, and a group's NOI
    /// section on the Budget tab.
    @State var openProperties = OpenProperties()
    private var properties: PropertiesLinux { openProperties.properties(for: workspace.model) }
    #endif

    private var isWarTableActive: Bool {
        workspace.features.isWarTableEnabled &&
            (isWarTableInstalled || (warTable.snapshot?.installation.isEnabled ?? false))
    }

    /// On when the flag allows it and this person turned it on, on this device.
    private var isPropertiesActive: Bool {
        workspace.features.isPropertiesEnabled &&
            (isPropertiesInstalled || workspace.extensionSwitches.isOn(PropertiesRegistration.id))
    }

    init(workspace: Workspace, screen: MainScreen, warTable: WarTableScreen) {
        self.workspace = workspace
        _screen = State(wrappedValue: screen)
        _warTable = State(wrappedValue: warTable)
    }

    private var model: AppModel { workspace.model }
    private var sync: SyncCoordinator { workspace.sync }

    var body: some View {
        // Read here, so a change to any of them redraws the window: a binding's
        // getter runs outside the redraw's tracking. The alert's buttons keep
        // these copies too, because GTK closes the alert, which clears the
        // question, before the button's action runs.
        let pendingDelete = screen.pendingDelete
        let importing = model.pendingImport != nil
        let problem = model.errorMessage
        let invitation = screen.invitation
        let openGroup = screen.openGroup
        let people = openPage.screen(for: openGroup, sync: sync)
        let pick = picking
        let adding = entrySheets.isAdding
        let openedEntry = entrySheets.opened
        let requested = model.entrySheetRequest
        #if DEBUG
        let _ = DebugCounts.drew(workspace)
        #endif
        VStack(spacing: 0) {
            if workspace.environment == .staging {
                StagingBanner()
            }
            HStack(alignment: .center) {
                Text("WELLSPENT")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Palette.goldLight)
                Spacer()
                Text(Titlebar.subtitle(openGroup: screen.openGroup?.name))
                    .font(.system(size: 11))
                    .foregroundColor(Palette.sidebarHeader)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Palette.titlebarBackground)

            if workspace.features.areExtensionsEnabled {
                HStack(spacing: 0) {
                    ActivityRailView(
                        active: $activeExtension,
                        isPropertiesInstalled: isPropertiesActive,
                        isWarTableInstalled: isWarTableActive,
                        showsSync: screen.showsSync,
                        syncTitle: screen.syncTitle,
                        syncHelp: screen.syncHelp,
                        isSyncing: screen.syncShowsProgress,
                        isBusy: screen.isBusy,
                        syncNow: { Task { await screen.syncNow() } },
                        accountTitle: screen.accountTitle,
                        accountHelp: screen.accountHelp,
                        openAccount: { showingAccount = true }
                    )
                    Palette.railBorder.frame(width: 1)
                    switch activeExtension {
                    case .budgets:
                        budgetSplitView(invitation: invitation, openGroup: openGroup, people: people)
                    case .properties:
                        if isPropertiesActive {
                            #if canImport(WellSpentPropertiesLinux)
                            HousesTab(properties: properties, lockedPage: lockedHouse)
                            #else
                            HousesView(
                                openCatalog: { activeExtension = .catalog },
                                turnOff: {
                                    setProperties(on: false)
                                    activeExtension = .budgets
                                }
                            )
                            #endif
                        } else {
                            budgetSplitView(invitation: invitation, openGroup: openGroup, people: people)
                        }
                    case .warTable:
                        if workspace.features.isWarTableEnabled {
                            WarTableView(screen: warTable, openAccount: { showingAccount = true })
                        } else {
                            budgetSplitView(invitation: invitation, openGroup: openGroup, people: people)
                        }
                    case .catalog:
                        ExtensionsCatalogView(
                            isWarTableEnabled: isWarTableActive,
                            isWarTableAvailable: workspace.features.isWarTableEnabled,
                            isPropertiesEnabled: isPropertiesActive,
                            isPropertiesAvailable: workspace.features.isPropertiesEnabled,
                            plannedExtensions: workspace.features.plannedExtensions,
                            installWarTable: {
                                isWarTableInstalled = true
                                activeExtension = .warTable
                                Task { await warTable.enable() }
                            },
                            openWarTable: {
                                activeExtension = .warTable
                            },
                            turnOnProperties: {
                                setProperties(on: true)
                                activeExtension = .properties
                            },
                            openProperties: {
                                activeExtension = .properties
                            },
                            turnOffProperties: {
                                setProperties(on: false)
                            }
                        )
                    }
                }
            } else {
                budgetSplitView(invitation: invitation, openGroup: openGroup, people: people)
            }
        }
        .sheet(isPresented: $showingAccount) {
            AccountView(sync: sync, plans: workspace.plans, openNames: workspace.planOpenNames,
                        isPresented: $showingAccount,
                        seePlans: {
                            // One sheet at a time: the account closes, then the plans open.
                            showingAccount = false
                            afterSheetCloses { showingPlans = true }
                        },
                        changeWhatStaysOpen: {
                            showingAccount = false
                            afterSheetCloses(openPick)
                        })
                .tabMovesFocus()
        }
        .sheet(isPresented: Binding(get: { pick != nil }, set: { if !$0 { picking = nil } })) {
            if let pick {
                PickOpenView(screen: pick, plans: workspace.plans, close: { picking = nil })
                    .tabMovesFocus()
            }
        }
        .sheet(isPresented: $showingPlans) {
            PlanChoicesView(answer: workspace.plans.answer,
                            buyingIsOpen: workspace.features.isPurchasingEnabled,
                            checkout: { product in
                                // Paid on the website, so the group waits for
                                // the plan to reach the server, then opens.
                                if let payingFor { workspace.plans.payForGroupLater(payingFor.uuid) }
                                WebLink.open(PlanLinks.checkout(product.tier, product.period).absoluteString)
                                closePlans()
                            },
                            emailUs: { WebLink.open(PlanLinks.emailUs.absoluteString) },
                            close: closePlans)
                .tabMovesFocus()
        }
        .sheet(isPresented: Binding(get: { sheet != nil }, set: { if !$0 { sheet = nil } })) {
            if let sheet {
                sheetView(sheet)
                    .tabMovesFocus()
            }
        }
        .sheet(isPresented: Binding(get: { adding }, set: { entrySheets.isAdding = $0 })) {
            EntryEditorView(model: model, close: { entrySheets.isAdding = false })
                .tabMovesFocus()
        }
        .sheet(isPresented: Binding(get: { openedEntry != nil }, set: { if !$0 { entrySheets.opened = nil } })) {
            if let openedEntry {
                EntryEditorView(editor: openedEntry, close: { entrySheets.opened = nil })
                    .tabMovesFocus()
            }
        }
        // The sheet an extension asked for, such as Properties' Add on a house
        // bill, from any tab, as on the Mac.
        .sheet(isPresented: Binding(get: { requested != nil },
                                    set: { if !$0 { model.entrySheetRequest = nil } })) {
            if let requested {
                EntryEditorView(model: model, request: requested, close: { model.entrySheetRequest = nil })
                    .tabMovesFocus()
            }
        }
        .sheet(isPresented: Binding(get: { repeats != nil }, set: { if !$0 { repeats = nil } })) {
            switch repeats {
            case .list(let budget):
                RepeatsListView(budget: budget, model: model,
                                open: { repeats = .rule($0, from: budget) }, close: { repeats = nil })
                    .tabMovesFocus()
            case .rule(let editor, let budget):
                RepeatRuleView(editor: editor, close: { repeats = .list(budget) })
                    .tabMovesFocus()
            case nil:
                EmptyView()
            }
        }
        .sheet(isPresented: Binding(get: { importing },
                                    set: { if !$0 { model.cancelImport() } })) {
            ImportReviewView(model: model)
                .tabMovesFocus()
        }
        // Signed out without asking, by the server: the sign-in opens with the
        // reason.
        .onAppear { if sync.signInPrompt != nil { showingAccount = true } }
        .onChange(of: sync.signInPrompt) {
            if sync.signInPrompt != nil { showingAccount = true }
        }
        // A change refused past the plan, such as a house past it, asks once
        // for Choose a plan, as on the Mac (PROP-58). A group made here past
        // the plan doesn't: it stays here behind its notice (PLAN-18).
        .onChange(of: sync.planSheet) {
            guard sync.planSheet != nil else { return }
            sync.planSheetShown()
            showingPlans = true
        }
        .alert(question(pendingDelete), isPresented: Binding(get: { pendingDelete != nil },
                                                                   set: { if !$0 { screen.keepIt() } })) {
            // Cancel first: GTK focuses the first button, so Return keeps it.
            Button(MainScreen.Words.cancel) { screen.keepIt() }
            Button(pendingDelete?.confirmLabel ?? "Delete") {
                if let pendingDelete { screen.confirm(pendingDelete) }
            }
        }
        .alert(Binding(get: { problem.map { "Something went wrong: \($0)" } },
                       set: { if $0 == nil { model.dismissError() } })) {
            Button("OK") { model.dismissError() }
        }
    }

    private func budgetSplitView(invitation: JoinScreen?, openGroup: BudgetGroup?, people: MembersScreen?) -> some View {
        NavigationSplitView {
            SidebarView(screen: screen, perform: perform, locks: workspace.planLocks,
                        held: { workspace.heldScreen(group: $0, device: .computer) },
                        showsAccountInFooter: !workspace.features.areExtensionsEnabled,
                        showingAccount: $showingAccount)
        } detail: {
            if let invitation {
                InvitationPageView(screen: invitation, main: screen, openAccount: { showingAccount = true })
            } else if let openGroup, let locked = workspace.lockedScreen(group: openGroup.id) {
                LockedCardView(screen: locked) { lockedAction($0, group: openGroup.id) }
            } else if let openGroup, let people {
                GroupPageView(screen: people, group: openGroup, main: screen, sync: sync,
                              invite: { sheet = .share(openGroup) }, extensionSection: extensionSection(openGroup),
                              held: workspace.heldScreen(group: openGroup.id, device: .computer),
                              seePlans: { showingPlans = true })
            } else {
                detail
            }
        }
    }

    /// What an extension adds to a group's page, below its money: Properties'
    /// NOI section while Properties is on.
    private func extensionSection(_ group: BudgetGroup) -> AnyView? {
        #if canImport(WellSpentPropertiesLinux)
        guard isPropertiesActive else { return nil }
        return AnyView(NOISectionLinux(properties: properties, groupID: group.id.uuid.uuidString, wheel: extensionWheel))
        #else
        return nil
        #endif
    }

    /// GTK's alert has a title and no message, so the two go together. The
    /// message comes from MainScreen, which words a leave at View differently.
    private func question(_ pending: PendingDelete?) -> String {
        guard let pending else { return "" }
        return "\(pending.title)\n\n\(screen.message(for: pending))"
    }

    @ViewBuilder
    private var detail: some View {
        switch screen.detail {
        case .budget(let summary) where workspace.lockedScreen(group: summary.budget.groupID) != nil:
            if let locked = workspace.lockedScreen(group: summary.budget.groupID) {
                LockedCardView(screen: locked) { lockedAction($0, group: summary.budget.groupID) }
            }
        case .budget(let summary):
            BudgetDetailView(screen: BudgetScreen(summary: summary, model: model, me: sync.userID),
                             model: model, menu: screen.budgetMenu(summary.budget), perform: perform,
                             addEntry: { entrySheets.isAdding = true }, openEntry: open(entry:),
                             openRepeats: { repeats = .list(summary.budget) })
        case .noBudgets:
            ContentUnavailableView {
                Text(MainScreen.Words.noBudgetsTitle)
            } description: {
                Text(MainScreen.Words.noBudgetsText)
            } actions: {
                Button(screen.addButton.title) { perform(screen.addButton.action) }
            }
        case .noneSelected:
            ContentUnavailableView {
                Text(MainScreen.Words.noneSelectedTitle)
            } description: {
                Text(MainScreen.Words.noneSelectedText)
            }
        }
    }

    /// A locked house's card, in place of its page in Houses (PROP-61). Nil
    /// for an open house. The Mac's host draws the same.
    private func lockedHouse(_ record: String) -> AnyView? {
        workspace.lockedScreen(property: record).map { locked in
            AnyView(LockedCardView(screen: locked) { action in
                switch action {
                case .switchWhichIsOpen, .changeWhatsOpen: openPick()
                case .seePlans, .payForThisGroup: showingPlans = true
                }
            })
        }
    }

    /// A lock card's buttons. Pay for This Group opens Choose a plan, which on
    /// Linux continues on the website.
    private func lockedAction(_ action: LockedScreen.Action, group: GroupID) {
        switch action {
        case .switchWhichIsOpen, .changeWhatsOpen: openPick()
        case .seePlans: showingPlans = true
        case .payForThisGroup:
            payingFor = group
            showingPlans = true
        }
    }

    private func closePlans() {
        showingPlans = false
        payingFor = nil
    }

    private func openPick() {
        picking = workspace.pickScreen()
    }

    /// SwiftCrossUI shows one sheet at a time, so the next one opens a moment
    /// after the last closes.
    private func afterSheetCloses(_ open: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            open()
        }
    }

    /// Turns Properties on or off for this person on this device, and gives
    /// the app's own screens what it adds, such as a bill's House row, at
    /// once rather than at the next launch.
    private func setProperties(on: Bool) {
        isPropertiesInstalled = on
        workspace.extensionSwitches.set(PropertiesRegistration.id, on: on)
        workspace.installExtensionSlots()
    }

    /// A click on a row opens it. The editor is made here, once, because
    /// opening it is what marks its note seen.
    private func open(entry id: RecordID) {
        entrySheets.opened = EntryEditor(model: model, entry: id)
    }

    /// A delete or a leave asks first. People… opens the group's page, and
    /// anything else opens its sheet.
    private func perform(_ action: MainScreen.Action) {
        activeExtension = .budgets
        if action.asksFirst {
            screen.ask(action)
        } else if case .people(let group) = action {
            screen.openPage(of: group.id)
        } else {
            sheet = action
        }
    }

    private func closeSheet() { sheet = nil }

    @ViewBuilder
    private func sheetView(_ action: MainScreen.Action) -> some View {
        switch action {
        case .newBudget(let group):
            BudgetEditorView(editor: BudgetEditor(model: model, group: group, groups: screen.groupsForNewBudget),
                             close: closeSheet)
        case .editBudget(let budget):
            BudgetEditorView(editor: BudgetEditor(model: model, editing: budget), close: closeSheet)
        case .newGroup:
            GroupEditorView(editor: GroupEditor(model: model), close: closeSheet)
        case .renameGroup(let group):
            GroupEditorView(editor: GroupEditor(model: model, renaming: group), close: closeSheet)
        case .share(let group):
            ShareView(screen: EmailInviteScreen(actions: sync, group: group.id, groupName: group.name), close: closeSheet)
        case .join:
            JoinView(screen: JoinScreen(actions: sync), close: closeSheet, openAccount: {
                // One sheet at a time: the join closes, then the account opens.
                sheet = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    showingAccount = true
                }
            })
        case .people, .deleteBudget, .deleteGroup:
            EmptyView()
        }
    }
}

/// Whether the Add sheet shows, and which entry is open to change. Observable,
/// so closing a sheet reaches the window as one change: with the save, two
/// draws. A plain @State drew the window again for the close, four in all.
@MainActor @Observable
final class EntrySheets {
    var isAdding = false
    var opened: EntryEditor?
}

/// Across the top of every staging window, so a test build is never mistaken
/// for the real app. A live build has none.
struct StagingBanner: View {
    var body: some View {
        HStack {
            Spacer()
            Text("STAGING")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
            Spacer()
        }
        .padding(.vertical, 4)
        .background(Color.orange)
    }
}

// MARK: - Sidebar

/// One line of the sidebar. A flat list, because each group's name is a row
/// of its own above its budgets: clicking it opens the group's page.
enum SidebarRow: Identifiable {
    case group(MainScreen.Section)
    case budget(BudgetSummary)
    case note(String)

    var id: String {
        switch self {
        case .group(let section): "group:\(section.id.uuid)"
        case .budget(let summary): "budget:\(summary.budget.id.uuid)"
        case .note(let text): "note:\(text)"
        }
    }
}

/// The groups and their budgets, drawn by hand rather than as a GTK list,
/// whose highlight would cover each budget's fill. Each budget's row and each
/// group's name is a plain button, as on the Mac, so Tab reaches it, and Space
/// or Return opens it as a click does. The open budget's row is outlined, and
/// a group's name is marked while its page shows.
struct SidebarView: View {
    var screen: MainScreen
    var perform: (MainScreen.Action) -> Void
    /// What the plan locks, for "Locked" beside a group's name (LOCK-03).
    var locks = PlanLocks(nil)
    /// A group the free plan kept on this computer, for its marker under its
    /// name (PLAN-18). Nil for a group the server has.
    var held: (GroupID) -> HeldGroupScreen? = { _ in nil }
    /// True when the activity rail is hidden, so the footer carries Sign in
    /// and Sync instead.
    var showsAccountInFooter: Bool = false
    @Binding var showingAccount: Bool

    var rows: [SidebarRow] {
        var rows: [SidebarRow] = []
        for section in screen.sections {
            rows.append(.group(section))
            if let note = section.note { rows.append(.note(note)) }
            rows += section.budgets.map(SidebarRow.budget)
        }
        if let note = screen.waitingNote { rows.append(.note(note)) }
        return rows
    }

    var body: some View {
        // Read here, so opening a budget or a page elsewhere redraws the
        // outline and the group's mark.
        _ = screen.selectedBudget
        _ = screen.openGroup
        _ = screen.sections
        return VStack(spacing: 0) {
            // The rows at the top and the footer at the bottom, as on the Mac.
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(screen.incomingInvitations) { invitation in
                        IncomingInvitationRow(invitation: invitation, main: screen)
                    }
                    ForEach(rows) { row in
                        rowView(row)
                    }
                }
                .padding(8)
            }
            Palette.sidebarDivider.frame(height: 1)
            addMenu
            Palette.sidebarDivider.frame(height: 1)
            footer
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 180, maxWidth: 220, maxHeight: .infinity)
        .background(Palette.sidebarDark)
    }

    @ViewBuilder
    private func rowView(_ row: SidebarRow) -> some View {
        switch row {
        case .group(let section):
            groupRow(section)
        case .budget(let summary):
            // A button, not a tap, so the keyboard reaches the row. The plain
            // style adds no padding or background, so the row looks the same.
            // No row is outlined while a group's page or an invitation shows,
            // since no budget is picked then.
            Button(action: { screen.selectedBudget = summary.budget.id }) {
                BudgetRow(summary: summary, isPicked: screen.selectedBudget == summary.budget.id)
            }
            // How much is used, and whether it's the open one, as the Mac's
            // row tells VoiceOver. Before the style, which wraps the button.
            .accessibility(value: RowFill(summary).spokenValue,
                           selected: screen.selectedBudget == summary.budget.id)
            .buttonStyle(.plain)
        case .note(let text):
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(Palette.muted)
        }
    }

    /// A group's name, marked while its page is open, then its menu.
    @ViewBuilder
    private func groupRow(_ section: MainScreen.Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if section.id != screen.sections.first?.id {
                Palette.sidebarDivider
                    .frame(height: 1)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
            }
            HStack {
                // One arrow in front of the name, as a folder in a file
                // manager: down while the budgets show, right while hidden.
                // It hides or shows them, and no page opens or closes
                // (PAGE-05). Named by its tooltip too, as on the Mac.
                Button(section.isCollapsed ? "▸" : "▾") { screen.toggle(section.id) }
                    .accessibility(label: section.toggleHelp)
                    .help(section.toggleHelp)
                    .buttonStyle(.plain)
                // The name opens the group's page (PAGE-01). A screen reader
                // and the UI tests know the button by the name itself.
                Button(action: { screen.openPage(of: section.id) }) {
                    HStack {
                        Text(section.title.uppercased())
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(Palette.sidebarHeader)
                            // The whole name, never wrapped to make room for Locked.
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4)
                                .fill(section.isPageOpen ? Palette.railButtonActive : Color.clear))
                        if isLocked(section) {
                            Text(PlanLocks.mark)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(Palette.muted)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: Self.widestLine)
                }
                // Before the style, which wraps the button in a widget of its own.
                // Named by the group alone, with Locked as its value, so the
                // mark doesn't change the name a screen reader or a test knows.
                .accessibility(label: section.title.uppercased(),
                               value: isLocked(section) ? PlanLocks.mark : held(section.id)?.marker ?? "",
                               selected: section.isPageOpen)
                .buttonStyle(.plain)
                // GTK has no right-click menu here, so each group has a button
                // that opens the menu the Mac shows on a right-click.
                Menu("⋯") {
                    menuItems(screen.groupMenu(section.group))
                }
            }
            // A group the free plan kept here says so on a line of its own
            // under its name, never wrapped, so the row above keeps its shape
            // (PLAN-18). The name's button carries it as its value too.
            if !isLocked(section), let marker = held(section.id)?.marker {
                Text(marker)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Palette.muted)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, Self.markerIndent)
            }
        }
    }

    /// How far the line under a group's name sits in from the row's edge, so
    /// it starts under the name's first letter: past the arrow and the gap,
    /// and the name's own padding.
    private static let markerIndent = 21

    private func isLocked(_ section: MainScreen.Section) -> Bool {
        locks.isLocked(group: section.id.uuid)
    }

    /// How wide the button with a group's name may grow. SwiftCrossUI 0.10.0's
    /// Button turns its label's width into a whole number. A stack first asks
    /// each part how wide it would grow with no limit, and the Spacer's answer
    /// has no end, which crashes the app. This limit is far wider than any
    /// sidebar, so the line is laid out as before.
    private static let widestLine: Double = 10_000

    /// A menu's parts, with a divider between each.
    @ViewBuilder
    private func menuItems(_ parts: [[MainScreen.MenuItem]]) -> some View {
        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
            if index > 0 {
                Divider()
            }
            ForEach(part) { item in
                Button(item.title) { perform(item.action) }
            }
        }
    }

    /// Like Add List in Reminders: the common action is the button, the
    /// rarer ones are in its menu.
    private var addMenu: some View {
        // Beside a Spacer, SwiftCrossUI squeezes Add Budget until its words
        // wrap, and the narrower sidebar then breaks Sync below into "Syn-"
        // and "c". Kept at its own width, both fit.
        HStack {
            Button(screen.addButton.title) { perform(screen.addButton.action) }
                .fixedSize()
            Menu("More") {
                ForEach(screen.addMenu) { item in
                    Button(item.title) { perform(item.action) }
                }
            }
            Spacer()
        }
        .padding(8)
    }

    /// Whether budgets go through the server or stay on this computer. Sign
    /// in (or Account) and Sync live on the activity rail; without the rail,
    /// which the extensions flag hides, they sit here, so a person can always
    /// sign in (ACCT-01).
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(screen.footer)
                .font(.system(size: 11))
                .foregroundColor(Palette.muted)
            if showsAccountInFooter {
                HStack {
                    // A sync doesn't turn Account off (#199): only signing
                    // in, making an account or a new password does.
                    Button(screen.accountTitle) { showingAccount = true }
                        .help(screen.accountHelp)
                        .disabled(!screen.accountCanBePressed)
                    if screen.showsSync {
                        if screen.syncShowsProgress {
                            ProgressView().frame(width: 16, height: 16)
                        }
                        // Greyed with the spinner beside it while a sync runs,
                        // so its label stays "Sync" and it keeps its width.
                        Button(screen.syncButtonTitle) { Task { await screen.syncNow() } }
                            .fixedSize()
                            .help(screen.syncHelp)
                            .disabled(screen.isBusy)
                    }
                }
            }
            if let failure = screen.syncFailure {
                Text(failure)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.warning)
            }
        }
        .padding(10)
    }
}

// MARK: - Budget

/// Draws BudgetScreen: the chosen budget's name and actions, its wheel, and
/// its entries.
struct BudgetDetailView: View {
    let screen: BudgetScreen
    var model: AppModel
    let menu: [[MainScreen.MenuItem]]
    var perform: (MainScreen.Action) -> Void
    var addEntry: () -> Void
    /// A click on a row: opens the entry to change, move or delete it.
    var openEntry: (RecordID) -> Void
    /// The count line's "2 repeats": opens the short list (REPEAT-12).
    var openRepeats: () -> Void
    @Environment(\.chooseFile) var chooseFile

    private typealias Words = BudgetScreen.Words

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text(screen.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Palette.ink)
                Spacer()
                if screen.mayAdd {
                    Button(Words.importStatement) {
                        Task {
                            if let url = await chooseFile(title: Words.importStatement) {
                                model.prepareImport(from: url)
                            }
                        }
                    }
                    Button(Words.add) { addEntry() }.newEntryShortcut()
                }
                ForEach(menu.flatMap { $0 }) { item in
                    Button(item.title) { perform(item.action) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Palette.line.frame(height: 1)
            if let undo = screen.undo {
                HStack(spacing: 10) {
                    Text(undo.message).font(.system(size: 12))
                    Spacer()
                    Button(undo.button) { model.undoDelete() }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Palette.sidebar)
                Palette.line.frame(height: 1)
            }
            BudgetWheelPanel(screen: screen, editBudget: { perform(.editBudget(screen.summary.budget)) },
                             openRepeats: openRepeats)
                .padding(20)
            Palette.line.frame(height: 1)
            EntryColumns(showsAddedBy: screen.showsAddedBy)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
            Palette.line.frame(height: 1)
            if screen.rows.isEmpty {
                Text(Words.empty)
                    .foregroundColor(Palette.muted)
                    .padding(20)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(screen.rows.enumerated()), id: \.element.id) { index, row in
                            Button(action: { openEntry(row.id) }) {
                                EntryRow(row: row, showsAddedBy: screen.showsAddedBy)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: Self.widestRow)
                                    .background(RoundedRectangle(cornerRadius: 5)
                                        .fill(index.isMultiple(of: 2) ? Color.clear : Palette.ground))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundColor(Palette.ink)
        .background(Palette.surface)
    }

    /// How wide a row's button may grow. As in the sidebar, SwiftCrossUI
    /// 0.10.0's Button needs a finite width for a label holding a Spacer, and
    /// this is far wider than any window.
    private static let widestRow: Double = 10_000
}

struct EntryRow: View {
    let row: BudgetScreen.Row
    let showsAddedBy: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(BudgetScreen.shortDate(row.date))
                .font(.money(12, weight: .regular))
                .foregroundColor(Palette.muted)
                .frame(width: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.merchant).font(.system(size: 13))
                if !row.note.isEmpty {
                    Text(row.note)
                        .font(.system(size: 11))
                        .foregroundColor(Palette.muted)
                }
                // This computer's last change to it didn't go through, until
                // it is opened.
                if let notice = row.notice {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundColor(Palette.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsAddedBy {
                Text(row.addedBy)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.muted)
                    .frame(width: 90, alignment: .leading)
            }
            Text(row.source)
                .font(.system(size: 11))
                .foregroundColor(Palette.muted)
                .frame(width: 70, alignment: .leading)
            Text(row.amount)
                .font(.money(12))
                .frame(width: 90, alignment: .trailing)
        }
    }
}

/// Keep headings and rows on the same fixed columns; the description takes
/// the remaining width. The author appears only on a shared budget.
private struct EntryColumns: View {
    let showsAddedBy: Bool
    private typealias Words = BudgetScreen.Words

    var body: some View {
        HStack(spacing: 12) {
            Text(Words.date).frame(width: 70, alignment: .leading)
            Text(Words.description).frame(maxWidth: .infinity, alignment: .leading)
            if showsAddedBy {
                Text(Words.addedBy).frame(width: 90, alignment: .leading)
            }
            Text(Words.source).frame(width: 70, alignment: .leading)
            Text(Words.amount).frame(width: 90, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(Palette.muted)
    }
}
