import AppKit

/// Settings > Spaces and Profiles with profiles (#611; design/profiles): the Spaces with a picker each once there are
/// two profiles, the Archive, then the profiles, one of which can be open, and New Profile. Only for an engine that
/// offers profiles; else the pane is as before (`offeredProfiles`).
///
/// The pane shows what `SettingsProfiles` reports and rebuilds when that changes. Text being typed and the keyboard
/// focus stay.
extension SettingsWindowController {
  static let headerNote = "Change a Space\u{2019}s name, icon and theme from its header in the sidebar."
  /// The pane of an engine without profiles: one set of sign-ins.
  static let sharedSpacesNote = "A Space is a set of tabs. All your Spaces share your sign-ins. " + headerNote
  static let oneProfileSpacesNote = "A Space is a set of tabs. Yours all use one profile. " + headerNote
  static let onlySpaceNote = "A Space is a set of tabs. Yours uses one profile. " + headerNote
  static let profileSpacesNote = "Spaces with the same profile share sign-ins. " + headerNote
  static let profilesNote = "A profile is who you are to websites: sign-ins, history, extensions and Favorites."
  static let oneProfileNote = profilesNote + " One is enough, unless you have a second account."
  static let newProfileNote = "For a second account, such as work mail. It starts empty: no sign-ins, extensions "
    + "or Favorites."
  static let defaultProfileNote = "The default profile can\u{2019}t be deleted. New Spaces start with it."
  static let newProfileTitle = "New Profile"
  static let pickerWidth: CGFloat = 208

  /// What the pane shows; it rebuilds only when this changes.
  struct ProfilesPaneState: Equatable {
    var spaces: [SettingsSpaceSummary]
    var profiles: [SettingsProfile]
    var expanded: String?
    var isNaming: Bool
    /// What the pickers show while a question is open.
    var picked: [SpaceID: String]
  }

  /// The profiles, when there is something to show.
  var offeredProfiles: (any SettingsProfiles)? { services.profiles.flatMap { $0.isOffered ? $0 : nil } }

  // MARK: Following

  func observeProfiles() {
    guard profilesObservation == nil, let profiles = offeredProfiles else { return }
    profilesObservation = profiles.observe { [weak self] in self?.scheduleProfilesRefresh() }
  }

  /// Rebuilds the pane once the current click or menu is over: a view that goes while the mouse is down on it loses the
  /// click. Several changes in a row rebuild it once.
  func scheduleProfilesRefresh() {
    guard !isProfilesRefreshScheduled else { return }
    isProfilesRefreshScheduled = true
    RunLoop.main.perform(inModes: [.default]) { [weak self] in
      MainActor.assumeIsolated {
        self?.isProfilesRefreshScheduled = false
        self?.refreshProfilesPane()
      }
    }
  }

  /// The window closed: leaving the name field, no question, nothing open next time.
  func stopObservingProfiles() {
    leaveProfiles()
    profilesObservation?.cancel()
    profilesObservation = nil
    profileSheet?.dismiss()
    profileSheet = nil
    pickedProfiles = [:]
  }

  /// The pane goes: the name counts as left, a new profile that was not made is dropped, the open one closes.
  func leaveProfiles() {
    guard expandedProfileID != nil || isNamingProfile else { return }
    commitProfileName()
    expandedProfileID = nil
    isNamingProfile = false
    refreshProfilesPane()
  }

  private func currentProfilesState(_ service: any SettingsProfiles) -> ProfilesPaneState {
    let profiles = service.profiles
    if let id = expandedProfileID, !profiles.contains(where: { $0.id == id }) { expandedProfileID = nil }
    return ProfilesPaneState(spaces: services.spaces(), profiles: profiles, expanded: expandedProfileID,
                             isNaming: isNamingProfile, picked: pickedProfiles)
  }

