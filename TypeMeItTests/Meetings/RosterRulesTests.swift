import Testing
@testable import TypeMeIt

struct RosterRulesTests {
    private func node(_ depth: Int, _ role: String = "AXGroup", title: String? = nil, description: String? = nil, value: String? = nil, id: String? = nil, classes: [String] = []) -> AXNode {
        AXNode(depth: depth, role: role, title: title, description: description, value: value, domIdentifier: id, domClasses: classes)
    }

    // MARK: Slack

    private func slackTile(_ depth: Int, session: String, user: String, name: String, speaking: Bool) -> [AXNode] {
        [
            node(depth, description: "View \(name)’s profile", id: "huddle-grid-gridcell-\(session)_\(user)"),
            node(depth + 1, classes: speaking ? ["p-huddle_peer_tile__overlay", RosterRules.Slack.speakingClass] : ["p-huddle_peer_tile__overlay"]),
            node(depth + 2, "AXStaticText", value: name),
        ]
    }

    @Test func slackReadsNamesAndTheSpeakerAndSkipsTheUser() {
        let nodes = [node(0, "AXWindow", title: "design - Lottie HQ - Slack")]
            + slackTile(1, session: "self", user: "U0AAAAAAAAA", name: "Max Mitchell", speaking: false)
            + slackTile(1, session: "9f2c", user: "U0BBBBBBBBB", name: "Ana Lopez", speaking: true)
            + slackTile(1, session: "7a1e", user: "U0CCCCCCCCC", name: "Ben Ode", speaking: false)
        #expect(RosterRules.slack(nodes) == RosterReading(roster: ["Ana Lopez", "Ben Ode"], speaking: ["Ana Lopez"], captions: [], channel: "design", workspace: "Lottie HQ"))
    }

    @Test func slackIgnoresTheOffscreenDescriptionNode() {
        let nodes = [node(0, description: "View Ana Lopez's profile", id: "huddle-grid-gridcell-9f2c_U0BBBBBBBBB-a11y_huddle_peer_tile_description")]
        #expect(RosterRules.slack(nodes) == RosterReading())
    }

    @Test func slackProfileText() {
        #expect(RosterRules.Slack.name(fromProfile: "View Marlow Fenn's profile") == "Marlow Fenn")
        #expect(RosterRules.Slack.name(fromProfile: "View Max Mitchell’s profile") == "Max Mitchell")
        #expect(RosterRules.Slack.name(fromProfile: "Leave huddle") == nil)
    }

    @Test func slackChannelIsReadFromTheWindowHoldingTheTiles() {
        let nodes = [node(0, "AXWindow", title: "general (Channel) - Lottie HQ - Slack [Main]")]
            + [node(0, "AXWindow", title: "tmp-dot3 - Lottie HQ - Slack")]
            + slackTile(1, session: "9f2c", user: "U0BBBBBBBBB", name: "Ana Lopez", speaking: false)
        #expect(RosterRules.slack(nodes).channel == "tmp-dot3")
        #expect(RosterRules.slack(nodes).workspace == "Lottie HQ")
    }

    @Test func slackMainWindowTitleIsNotTheHuddlesChannel() {
        let nodes = [node(0, "AXWindow", title: "general (Channel) - Lottie HQ - Slack [Main]")]
            + slackTile(1, session: "9f2c", user: "U0BBBBBBBBB", name: "Ana Lopez", speaking: false)
        #expect(RosterRules.slack(nodes).channel == nil)
    }

    // MARK: Meet

    /// A tile as the 25 September capture had it: the name six levels down,
    /// `kssMZb` on the tile and on one element inside it while its person speaks.
    private func meetTile(_ depth: Int, name: String, speaking: Bool) -> [AXNode] {
        let lit = speaking ? [RosterRules.Meet.speakingClass] : []
        return [
            node(depth, classes: [RosterRules.Meet.tileClass, "i8wGAe"] + lit + ["iPFm3e", "MVbbRb", "tSl2vc"]),
            node(depth + 1, classes: ["oZRSLe"]),
            node(depth + 1),
            node(depth + 2, classes: ["ZY8hPc", "iPFm3e"]),
            node(depth + 3, classes: ["OFfHfd", "urlhDe", "iPFm3e"]),
            node(depth + 4, classes: ["XEazBc", "adnwBd"]),
            node(depth + 5),
            node(depth + 6, "AXStaticText", value: name),
            node(depth + 2, classes: ["lH9pqf", "atLQQ", "iPFm3e"] + lit),
        ]
    }