  func refreshProfilesPane() {
    guard let service = offeredProfiles, let pane = builtPane(.spaces), shownProfilesState != nil,
          currentProfilesState(service) != shownProfilesState else { return }
    let old = profileNameField, typed = old?.text, wasEditing = old?.isEditing ?? false
    let selection = old?.field.currentEditor()?.selectedRange
    let owner = shownProfilesState.map { ($0.expanded, $0.isNaming) }
    old?.isBeingReplaced = true
    let focused = (window?.firstResponder as? NSView)?.accessibilityIdentifier()
    pane.setBlocks(blocks(for: .spaces))
    if selectedPane == .spaces { fitWindowToPane() }
    updateKeyViewLoop()
    let isSameField = owner.map { $0 == (expandedProfileID, isNamingProfile) } ?? false
    if isSameField, let field = profileNameField, let typed, typed != field.text, typed != old?.original {
      field.text = typed
    }
    if isSameField, wasEditing, let field = profileNameField {
      window?.makeFirstResponder(field.field)
      if let selection { field.field.currentEditor()?.selectedRange = selection }
    } else if let focused, !focused.isEmpty, let view = Self.view(focused, in: pane) {
      window?.makeFirstResponder(view)
    }
  }

  // MARK: Blocks

  func profilesBlocks(_ service: any SettingsProfiles) -> [SettingsBlockView] {
    let state = currentProfilesState(service)
    shownProfilesState = state
    profileTargets = []
    profileNameField = nil
    let hasSeveral = state.profiles.count > 1
    var blocks: [SettingsBlockView] = []
    if !state.spaces.isEmpty {
      blocks.append(section("Spaces", state.spaces.map { spaceRow($0, state, picks: hasSeveral) },
                            note: hasSeveral ? Self.profileSpacesNote
                              : state.spaces.count == 1 ? Self.onlySpaceNote : Self.oneProfileSpacesNote))
    }
    if let rows = services.archiveRows {
      blocks.append(section("Archive", archiveRows(rows, showsTabs: !hasSeveral)))
    }
    let rows = state.profiles.map { profile in
      profile.id == state.expanded ? openProfile(profile, state, showsTime: hasSeveral) : closedProfile(profile, state)
    }
    blocks.append(section("Profiles", rows + [state.isNaming ? newProfileBlock(state) : newProfileRow()],
                          note: hasSeveral ? Self.profilesNote : Self.oneProfileNote))
    return blocks
  }

  private func target(_ button: NSButton, _ body: @escaping @MainActor () -> Void) {
    let target = SettingsActionTarget(body)
    profileTargets.append(target)                // targets are weak
    button.target = target
    button.action = #selector(SettingsActionTarget.fire(_:))
  }

  private func spaceRow(_ space: SettingsSpaceSummary, _ state: ProfilesPaneState, picks: Bool) -> SettingsRowView {
    var trailing: [NSView] = []
    let shown = state.picked[space.id] ?? space.profile
    if picks, let profile = state.profiles.first(where: { $0.id == shown }) {
      let picker = popUp(.spaces, "profileOf.\(space.id.uuidString)", state.profiles.map(\.name), profile.name)
      picker.maximumWidth = Self.pickerWidth
      picker.toolTip = profile.name
      picker.setAccessibilityLabelWithCell("Profile for \(space.title)")
      picker.onChange = { [weak self] name in
        guard let id = state.profiles.first(where: { $0.name == name })?.id else { return }
        self?.pick(id, for: space.id)
      }
      trailing = [picker]
    }
    let side = SettingsProfileMonogram.side
    let row = SettingsRowView(label: space.title, caption: space.detail,
                              leading: SettingsSpaceSwatch(colors: space.gradient, icon: space.icon, size: side),
                              leadingSize: NSSize(width: side, height: side), trailing: trailing)
    row.setAccessibilityElement(true)
    row.setAccessibilityRole(.group)
    row.setAccessibilityLabel("\(space.title), \(space.detail)")
    row.setAccessibilityIdentifier(AXID.Settings.spaceRow(space.id.uuidString))
    return row
  }

  private func rowButton(_ profile: SettingsProfile, use: ProfileUse, isOpen: Bool) -> SettingsRowButton {
    let line = use.line
    let button = SettingsRowButton(label: "\(profile.name), profile, \(line.prefix(1).lowercased() + line.dropFirst())")
    button.setAccessibilityExpanded(isOpen)
    target(button) { [weak self] in self?.toggleProfile(profile.id) }
    identify(button, .spaces, "profile.\(profile.id)")
    return button
  }

  private func closedProfile(_ profile: SettingsProfile, _ state: ProfilesPaneState) -> SettingsBlockView {
    let use = ProfileUse(profile, spaces: state.spaces), side = SettingsProfileMonogram.side
    let row = SettingsRowView(label: profile.name, caption: use.line,
                              leading: SettingsProfileMonogram(name: profile.name, color: profile.color),
                              leadingSize: NSSize(width: side, height: side),
                              trailing: [SettingsRowChevron(isOpen: false)], singleLine: true)
    row.toolTip = profile.name
    row.setRowButton(rowButton(profile, use: use, isOpen: false))
    return row
  }

  private func openProfile(_ profile: SettingsProfile, _ state: ProfilesPaneState,
                           showsTime: Bool) -> SettingsBlockView {
    let use = ProfileUse(profile, spaces: state.spaces), id = profile.id
    let spaces = SettingsProfileSpacesView(state.spaces.filter { $0.profile == id })
    var lines: [(label: String, value: NSView)] = [("Spaces", spaces)]
    if showsTime {                                // else the Archive group has it
      let time = popUp(.spaces, "archiveAfter.\(id)", Self.archiveAfterTitles, profile.archiveAfter)
      time.setAccessibilityLabelWithCell("Archive Today tabs after")
      time.onChange = { [weak self] title in self?.pickArchiveTime(title, for: id) }
      lines.append(("Archive Today tabs after", time))
    }
    let footer: SettingsProfileBlock.Footer
    if profile.isDefault {
      footer = .note(Self.defaultProfileNote)
    } else {
      let delete = ArchiveLinkButton(style: .destructive, title: "Delete Profile...", fontSize: 13)
      delete.disabledOpacity = Float(SettingsTokens.disabledControlAlpha)
      delete.isEnabled = use.reasonToKeep == nil
      delete.setAccessibilityHelpWithCell(use.reasonToKeep)
      target(delete) { [weak self] in self?.askToDeleteProfile(id) }
      identify(delete, .spaces, "deleteProfile.\(id)")
      footer = .delete(delete, reason: use.reasonToKeep)
    }
    let field = SettingsProfileNameField(name: profile.name)
    identify(field.field, .spaces, "profileName")
    let details = SettingsProfileBlock(monogram: SettingsProfileMonogram(name: profile.name, color: profile.color),
                                       name: field, close: rowButton(profile, use: use, isOpen: true), lines: lines,
                                       footer: footer)
    details.setAccessibilityElement(true)
    details.setAccessibilityRole(.group)
    details.setAccessibilityLabel("\(profile.name) details")
    details.setAccessibilityIdentifier(AXID.Settings.control("spaces", "profileDetails.\(id)"))
    field.onChange = { [weak self, weak details] text in
      // A name that is taken shows at once; an empty one only when it is to be saved, as the user may be retyping it.
      let problem = self?.offeredProfiles?.nameProblem(text, for: id)
      self?.show(problem == .empty ? nil : problem, in: details)
    }
    field.onReturn = { [weak self, weak details] text in
      guard let self, let profiles = offeredProfiles else { return }
      if let problem = profiles.nameProblem(text, for: id) {
        show(problem, in: details)
        announce(problem.text)
      } else {
        renameProfile(id, to: text)
      }
    }
    field.onLeave = { [weak self, weak details] _ in
      self?.commitProfileName(refreshes: false)            // the click that took the keyboard is still going on
      self?.show(nil, in: details)
      self?.scheduleProfilesRefresh()
    }
    field.onEscape = { [weak self] in self?.cancelOperation(nil) }
    profileNameField = field
    return details
  }

  private func show(_ problem: ProfileNameProblem?, in block: SettingsProfileBlock?) {
    if block?.show(problem?.text) == true, selectedPane == .spaces { fitWindowToPane() }
  }

  private func newProfileRow() -> SettingsAddRowView {
    let add = SettingsAddRowView(title: Self.newProfileTitle)
    target(add.button) { [weak self] in self?.startNamingProfile() }
    identify(add.button, .spaces, "newProfile")
    return add
  }