    private func meetPage(_ tiles: [AXNode]) -> [AXNode] {
        [node(0, "AXWebArea", title: "Meet – efg-hijk-lmn"), node(1, "AXStaticText", value: "18:32"), node(1, "AXStaticText", value: "efg-hijk-lmn"),
         node(1, title: "Call feature notifications and actions"), node(2, "AXPopUpButton", title: "People"), node(1)] + tiles
    }

    @Test func meetReadsTileNamesAndTheSpeakingTile() {
        let nodes = meetPage(meetTile(2, name: "Ana Lopez", speaking: false) + meetTile(2, name: "Ben Ode", speaking: true))
        #expect(RosterRules.meet(nodes) == RosterReading(roster: ["Ana Lopez", "Ben Ode"], speaking: ["Ben Ode"], captions: [], channel: nil))
    }

    @Test func aTileWithoutAPersonsNameIsSkipped() {
        let nodes = meetPage(meetTile(2, name: "You", speaking: true) + meetTile(2, name: "Max Mitchell (Presentation)", speaking: false)
            + meetTile(2, name: "2 others", speaking: false))
        #expect(RosterRules.meet(nodes) == RosterReading())
    }

    @Test func theSpeakingClassOffATileNamesNobody() {
        let nodes = meetPage([node(2, classes: [RosterRules.Meet.speakingClass]), node(3, "AXStaticText", value: "Ana Lopez")])
        #expect(RosterRules.meet(nodes) == RosterReading())
    }

    @Test func tileRootsAreTheTilesAlone() {
        let meet = meetPage(meetTile(2, name: "Ana Lopez", speaking: false) + meetTile(2, name: "Ben Ode", speaking: true))
        #expect(RosterRules.tileRoots(meet, target: .meet) == [6, 15])
        let slack = [node(0, description: "View Ana Lopez's profile", id: "huddle-grid-gridcell-9f2c_U0BBBBBBBBB-a11y_huddle_peer_tile_description")]
            + slackTile(0, session: "9f2c", user: "U0BBBBBBBBB", name: "Ana Lopez", speaking: false)
        #expect(RosterRules.tileRoots(slack, target: .slackHuddle) == [1])
    }

    @Test func aTileReadOnItsOwnReadsTheSame() {
        // Between walks, Roster reads each tile's own subtree from depth 0.
        let nodes = meetTile(0, name: "Ana Lopez", speaking: true) + meetTile(0, name: "Ben Ode", speaking: false)
        #expect(RosterRules.meet(nodes) == RosterReading(roster: ["Ana Lopez", "Ben Ode"], speaking: ["Ana Lopez"], captions: [], channel: nil))
    }

    @Test func meetsOwnWordsAreNotNames() {
        #expect(!RosterRules.Meet.isName("abc-defg-hij"))
        #expect(!RosterRules.Meet.isName("mic_off"))
        #expect(!RosterRules.Meet.isName("arrow_drop_down"))
        #expect(!RosterRules.Meet.isName("Pinned for yourself"))
        #expect(!RosterRules.Meet.isName("Turn on microphone"))
        #expect(!RosterRules.Meet.isName("Max Mitchell (Presentation)"))
        #expect(RosterRules.Meet.isName("Ana de la Cruz"))
        #expect(RosterRules.Meet.isName("Jean-Luc O'Brien"))
        #expect(RosterRules.Meet.isName("李明"))
        #expect(RosterRules.Meet.isName("Ana Lopez"))
        #expect(!RosterRules.Meet.isName("one two three four five six"))
    }

    @Test func aBracketedNicknameIsDroppedFromTheName() {
        #expect(RosterRules.Meet.name(in: "Ana Lopez (Ana L)") == "Ana Lopez")
        #expect(RosterRules.Meet.name(in: "Ana Lopez") == "Ana Lopez")
        #expect(RosterRules.Meet.name(in: "Max Mitchell (Presentation)") == nil)
        #expect(RosterRules.Meet.name(in: "Ana Lopez (mic_off)") == nil)
        #expect(RosterRules.Meet.name(in: "mic_off") == nil)
    }

    @Test func aTileWithANicknameIsRead() {
        let nodes = meetTile(0, name: "Ana Lopez (Ana L)", speaking: true) + meetTile(0, name: "Ben Ode", speaking: false)
        #expect(RosterRules.meet(nodes) == RosterReading(roster: ["Ana Lopez", "Ben Ode"], speaking: ["Ana Lopez"], captions: [], channel: nil))
    }