  private func newProfileBlock(_ state: ProfilesPaneState) -> SettingsBlockView {
    let field = SettingsProfileNameField(name: freeProfileName())
    identify(field.field, .spaces, "profileName")
    let cancel = ArchivePillButton(style: .neutral, title: "Cancel")
    let create = ArchivePillButton(style: .primary, title: "Create")
    create.disabledOpacity = Float(SettingsTokens.disabledControlAlpha)
    let monogram = SettingsProfileMonogram(name: field.original, color: Self.nextColor(state.profiles))
    let details = SettingsProfileBlock(monogram: monogram, name: field, close: nil, lines: [],
                                       footer: .create(note: Self.newProfileNote, cancel: cancel,
                                                       create: create))
    details.setAccessibilityElement(true)
    details.setAccessibilityRole(.group)
    details.setAccessibilityLabel(Self.newProfileTitle)
    target(cancel) { [weak self] in self?.stopNamingProfile() }
    target(create) { [weak self] in self?.createProfile() }
    identify(cancel, .spaces, "cancelProfile")
    identify(create, .spaces, "createProfile")
    field.onChange = { [weak self, weak details, weak create, weak monogram] text in
      let problem = self?.offeredProfiles?.nameProblem(text, for: nil)
      create?.isEnabled = problem == nil
      monogram?.name = text
      self?.show(problem == .empty ? nil : problem, in: details)
    }
    field.onReturn = { [weak self, weak details] text in
      guard let self else { return }
      if let problem = offeredProfiles?.nameProblem(text, for: nil) {
        show(problem, in: details)
        announce(problem.text)
      } else {
        createProfile()
      }
    }
    field.onEscape = { [weak self] in self?.stopNamingProfile() }
    profileNameField = field
    return details
  }

  /// "New Profile", or "New Profile 2" when that exists.
  private func freeProfileName() -> String {
    let base = Self.newProfileTitle
    guard let profiles = offeredProfiles else { return base }
    var (name, number) = (base, 1)
    while case .taken? = profiles.nameProblem(name, for: nil) {
      number += 1
      name = "\(base) \(number)"
    }
    return name
  }

  /// The color the new profile will get: the one used least, the first of them.
  private static func nextColor(_ profiles: [SettingsProfile]) -> Int {
    let uses = Dictionary(grouping: profiles, by: \.color).mapValues(\.count)
    return SettingsProfileMonogram.colors.indices.min { (uses[$0] ?? 0, $0) < (uses[$1] ?? 0, $1) } ?? 0
  }

  // MARK: Opening and names

  private func control(_ setting: String) -> NSView? {
    builtPane(.spaces).flatMap { Self.view(AXID.Settings.control("spaces", setting), in: $0) }
  }

  private func focusProfileControl(_ setting: String) {
    guard let view = control(setting) else { return }
    window?.makeFirstResponder(view)
    paneContainer.scrollToVisible(view.convert(view.bounds, to: paneContainer).insetBy(dx: 0, dy: -8))
  }

  private func scrollToOpenProfile() {
    guard let block = profileNameField?.superview else { return }
    paneContainer.scrollToVisible(block.convert(block.bounds, to: paneContainer).insetBy(dx: 0, dy: -8))
  }

  private func toggleProfile(_ id: String) {
    let opens = expandedProfileID != id
    commitProfileName()
    isNamingProfile = false
    expandedProfileID = opens ? id : nil
    refreshProfilesPane()
    if opens { scrollToOpenProfile() }
  }

  /// The name field is left: a name that can be used is saved, else the old one stands again. Nothing for a new
  /// profile, which only Create makes.
  private func commitProfileName(refreshes: Bool = true) {
    guard let id = expandedProfileID, let field = profileNameField, !isNamingProfile,
          let profiles = offeredProfiles else { return }
    let text = field.text
    guard text != field.original else { return }
    if profiles.nameProblem(text, for: id) == nil {
      renameProfile(id, to: text, refreshes: refreshes)
    } else {
      field.text = field.original
    }
  }

  /// The pane is built again with the saved name, without the spaces at its ends.
  private func renameProfile(_ id: String, to name: String, refreshes: Bool = true) {
    guard let profiles = offeredProfiles else { return }
    let before = profiles.profiles.first { $0.id == id }?.name
    profiles.rename(id, to: name)
    guard let after = profiles.profiles.first(where: { $0.id == id })?.name else { return }
    let wasEditing = profileNameField?.isEditing ?? false
    if after == before {
      profileNameField?.text = after
    } else {
      profileNameField?.setTextQuietly(after)
      if refreshes { refreshProfilesPane() }
    }
    if wasEditing { profileNameField?.field.currentEditor()?.selectAll(nil) }
  }

  private func startNamingProfile() {
    commitProfileName()
    expandedProfileID = nil
    isNamingProfile = true
    refreshProfilesPane()
    guard let field = profileNameField else { return }
    window?.makeFirstResponder(field.field)
    field.field.currentEditor()?.selectAll(nil)
    scrollToOpenProfile()
  }

  private func stopNamingProfile() {
    isNamingProfile = false
    refreshProfilesPane()
    focusProfileControl("newProfile")
  }

  private func createProfile() {
    guard isNamingProfile, let text = profileNameField?.text, let id = offeredProfiles?.add(name: text) else { return }
    isNamingProfile = false
    refreshProfilesPane()
    focusProfileControl("profile.\(id)")
  }

  // MARK: Questions

  /// Shows `content` on the window, one at a time. False: another sheet is open.
  @discardableResult
  private func ask(_ content: DialogContent, answer: @escaping @MainActor (DialogContent.Answer) -> Void) -> Bool {
    guard profileSheet == nil, let window, window.attachedSheet == nil else { return false }
    let sheet = DialogSheet(content: content)
    sheet.onAnswer = { [weak self] response in
      self?.profileSheet = nil
      answer(response)
    }
    profileSheet = sheet
    sheet.begin(on: window)
    return true
  }

  private func pick(_ profile: String, for space: SpaceID) {
    guard let profiles = offeredProfiles else { return }
    commitProfileName()
    pickedProfiles[space] = profile
    profiles.setProfile(of: space, to: profile, on: window) { [weak self] failure in
      guard let self else { return }
      pickedProfiles[space] = nil
      shownProfilesState?.picked[space] = profile          // the picker shows it, so the pane is built again
      refreshProfilesPane()
      if let failure { ask(ProfileDialogs.failure(failure)) { _ in } }
    }
  }

  /// BH-083: asked when another profile has another time than the new one.
  private func pickArchiveTime(_ time: String, for id: String) {
    guard let service = offeredProfiles else { return }
    commitProfileName()
    let profiles = service.profiles
    guard let profile = profiles.first(where: { $0.id == id }) else { return }
    let popUp = control("archiveAfter.\(id)") as? SettingsPopUpButton
    func set(_ everyProfile: Bool) {
      service.setArchiveAfter(time, of: id, everyProfile: everyProfile)
      refreshProfilesPane()
    }
    guard profiles.contains(where: { $0.id != id && $0.archiveAfter != time }) else { return set(false) }
    let content = ProfileDialogs.archiveTime(time, of: profile.name, others: profiles.count - 1)
    let isAsking = ask(content) { [weak self] answer in
      switch answer {
      case .primary: set(false)
      case .secondary: set(true)
      case .cancel: (self?.control("archiveAfter.\(id)") as? SettingsPopUpButton)?.show(profile.archiveAfter)
      }
    }
    if !isAsking { popUp?.show(profile.archiveAfter) }
  }

  private func reasonToKeep(_ id: String) -> String? {
    guard let profile = offeredProfiles?.profiles.first(where: { $0.id == id }) else { return nil }
    return ProfileUse(profile, spaces: services.spaces()).reasonToKeep
  }

  private func askToDeleteProfile(_ id: String) {
    commitProfileName()
    guard let profile = offeredProfiles?.profiles.first(where: { $0.id == id }), !profile.isDefault else { return }
    guard reasonToKeep(id) == nil else { return refreshProfilesPane() }
    ask(ProfileDialogs.delete(profile)) { [weak self] answer in
      if answer == .primary { self?.deleteProfile(profile) }
    }
  }

  /// A window or a download can have started while the question was open: then the reason shows and nothing is deleted.
  private func deleteProfile(_ profile: SettingsProfile) {
    guard let service = offeredProfiles, reasonToKeep(profile.id) == nil else { return refreshProfilesPane() }
    let ids = service.profiles.map(\.id)
    let next = ids.firstIndex(of: profile.id).flatMap { ids.dropFirst($0 + 1).first }
    let deletion = service.delete(profile.id)
    refreshProfilesPane()                                  // it has left the list
    pendingProfileDeletion = Task { [weak self] in
      let isGone = await deletion.value
      guard let self else { return }
      pendingProfileDeletion = nil
      refreshProfilesPane()
      if !isGone {
        undeletedProfiles.append(profile.name)
        tellUndeletedProfiles()
      } else if window?.isVisible == true, selectedPane == .spaces {
        focusProfileControl(next.map { "profile.\($0)" } ?? "newProfile")
      }
    }
  }

  /// Says which profile was not deleted. Kept while Settings is closed or shows another sheet: it asks again when the
  /// window opens and when a sheet is gone.
  func tellUndeletedProfiles() {
    guard let name = undeletedProfiles.first, window?.isVisible == true,
          ask(ProfileDialogs.notDeleted(name), answer: { _ in }) else { return }
    undeletedProfiles.removeFirst()
  }
}