    @Test func theMeetCodeIsFoundAnywhereInTheAddress() {
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/abc-defg-hij") == "abc-defg-hij")
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/abc-defg-hij/extra?authuser=1") == "abc-defg-hij")
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/meet/abc-defg-hij?hs=1") == "abc-defg-hij")
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/u/1/call/abc-defg-hij") == "abc-defg-hij")
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/join?code=abc-defg-hij") == "abc-defg-hij")
    }

    @Test func aMeetAddressWithoutACodeHasNone() {
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/home/2026/10/27") == nil)
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/landing") == nil)
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/") == nil)
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/xabc-defg-hij") == nil)
        #expect(RosterRules.Meet.code(in: "https://meet.google.com/abc-defg-hij-klm") == nil)
    }

    @Test func theMeetCodeComesFromTheTabTitleToo() {
        #expect(RosterRules.Meet.code(inTitle: "Meet – abc-defg-hij") == "abc-defg-hij")
        #expect(RosterRules.Meet.code(inTitle: "Meet – Sam / Max") == nil)
        #expect(RosterRules.Meet.code(inTitle: "Notes on abc-defg-hij") == nil)
    }

    /// Titles from the 5 October captures.
    @Test func theMeetingNameComesFromTheTabTitle() {
        #expect(RosterRules.Meet.name(inTitle: "Meet – Sam / Max") == "Sam / Max")
        #expect(RosterRules.Meet.name(inTitle: "Meet – efg-hijk-lmn") == nil)
        #expect(RosterRules.Meet.name(inTitle: "Meet") == nil)
    }

    @Test func callsComeFromVisibleTabsAndTabsBehindThem() {
        let calls = RosterRules.Meet.calls(in: [.init(
            areas: [("https://meet.google.com/meet/abc-defg-hij?authuser=0", "Meet – Design review")],
            tabs: [("Meet – Design review", false), ("Google Meet", false), ("Meet – xyz-wxyz-xyz", false), ("Inbox", false), ("Meet – Weekly sync", false)])])
        #expect(calls == [
            .init(code: "abc-defg-hij", name: "Design review"),
            .init(code: "xyz-wxyz-xyz", name: nil),
            .init(code: nil, name: "Weekly sync"),
        ])
        #expect(calls.map(\.label) == ["meet.google.com/abc-defg-hij", "meet.google.com/xyz-wxyz-xyz", "Weekly sync"])
    }

    @Test func theVisibleTabInTheTabStripIsTheSameCall() {
        let calls = RosterRules.Meet.calls(in: [.init(
            areas: [("https://meet.google.com/meet/abc-defg-hij", "Meet – Design review")],
            tabs: [("Meet – Design review - Camera or microphone recording", false), ("Meet – Design review 2", false)])])
        #expect(calls == [
            .init(code: "abc-defg-hij", name: "Design review"),
            .init(code: nil, name: "Design review 2"),
        ])
    }

    /// A page read with an address and no title: the selected tab is that
    /// page, not a second call. A window showing no Meet page keeps its
    /// selected tab.
    @Test func theSelectedTabIsTheCallItsWindowShows() {
        let calls = RosterRules.Meet.calls(in: [
            .init(areas: [("https://meet.google.com/abc-defg-hij", nil)],
                  tabs: [("Meet – Design review - Camera or microphone recording", true), ("Meet – Weekly sync", false)]),
            .init(areas: [], tabs: [("Meet – Planning", true)]),
        ])
        #expect(calls == [
            .init(code: "abc-defg-hij", name: nil),
            .init(code: nil, name: "Weekly sync"),
            .init(code: nil, name: "Planning"),
        ])
    }

    @Test func meetsHomePageIsNotACall() {
        #expect(RosterRules.Meet.calls(in: [.init(areas: [("https://meet.google.com/landing", "Google Meet")], tabs: [("Google Meet", true)])]).isEmpty)
    }

    @Test func aPickedCallReadsOnlyItsOwnTab() {
        let byCode = RosterRules.Meet.Call(code: "abc-defg-hij", name: "Design review")
        #expect(byCode.isShown(address: "https://meet.google.com/meet/abc-defg-hij", title: "Meet – Design review"))
        #expect(!byCode.isShown(address: "https://meet.google.com/meet/xyz-wxyz-xyz", title: "Meet – Design review"))
        let byName = RosterRules.Meet.Call(code: nil, name: "Weekly sync")
        #expect(byName.isShown(address: "https://meet.google.com/meet/xyz-wxyz-xyz", title: "Meet – Weekly sync"))
        #expect(!byName.isShown(address: "https://meet.google.com/meet/abc-defg-hij", title: "Meet – Design review"))
    }
}
