import AppKit
import Foundation

@main
struct ModelsContract {
    private static func attachment(_ idDigit: Character, timestamp: String, width: Double = 640) -> [String: JSONValue] {
        [
            "id": .string("m_" + String(repeating: String(idDigit), count: 24)),
            "kind": .string("user_photo"),
            "mime": .string("image/png"),
            "width": .number(width),
            "height": .number(480),
            "createdAt": .string(timestamp),
        ]
    }

    /// A speaker row, built from the shape the server actually sends.
    private static func voice(
        label: String, reliability: String, isOwner: Bool = false, segments: Int = 12
    ) -> ReviewVoice? {
        ReviewVoice(.object([
            "label": .string(label),
            "segments": .number(Double(segments)),
            "isOwner": .bool(isOwner),
            "reliability": .string(reliability),
            "nameAsserted": .bool(reliability == "confident"),
            "assertionBlockers": .array([]),
            "thrashesWith": .array([]),
            "phrases": .array([]),
        ]))
    }

    /// Who may be renamed, and who may never be.
    ///
    /// Regression: `canRename` excluded `.unattributed` while the row's copy read
    /// "Give it one from the list above" — the panel instructed an action it then
    /// refused to offer. Naming an unheard voice is the entire point of reviewing
    /// one, and the server always supported it.
    private static func checkRenameEligibility() {
        // The fix, stated as behaviour.
        precondition(voice(label: "Ext", reliability: "unattributed")?.canRename == true,
                     "an unattributed voice must be nameable")
        precondition(voice(label: "Unidentified 2", reliability: "unattributed")?.canRename == true,
                     "a numbered unattributed voice must be nameable")

        // Unchanged, and the reason the guard exists at all: the wearer is
        // established by the device, not by cosine, and absorbing them into
        // another profile would break identification for every later chunk.
        precondition(voice(label: "MU", reliability: "confident", isOwner: true)?.canRename == false,
                     "the owner must never be renameable")
        precondition(voice(label: "MU", reliability: "unattributed", isOwner: true)?.canRename == false,
                     "the owner must never be renameable, even unattributed")

        // Still true for ordinary rows.
        precondition(voice(label: "Queen Ukaoma", reliability: "confident")?.canRename == true)
        precondition(voice(label: "Luke Henry", reliability: "weak")?.canRename == true)

        // Naming an unattributed row is an ASSIGNMENT, and the confirm card says
        // so — a large unmatched cluster is frequently several people.
        precondition(voice(label: "Ext", reliability: "unattributed")?.isNameAssignment == true)
        precondition(voice(label: "Queen Ukaoma", reliability: "confident")?.isNameAssignment == false)

        // De-attribution stays scoped to rows that actually carry a name: there
        // is nothing to take back from a voice nobody was ever called.
        precondition(voice(label: "Ext", reliability: "unattributed")?.canDeattribute == false)
        precondition(voice(label: "Queen Ukaoma", reliability: "confident")?.canDeattribute == true)

        precondition(CorrectionScope.thisMeeting.detail.contains("voice profile"),
                     "this-meeting copy must mention the voice profile it enrols")
    }

    /// A meetings row as the HELPER now projects it.
    private static func meetingRow(
        topics: Int = 4, decisions: Int = 2,
        actions: Int = 1, attendees: Int = 3, source: String = "G2 Glasses"
    ) -> ReviewableMeeting? {
        ReviewableMeeting(.object([
            "sessionId": .string("meeting_1786073313411_d77gck"),
            "title": .string("Crypto Clarity Act Senate Standoff (G2)"),
            "date": .string("2026-08-06"),
            "domain": .string("personal"),
            "duration": .string("8 minutes"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-06_Crypto_Clarity_Act_Senate_Standoff_(G2).md"),
            "source": .string(source),
            // Numbers, matching the wire. String fixtures hid a real blank-count bug.
            "topicCount": .number(Double(topics)),
            "decisionCount": .number(Double(decisions)),
            "actionCount": .number(Double(actions)),
            "attendeeCount": .number(Double(attendees)),
        ]))
    }

    /// The fields the helper projection must actually deliver.
    ///
    /// Regression: these were dropped in `emitMeetings`, not in this model, and
    /// `ReviewableMeeting.init?` defaults every non-sessionId field to "" — so a
    /// broken projection yields empty strings with no compile error and no test
    /// failure. Only an execution check catches it.
    private static func checkMeetingRowFields() {
        guard let row = meetingRow() else { preconditionFailure("row failed to parse") }

        // Join keys for the meeting-detail route.
        precondition(row.month == "2026-08", "month must survive the helper projection")
        precondition(row.filename.hasSuffix(".md"), "filename must survive the helper projection")
        precondition(!row.filename.isEmpty)

        // Counts arrive as STRINGS in this payload, not numbers.
        precondition(row.topicCount == 4, "topicCount must parse from a JSON number")
        precondition(row.decisionCount == 2)
        precondition(row.actionCount == 1)
        precondition(row.attendeeCount == 3)
        precondition(row.voiceCount == nil, "older payload must not invent a zero unnamed count")
        precondition(row.unattributedVoices == nil)
        precondition(row.humanTouched == nil)
    }

    /// Chronological sort for the Meetings-to-review list (Miles, 2026-08-29).
    ///
    /// The list is priority-ordered by default, which lifts an old unnamed
    /// meeting above today's captures. These pins cover the three things that
    /// make a date sort trustworthy: it ignores review rank, it breaks same-day
    /// ties on clock time, and a missing time never masquerades as midnight.
    private static func checkMeetingReviewSort() {
        func row(_ id: String, _ date: String, _ time: String) -> ReviewableMeeting {
            guard let m = ReviewableMeeting(.object([
                "sessionId": .string(id), "title": .string("Row \(id)"),
                "date": .string(date), "time": .string(time),
                "duration": .string("5 minutes"), "month": .string(String(date.prefix(7))),
            ])) else { preconditionFailure("fixture failed to parse") }
            return m
        }

        let memory = SpeakerListMemory()
        let rows = [
            row("a", "2026-08-26", "09:00"),
            row("b", "2026-08-28", "07:47"),
            row("c", "2026-08-28", "15:08"),
            row("d", "2026-08-28", ""),
        ]

        let newest = memory.chronological(rows, newestFirst: true).map(\.sessionId)
        precondition(newest == ["c", "b", "d", "a"],
                     "newest-first orders by day then clock time, unknown time last within its day")

        let oldest = memory.chronological(rows, newestFirst: false).map(\.sessionId)
        precondition(oldest == ["a", "b", "c", "d"],
                     "oldest-first starts at the earliest DAY, then ascends by clock time")
        precondition(oldest.last == "d",
                     "an empty time sorts LAST inside its day in BOTH directions, never as 00:00")

        // The point of the feature: date order must survive to the visible list.
        precondition(memory.visible(rows, hideReviewed: false, sort: .newest).map(\.sessionId) == newest,
                     "the newest sort must reach the visible list unchanged by review rank")
        precondition(memory.visible(rows, hideReviewed: false, sort: .reviewPriority).map(\.sessionId)
                     == memory.ranked(rows).map(\.sessionId),
                     "the default must remain the review-priority queue")

        // Sorting the DISPLAY must never reshuffle the naming queue.
        precondition(memory.nextUnnamed(after: "c", in: rows)?.sessionId
                     == memory.nextUnnamed(after: "c", in: rows.reversed())?.sessionId,
                     "nextUnnamed is rank-ordered and must not depend on display order")

        precondition(row("x", "2026-08-28", "11:51").dateLine == "2026-08-28 · 11:51 · 5 minutes")
        precondition(row("y", "2026-08-28", "").dateLine == "2026-08-28 · 5 minutes",
                     "a missing time must not render an empty separator segment")
    }

    /// 0.5.238: the pet's motion choice. Two stored flags, one reading; No
    /// motion wins, and it (not Calm) is what stops the pet's animations.
    private static func checkPetMotion() {
        precondition(PetMotion.resolve(calm: false, still: false) == .full, "nothing stored is full motion")
        precondition(PetMotion.resolve(calm: true, still: false) == .calm, "the pre-0.5.238 calm flag still reads calm")
        precondition(PetMotion.resolve(calm: false, still: true) == .still, "the still flag reads no motion")
        precondition(PetMotion.resolve(calm: true, still: true) == .still, "no motion wins over calm")
        for motion in PetMotion.allCases {
            precondition(PetMotion.resolve(calm: motion.calm, still: motion.still) == motion,
                         "\(motion) must round-trip through its two flags")
            precondition(PetMotion.reducesMotion(system: true, choice: motion),
                         "macOS Reduce Motion stops the pet whatever the choice")
        }
        precondition(PetMotion.reducesMotion(system: false, choice: .still), "No motion stops the pet's animations")
        precondition(!PetMotion.reducesMotion(system: false, choice: .calm), "Calm keeps the idle loop moving")
        precondition(!PetMotion.reducesMotion(system: false, choice: .full), "Full motion moves")
        precondition(Set(PetMotion.allCases.map(\.title)).count == 3
                     && Set(PetMotion.allCases.map(\.shortTitle)).count == 3,
                     "every choice needs its own words in the menu and the picker")
        precondition(PetMotion.still.title == "No motion" && PetMotion.full.title == "Full motion",
                     "the menu names Miles asked for")
    }

    /// 0.5.234: the Meetings clock, executed across the hour edges. The wire
    /// form is 24-hour `HH:mm`; twelve-hour is what the tab draws by default.
    private static func checkClockStyle() {
        let twelve = ClockStyle.twelveHour
        precondition(twelve.format("13:02") == "1:02 PM", "13:02 reads 1:02 PM, got \(twelve.format("13:02"))")
        precondition(twelve.format("00:37") == "12:37 AM", "midnight hour reads 12 AM")
        precondition(twelve.format("12:00") == "12:00 PM", "noon reads 12 PM, never 0 PM")
        precondition(twelve.format("09:05") == "9:05 AM", "a leading zero is dropped from the hour, kept on the minute")
        precondition(twelve.format("23:59") == "11:59 PM", "the last minute of the day")
        precondition(twelve.format("9:05") == "9:05 AM", "an unpadded hour still parses")
        precondition(ClockStyle.twentyFourHour.format("13:02") == "13:02", "24-hour draws the wire string")
        // Anything that is not H:mm comes back untouched, so a changed wire
        // shape degrades to the old rendering and never to a blank.
        for raw in ["", "14:30:12", "noon", "25:00", "13:60", "1302"] {
            precondition(twelve.format(raw) == raw, "\(raw) must pass through untouched, got \(twelve.format(raw))")
        }
        precondition(ClockStyle.load(nil) == .twelveHour, "no stored choice means 12-hour")
        precondition(ClockStyle.load("twentyFourHour") == .twentyFourHour, "the stored raw value round-trips")
        precondition(ClockStyle.load("garbage") == .twelveHour, "an unknown stored value falls back to the default")

        // The clock-aware forms draw the choice; the parameterless forms stay
        // the wire reading for every comparison that already relies on them.
        guard let row = ReviewableMeeting(.object([
            "sessionId": .string("x"), "title": .string("Row x"),
            "date": .string("2026-08-28"), "time": .string("13:51"),
            "duration": .string("5 minutes"), "month": .string("2026-08"),
        ])) else { preconditionFailure("fixture failed to parse") }
        precondition(row.dateLine == "2026-08-28 · 13:51 · 5 minutes", "dateLine stays the wire form")
        precondition(row.dateLine(clock: .twelveHour) == "2026-08-28 · 1:51 PM · 5 minutes",
                     "dateLine(clock:) draws the choice, got \(row.dateLine(clock: .twelveHour))")
        let phase = PetSendPhase.landed("Landed in the live session.")
        precondition(phase.accepted && !phase.isSending && !phase.isBlocked && phase.statusLine == "Landed in the live session.",
                     "a landed turn is accepted with its copy as the status line")
        precondition(PetSendPhase.queued("x").accepted && !PetSendPhase.failed("x").accepted
                     && !PetSendPhase.blocked("x").accepted && !PetSendPhase.sending.accepted,
                     "only landed and queued count as the session having the message")
        precondition(PetSendPhase.idle.statusLine == nil && PetSendPhase.sending.statusLine == "Sending…",
                     "rest shows no line; in flight says so")
    }

    /// 0.5.235: a parked turn as the server lists it, and the card's cut of it.
    private static func checkQueuedSessionTurn() {
        func turn(_ id: String, _ status: String, _ position: Int, _ at: Double, reason: String = "") -> QueuedSessionTurn {
            guard let t = QueuedSessionTurn(.object([
                "clientTurnId": .string(id), "status": .string(status), "position": .number(Double(position)),
                "queuedAt": .number(at), "attempts": .number(0), "preview": .string("Preview \(id)"),
                "reason": .string(reason),
            ])) else { preconditionFailure("queued turn fixture failed to parse") }
            return t
        }
        precondition(QueuedSessionTurn(.object(["status": .string("waiting")])) == nil, "a row without an id is dropped")
        precondition(turn("fence", "waiting", 0, 10, reason: "native_target_fenced").waitingDetail?.contains("unconfirmed") == true)
        precondition(turn("head", "waiting", 0, 10, reason: "native_head_unavailable").waitingDetail?.contains("transcript") == true)
        precondition(turn("busy", "waiting", 0, 10, reason: "native_target_busy").waitingDetail?.contains("available") == true)
        precondition(turn("future", "waiting", 0, 10, reason: "new_reason").waitingDetail == "Waiting: new reason")
        precondition(turn("delivered", "delivered", 0, 10, reason: "native_target_busy").waitingDetail == nil)
        let next = turn("a", "waiting", 0, 10)
        precondition(next.stateLine == "Next" && next.cancellable && next.showsInQueue, "position 0 is Next and cancellable")
        precondition(turn("b", "waiting", 1, 11).stateLine == "2nd in line", "position 1 reads 2nd in line")
        precondition(turn("c", "waiting", 3, 12).stateLine == "4th in line", "position 3 reads 4th in line")
        let delivering = turn("d", "delivering", -1, 5)
        precondition(delivering.stateLine == "Delivering…" && !delivering.cancellable && delivering.showsInQueue,
                     "a delivering row shows, cannot be cancelled")
        precondition(turn("e", "refused", -1, 1, reason: "delivery_attempts_exhausted").stateLine == "Refused · delivery attempts exhausted",
                     "a refused row names its reason in words")
        precondition(!turn("f", "delivered", -1, 1).showsInQueue && !turn("g", "cancelled", -1, 1).showsInQueue,
                     "delivered and cancelled rows drop off the list")
        // The card: waiting and delivering only, delivering first? No: queue order —
        // the delivering row is the one in flight and sorts after the waiting ones
        // by design, so the next thing to be cancelled is at the top.
        let rows = QueuedSessionTurn.cardRows([turn("w2", "waiting", 1, 3), delivering, turn("w1", "waiting", 0, 2),
                                               turn("r", "refused", -1, 1), turn("w3", "waiting", 2, 4), turn("w4", "waiting", 3, 5)])
        precondition(rows.map(\.clientTurnId) == ["w1", "w2", "w3"], "the card shows three waiting rows in queue order, got \(rows.map(\.clientTurnId))")
        precondition(QueuedSessionTurn.cardRows([delivering, turn("w1", "waiting", 0, 2)]).map(\.clientTurnId) == ["w1", "d"],
                     "with room, the delivering row follows the waiting ones")
        // 0.5.236: a cancel's meaning, for the edit built on it.
        precondition(QueuedSessionTurn.cancelVerdict(state: "cancelled", status: "cancelled") == "cancelled")
        precondition(QueuedSessionTurn.cancelVerdict(state: "cancelled", status: "") == "cancelled", "an older server sends no status")
        precondition(QueuedSessionTurn.cancelVerdict(state: "cancelled", status: "delivered") == "already_delivering",
                     "a 200 carrying delivered is too late, never cancelled")
        precondition(QueuedSessionTurn.cancelVerdict(state: "already_delivering", status: "") == "already_delivering")
        precondition(QueuedSessionTurn.cancelVerdict(state: "unknown_turn", status: "") == "unknown_turn")
        precondition(QueuedSessionTurn.cancelVerdict(state: "route_absent", status: "") == "unavailable")
    }

    /// The subtitle, including the case that would otherwise render blank.
    private static func checkCountsSummary() {
        precondition(meetingRow()?.countsSummary == "4 topics · 2 decisions · 1 action · 3 attendees")

        // Singulars, so a one-topic meeting does not read "1 topics".
        precondition(meetingRow(topics: 1, decisions: 0, actions: 0, attendees: 1)?
            .countsSummary == "1 topic · 1 attendee")

        // Zeros are omitted rather than printed as "0 decisions".
        precondition(meetingRow(topics: 5, decisions: 0, actions: 0, attendees: 0)?
            .countsSummary == "5 topics")

        // ALL zero falls back to the capture source. An empty line here reads as
        // a rendering bug rather than as a meeting with no extracted structure.
        precondition(meetingRow(topics: 0, decisions: 0, actions: 0, attendees: 0,
                                source: "Granola")?.countsSummary == "Granola")
    }

    private static func checkSpeakerListMemory() {
        guard let baseline = meetingRow() else { preconditionFailure("row failed to parse") }
        var memory = SpeakerListMemory()
        memory.seedIfEmpty([baseline.sessionId])
        precondition(memory.isNew(baseline.sessionId) == false, "first-load rows are the baseline, not NEW")

        guard let incoming = ReviewableMeeting(.object([
            "sessionId": .string("meeting_new_record"),
            "title": .string("New recording"),
            "date": .string("2026-08-21"),
            "domain": .string("quilt"),
            "duration": .string("12 minutes"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-21_New.md"),
            "source": .string("G2 Glasses"),
            "voiceReview": .object([
                "voices": .number(4),
                "unattributedVoices": .number(2),
                "namedVoices": .number(2),
                "humanTouched": .bool(false),
            ]),
        ])) else { preconditionFailure("incoming row failed to parse") }
        precondition(incoming.unattributedVoices == 2)
        precondition(incoming.humanTouched == false)
        precondition(memory.isNew(incoming.sessionId), "a session not in the baseline is NEW")
        precondition(memory.voiceTag(for: incoming) == .needsNames(2))

        memory.recordVisit(incoming.sessionId, voices: 4, unattributedVoices: 0)
        precondition(memory.isNew(incoming.sessionId) == false, "opening a meeting clears NEW")
        precondition(memory.voiceTag(for: incoming) == .reviewed)

        memory.recordVisit(incoming.sessionId, voices: 4, unattributedVoices: 1)
        precondition(memory.voiceTag(for: incoming) == .needsNames(1), "partial review stays to-name")

        guard let reviewed = ReviewableMeeting(.object([
            "sessionId": .string("meeting_reviewed"),
            "title": .string("Already named"),
            "date": .string("2026-08-20"),
            "domain": .string("quilt"),
            "duration": .string("10 minutes"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-20_Named.md"),
            "source": .string("G2 Glasses"),
            "voiceReview": .object([
                "voices": .number(3),
                "unattributedVoices": .number(0),
                "namedVoices": .number(3),
                "humanTouched": .bool(true),
            ]),
        ])), let untouched = ReviewableMeeting(.object([
            "sessionId": .string("meeting_untouched"),
            "title": .string("No tags yet"),
            "date": .string("2026-08-19"),
            "domain": .string("quilt"),
            "duration": .string("8 minutes"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-19_Untouched.md"),
            "source": .string("G2 Glasses"),
        ]))         else { preconditionFailure("rank fixtures failed to parse") }

        let ranked = memory.ranked([reviewed, untouched, incoming, baseline])
        precondition(ranked.map(\.sessionId) == [
            incoming.sessionId, untouched.sessionId, baseline.sessionId, reviewed.sessionId
        ], "unnamed, then new, then untagged, then reviewed")

        let hidden = memory.visible([reviewed, incoming], hideReviewed: true)
        precondition(hidden.map(\.sessionId) == [incoming.sessionId], "hide reviewed drops finished rows")

        let next = memory.nextUnnamed(after: incoming.sessionId, in: [reviewed, incoming, untouched])
        precondition(next?.sessionId == untouched.sessionId, "next skips reviewed")
        precondition(memory.nextUnnamed(after: untouched.sessionId, in: [incoming, untouched])?.sessionId == incoming.sessionId,
                     "next wraps to remaining unnamed")
    }

    private static func checkReviewVoiceQueue() {
        guard let unnamed = voice(label: "Ext", reliability: "unattributed", segments: 4),
              let withheld = voice(label: "Ty Clement", reliability: "weak", segments: 20),
              let named = voice(label: "Queen Ukaoma", reliability: "confident", segments: 40)
        else { preconditionFailure("voice queue fixtures failed") }
        precondition(unnamed.reviewQueueRank < withheld.reviewQueueRank)
        precondition(withheld.reviewQueueRank < named.reviewQueueRank)

        guard let review = SpeakerReview(.object([
            "sessionId": .string("meeting_queue"),
            "title": .string("Queue"),
            "segments": .number(64),
            "attributed": .bool(true),
            "durationMs": .number(1),
            "voices": .array([
                .object([
                    "label": .string("Queen Ukaoma"),
                    "segments": .number(40),
                    "reliability": .string("confident"),
                    "nameAsserted": .bool(true),
                    "isOwner": .bool(false),
                    "phrases": .array([]),
                ]),
                .object([
                    "label": .string("Ext"),
                    "segments": .number(4),
                    "reliability": .string("unattributed"),
                    "nameAsserted": .bool(false),
                    "isOwner": .bool(false),
                    "phrases": .array([]),
                ]),
                .object([
                    "label": .string("Ty Clement"),
                    "segments": .number(20),
                    "reliability": .string("weak"),
                    "nameAsserted": .bool(false),
                    "isOwner": .bool(false),
                    "phrases": .array([]),
                ]),
            ]),
        ])) else { preconditionFailure("review queue failed to parse") }
        precondition(review.unnamedVoiceCount == 1)
        precondition(review.voicesForReview.map(\.label) == ["Ext", "Ty Clement", "Queen Ukaoma"])
    }

    /// Library rows must parse WITHOUT a sessionId. Reusing ReviewableMeeting
    /// for the Activity library would hide every Granola/Fireflies meeting.
    private static func checkLibraryMeeting() {
        let granola = LibraryMeeting(.object([
            "title": .string("Granola sync"),
            "date": .string("2026-08-12"),
            "domain": .string("quilt"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-12_Granola_sync.md"),
            "duration": .string("16 minutes"),
            "source": .string("Granola"),
        ]))
        precondition(granola != nil, "library row parses without sessionId")
        precondition(granola?.sessionId == "", "sessionId stays empty")
        precondition(granola?.id == "quilt:2026-08:2026-08-12_Granola_sync.md", "synthesizes recordId")
        precondition(granola?.canReviewVoices == false, "no voice review without sessionId")
        precondition(ReviewableMeeting(.object([
            "title": .string("Granola sync"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-12_Granola_sync.md"),
        ])) == nil, "speaker-review rows still require sessionId")

        let g2 = LibraryMeeting(.object([
            "recordId": .string("ops:quilt:2026-08:file.md"),
            "sessionId": .string("meeting_1"),
            "title": .string("Toast in Grocery"),
            "date": .string("2026-08-12"),
            "domain": .string("quilt"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-12_Toast.md"),
            "duration": .string("47 minutes"),
        ]))
        precondition(g2?.id == "ops:quilt:2026-08:file.md")
        precondition(g2?.canReviewVoices == true)

        let detail = LibraryMeetingDetail(.object([
            "title": .string("Toast in Grocery"),
            "summary": .string("Counter Toast."),
            "transcript": .string("[MU]: We should lead with grocery."),
            "sourceContent": .string("# Toast\n\n## Transcript\n[MU]: We should lead with grocery."),
            "attendees": .array([.string("MU"), .string("Tyler Rhoton")]),
            "topics": .array([.string("Toast")]),
            "sourceTruncated": .bool(false),
        ]))
        precondition(detail?.summary == "Counter Toast.")
        precondition(detail?.attendees.count == 2)
        precondition(LibraryMeeting(.object(["title": .string("no keys")])) == nil,
                     "library row without filename/month is dropped")

        let hit = LibrarySearchHit(.object([
            "title": .string("Toast in Grocery"),
            "date": .string("2026-08-12"),
            "domain": .string("quilt"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-12_Toast.md"),
            "snippet": .string("Counter Toast."),
            "match": .string("both"),
            "keywordScore": .number(0.8),
            "semanticScore": .number(0.61),
        ]))
        precondition(hit?.matchLabel == "Keyword + meaning")
        precondition(hit?.meeting.title == "Toast in Grocery")
        precondition(hit?.score == 0.8)

        let older = LibrarySearchHit(.object([
            "title": .string("Quarterly Budget Overspend Review Meeting"),
            "date": .string("2026-05-13"),
            "time": .string("2:00 PM"),
            "domain": .string("quilt"),
            "month": .string("2026-05"),
            "filename": .string("2026-05-13_Budget.md"),
            "keywordScore": .number(0.95),
            "semanticScore": .number(0.80),
        ]))
        let newer = LibrarySearchHit(.object([
            "title": .string("Aug 13, 10:03 AM"),
            "date": .string("2026-08-13"),
            "time": .string("10:03 AM"),
            "domain": .string("quilt"),
            "month": .string("2026-08"),
            "filename": .string("2026-08-13_Niala.md"),
            "keywordScore": .number(0.40),
            "semanticScore": .number(0.20),
        ]))
        precondition(older != nil && newer != nil, "recency fixtures parse")
        if let older, let newer {
            let newest = SearchRecency.sorted(
                [older, newer],
                recency: .newest,
                date: { $0.meeting.recencyDate },
                score: { $0.score }
            )
            precondition(newest.first?.meeting.title == "Aug 13, 10:03 AM",
                         "Newest puts this morning's call above a higher-score May hit")
            let match = SearchRecency.sorted(
                [older, newer],
                recency: .match,
                date: { $0.meeting.recencyDate },
                score: { $0.score }
            )
            precondition(match.first?.meeting.title == "Quarterly Budget Overspend Review Meeting",
                         "Best match keeps score order")
            let oldest = SearchRecency.sorted(
                [older, newer],
                recency: .oldest,
                date: { $0.meeting.recencyDate },
                score: { $0.score }
            )
            precondition(oldest.first?.meeting.title == "Quarterly Budget Overspend Review Meeting",
                         "Oldest puts May first")
        }
    }

    private static func checkContextSearchHit() {
        let memory = ContextSearchHit(kind: "memory", .object([
            "id": .string("mem_1"),
            "summary": .string("Toast decision"),
            "snippet": .string("Counter Toast."),
            "match": .string("both"),
            "keywordScore": .number(0.8),
            "semanticScore": .number(0.61),
        ]))
        precondition(memory?.matchLabel == "Keyword + meaning")
        precondition(memory?.record.title == "Toast decision")
        precondition(ContextSearchHit(kind: "memory", .object(["snippet": .string("no id")])) == nil,
                     "context search drops rows without id")
        let thread = ContextSearchHit(kind: "thread", .object([
            "id": .string("7ce8073d"),
            "name": .string("Hubspot Theme Settings"),
            "snippet": .string("theme"),
            "match": .string("keyword"),
            "keywordScore": .number(0.7),
        ]))
        precondition(thread?.matchLabel == "Keyword")
        precondition(thread?.record.title == "Hubspot Theme Settings")
    }

    private static func checkSessionSearchHit() {
        let hit = SessionSearchHit(.object([
            "id": .string("019dfe42-d4ba-7152-b5ae-60f600a2675a"),
            "provider": .string("codex"),
            "name": .string("Markt POS 2.0 build"),
            "snippet": .string("Jewelry Edge bridge"),
            "match": .string("both"),
            "keywordScore": .number(0.8),
            "semanticScore": .number(0.61),
        ]))
        precondition(hit?.matchLabel == "Keyword + meaning")
        precondition(hit?.session.title == "Markt POS 2.0 build")
        precondition(hit?.score == 0.8)
        precondition(SessionSearchHit(.object(["snippet": .string("no id")])) == nil,
                     "session search drops rows without id")
        let listed = ClaudeSession(.object([
            "id": .string("ae0ae0ae"),
            "name": .string("AEO HS Setup"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
        ]))
        precondition(SessionSearchHit.tokenize("aeo") == ["aeo"])
        if let listed {
            let instant = SessionSearchHit.keywordHits(query: "aeo", sessions: [listed])
            precondition(instant.contains(where: { $0.session.title == "AEO HS Setup" }),
                         "listed titles match before the helper returns")
        }
        let olderSession = SessionSearchHit(.object([
            "id": .string("old-session"),
            "name": .string("May POS"),
            "updatedAt": .string("2026-05-13T15:00:00Z"),
            "keywordScore": .number(0.9),
        ]))
        let newerSession = SessionSearchHit(.object([
            "id": .string("new-session"),
            "name": .string("POS complexity"),
            "updatedAt": .string("2026-08-13T16:00:00Z"),
            "keywordScore": .number(0.2),
        ]))
        if let olderSession, let newerSession {
            let newest = SearchRecency.sorted(
                [olderSession, newerSession],
                recency: .newest,
                date: { $0.session.updatedDate ?? $0.session.createdDate },
                score: { $0.score }
            )
            precondition(newest.first?.session.title == "POS complexity",
                         "Newest session lookup puts the latest write first")
        }
    }

    private static func checkTaskRow() {
        precondition(TaskRow(.object(["title": .string("no id")])) == nil,
                     "task rows without id are dropped")
        let row = TaskRow(.object([
            "id": .string("a1b2c3d4e5f6"),
            "ref": .string("quilt-1"),
            "domain": .string("quilt"),
            "title": .string("Ship the tasks pane"),
            "column": .string("inbox"),
            "section": .string("inbox"),
            "due": .bool(true),
            "missed": .bool(true),
            "failed": .bool(false),
            "late": .bool(false),
            "carriedOver": .bool(true),
            "runAt": .string("2026-09-02T14:00:00.000Z"),
        ]))
        precondition(row?.id == "a1b2c3d4e5f6")
        precondition(row?.ref == "quilt-1")
        precondition(row?.title == "Ship the tasks pane")
        precondition(row?.column == "inbox")
        precondition(row?.section == "inbox")
        precondition(row?.due == true)
        precondition(row?.missed == true)
        precondition(row?.failed == false)
        precondition(row?.late == false)
        precondition(row?.carriedOver == true)
        precondition(row?.runAtDate != nil, "ISO runAt must parse")
        let posix = TaskRow(.object([
            "id": .string("posix-runat"),
            "runAt": .string("2026-09-09 18:17"),
        ]))
        precondition(posix?.runAtDate != nil, "Control stamp runAt must parse")
        let older = ServerStatus(["morningBriefGate": .string("ready")])
        precondition(older.tasksGate == nil, "absent tasksGate must stay nil")
        let stamped = ServerStatus(["tasksGate": .string("ready")])
        precondition(stamped.tasksGate == "ready")
    }

    private static func checkSessionListCache() {
        let now = Date()
        let dropped = SessionListCache.indexDropped([
            .init(provider: "claude", mtime: now.addingTimeInterval(-8 * 24 * 3600), size: 100, pinned: false),
            .init(provider: "claude", mtime: now.addingTimeInterval(-30 * 24 * 3600), size: 100, pinned: true),
            .init(provider: "cursor", mtime: now.addingTimeInterval(-3600), size: 100, pinned: false),
            .init(provider: "cursor", mtime: now.addingTimeInterval(-7200), size: 100, pinned: false),
            .init(provider: "cursor", mtime: now.addingTimeInterval(-60), size: 33 * 1024 * 1024, pinned: false),
        ], now: now, window: 7 * 24 * 3600, perProviderCap: 1, listCap: 80, maxFileBytes: 32 * 1024 * 1024)
        precondition(dropped.age == 1, "older-than-window counts must not open a transcript")
        precondition(dropped.limit == 1, "over-cap counts must not open a transcript")
        precondition(dropped.oversized == 1, "oversized counts use size, not body bytes")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cos-session-cache-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = SessionListCache.fileURL(support: directory)
        let savedAt = now.addingTimeInterval(-10)
        let payload: [String: Any] = [
            "savedAt": ISO8601DateFormatter().string(from: savedAt),
            "enabled": true,
            "reason": "",
            "partial": false,
            "dropped": ["age": 1691, "limit": 88, "oversized": 0],
            "sessions": [[
                "id": "cached-row",
                "provider": "cursor",
                "name": "Investigation controls enhancement",
                "workspace": "MU-Chief-Staff",
                "state": "recent",
                "alive": false,
                "pinned": false,
                "createdAt": "2026-09-09T18:40:00Z",
                "updatedAt": "2026-09-09T18:40:00Z",
            ]],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: file, options: .atomic)
        }
        let cache = SessionListCache.load(from: file, now: now)
        precondition(cache?.sessions.count == 1, "cache read path must hydrate list rows")
        precondition(cache?.sessions.first?.title == "Investigation controls enhancement")
        precondition(cache?.dropped.age == 1691)
        precondition(cache?.dropped.limit == 88)
        precondition(cache?.isStale(now: now) == false, "a 10s cache is still fresh for first paint")
        precondition(cache?.isStale(now: now.addingTimeInterval(60)) == true, "stale after 45s still paints, then refreshes")
        precondition(SessionListCache.load(from: file, now: now.addingTimeInterval(8 * 24 * 3600)) == nil,
                     "cache older than 7 days must not block first paint with fossils")
        precondition(SessionListCache.staleAfter == 45)
        precondition(SessionListCache.fileName == "session-list-cache.json")
    }

    private static func checkClaudeSession() {
        let waiting = ClaudeSession(.object([
            "id": .string("sess_1"),
            "name": .string("hidden-name"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("waiting"),
            "waitingFor": .string("user"),
            "alive": .bool(true),
        ]))
        precondition(waiting?.title == "hidden-name")
        precondition(waiting?.stateLabel == "Waiting")
        precondition(ClaudeSession(.object(["workspace": .string("MU-Chief-Staff")])) == nil,
                     "session rows without id are dropped")
        let unnamed = ClaudeSession(.object([
            "id": .string("sess_2"),
            "name": .string("analysis"),
            "workspace": .string(""),
            "state": .string("stale"),
            "alive": .bool(false),
        ]))
        precondition(unnamed?.title == "analysis")
        precondition(unnamed?.stateLabel == "Stale")
        let renamed = ClaudeSession(.object([
            "id": .string("d3786335"),
            "name": .string("Fireflies meeting sync"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("running"),
            "alive": .bool(true),
        ]))
        precondition(renamed?.title == "Fireflies meeting sync")
        precondition(renamed?.providerLabel == "Claude")
        let cursorRow = ClaudeSession(.object([
            "id": .string("a488f8e0"),
            "provider": .string("cursor"),
            "name": .string("Session badges"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(cursorRow?.id == "cursor:a488f8e0")
        precondition(cursorRow?.sessionId == "a488f8e0")
        precondition(cursorRow?.providerLabel == "Cursor")
        let codexRow = ClaudeSession(.object([
            "id": .string("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            "provider": .string("codex"),
            "name": .string("Badge the sessions tab"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(codexRow?.id == "codex:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        precondition(codexRow?.providerLabel == "Codex")
        let stamped = ClaudeSession(.object([
            "id": .string("019e0943-62c4-7643-bcff-1a7be9a52a4c"),
            "provider": .string("codex"),
            "name": .string("Markt POS 2.0 build"),
            "createdAt": .string("2026-05-08T20:24:31Z"),
            "updatedAt": .string("2026-08-13T18:43:00Z"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(stamped?.createdDate != nil)
        precondition(stamped?.updatedDate != nil)
        precondition(stamped?.createdDate ?? .distantFuture < stamped?.updatedDate ?? .distantPast)
        let pinned = ClaudeSession(.object([
            "id": .string("0196aaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            "provider": .string("codex"),
            "name": .string("Jewelry 2.0 Build"),
            "pinned": .bool(true),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(pinned?.pinned == true)
        precondition(cursorRow?.pinned == false)
        let pinnedRow = ClaudeSession(.object([
            "id": .string("019dfe42-d4ba-7152-b5ae-60f600a2675a"),
            "provider": .string("codex"),
            "name": .string("Jewelry 2.0 Build"),
            "pinned": .bool(true),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(pinnedRow?.pinned == true)
        precondition(cursorRow?.pinned == false)
        let recent = ClaudeSession(.object([
            "id": .string("sess_3"),
            "name": .string("Fireflies meeting sync"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(recent?.stateLabel != "Today", "recent is not a date word")
        precondition(recent?.stateLabel == "", "recent has no chip; the date is on clockHint")
        precondition(recent?.showsStateChip == false)
        precondition(waiting?.showsStateChip == true)
        precondition(stamped?.clockHint(clock: .updated) != nil,
                     "a stamped recent row always shows when it was updated")
        precondition(!(stamped?.clockHint(clock: .updated) ?? "").localizedCaseInsensitiveContains("today"),
                     "clockHint must not resurrect the Today lie")
        let closeCreated = ClaudeSession(.object([
            "id": .string("sess_close"),
            "name": .string("Same-day edit"),
            "createdAt": .string("2026-08-19T16:00:00Z"),
            "updatedAt": .string("2026-08-19T17:00:00Z"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(closeCreated?.clockHint(clock: .updated) != nil,
                     "the 36-hour suppression is gone: a 1-hour span still shows Updated")
        let dropped = SessionListDropped(.object([
            "age": .number(412),
            "limit": .number(6),
            "oversized": .number(1),
        ]))
        precondition(dropped.total == 419)
        precondition(dropped.summary == "412 older than 7 days · 6 over the cap · 1 too large not shown")
        precondition(SessionListDropped().summary == nil)
        checkSessionListCache()
        precondition(ClaudeSession.isKeepWarmSessionTitle("ready"))
        precondition(ClaudeSession.isKeepWarmSessionTitle("This is an automated local readiness check. Do not use tools. Reply with exactly"))
        precondition(ClaudeSession.isKeepWarmSessionTitle("ready") && !ClaudeSession.isKeepWarmSessionTitle("Fireflies meeting sync"))
        let warm = ClaudeSession(.object([
            "id": .string("warm1"),
            "name": .string("ready"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(false),
        ]))
        precondition(warm?.isKeepWarm == true)
        precondition(renamed?.isKeepWarm == false)
        let petWaiting = ClaudeSession(.object([
            "id": .string("pet-wait"),
            "name": .string("Waiting on you"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("waiting"),
            "waitingFor": .string("user"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T16:00:00Z"),
            "discussion_summary": .string("Inspecting cos-starter diffs"),
        ]))
        precondition(petWaiting?.isPetVisible == true, "waiting is a live pet session")
        precondition(petWaiting?.discussionSummary == "Inspecting cos-starter diffs")
        precondition(petWaiting?.petSubtitle == "Inspecting cos-starter diffs")
        precondition(petWaiting?.petStateCaption == "Waiting")
        precondition(petWaiting?.isPetWorking == false)
        let petRunning = ClaudeSession(.object([
            "id": .string("pet-run"),
            "name": .string("Live turn"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("running"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T16:02:00Z"),
        ]))
        precondition(petRunning?.isPetWorking == true)
        precondition(petRunning?.petStateCaption == "Running")
        let petIdleAlive = ClaudeSession(.object([
            "id": .string("pet-idle"),
            "name": .string("COS session pet feature"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T16:01:00Z"),
        ]))
        precondition(petIdleAlive?.isPetVisible == true, "an alive idle row still belongs on the pet")
        precondition(petIdleAlive?.isPetWorking == false)
        precondition(petIdleAlive?.petStateCaption == "Idle")
        let petNow = ISO8601DateFormatter().date(from: "2026-08-27T16:03:00Z") ?? Date()
        precondition(petWaiting?.relativeAgeLabel(now: petNow) == "Updated 3m ago")
        let petWarm = ClaudeSession(.object([
            "id": .string("pet-warm"),
            "name": .string("ready"),
            "state": .string("running"),
            "alive": .bool(true),
        ]))
        precondition(petWarm?.isPetVisible == false, "keep-warm never becomes a pet")
        precondition(recent?.isPetVisible == false, "recent without alive is not a pet")
        let visible = ClaudeSession.petVisibleSessions(in: [warm!, recent!, petWaiting!, renamed!])
        precondition(visible.map(\.id) == ["claude:d3786335", "claude:pet-wait"],
                     "a running row sits above waiting even without a newer stamp")
        let petIdleNewer = ClaudeSession(.object([
            "id": .string("pet-claude-stuck"),
            "provider": .string("claude"),
            "name": .string("Plan validation and blocker clearance"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("recent"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T18:51:00Z"),
        ]))
        let petCursorRun = ClaudeSession(.object([
            "id": .string("pet-cursor-live"),
            "provider": .string("cursor"),
            "name": .string("COS session pet feature"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("running"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T18:50:00Z"),
        ]))
        let ranked = ClaudeSession.petVisibleSessions(in: [petIdleNewer!, petCursorRun!])
        precondition(ranked.map(\.id) == ["cursor:pet-cursor-live", "claude:pet-claude-stuck"],
                     "an idle-but-alive Claude row cannot outrank a running Cursor turn")
        precondition(
            ClaudeSession.petPreferredFocus(in: ranked, focusedID: "claude:pet-claude-stuck")?.id
                == "cursor:pet-cursor-live",
            "sticky focus on an idle Claude row yields to the running Cursor session"
        )
        precondition(
            ClaudeSession.petPreferredFocus(in: ranked, focusedID: "cursor:pet-cursor-live")?.id
                == "cursor:pet-cursor-live",
            "sticky focus on the running row is kept"
        )
        precondition(petCursorRun!.petTargetOpensAgentWindow,
                     "the pet target on a Cursor row opens the Agents Window")
        precondition(!petIdleNewer!.petTargetOpensAgentWindow,
                     "the pet target on a Claude row still opens Activity")
        let petCodexRun = ClaudeSession(.object([
            "id": .string("pet-codex-live"),
            "provider": .string("codex"),
            "name": .string("Execute POS Nation SEO fixes"),
            "workspace": .string("MU-Chief-Staff"),
            "state": .string("running"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-27T18:52:00Z"),
        ]))
        let vsCodex = ClaudeSession.petVisibleSessions(in: [petIdleNewer!, petCodexRun!])
        precondition(vsCodex.map(\.id) == ["codex:pet-codex-live", "claude:pet-claude-stuck"],
                     "an idle-but-alive Claude row cannot outrank a running Codex turn")
        precondition(
            ClaudeSession.petPreferredFocus(in: vsCodex, focusedID: "claude:pet-claude-stuck")?.id
                == "codex:pet-codex-live",
            "sticky focus on an idle Claude row yields to the running Codex session"
        )
        precondition(petCodexRun!.petTargetOpensAgentWindow == false,
                     "the pet target on a Codex row still opens Activity")
        let detail = ClaudeSessionDetail(.object([
            "title": .string("Fireflies meeting sync"),
            "cwd": .string("/repo"),
            "branch": .string("main"),
            "sessionId": .string("d3786335"),
            "totalTurns": .number(2),
            "omittedTools": .number(3),
            "omittedSidechain": .number(0),
            "truncated": .bool(false),
            "copyText": .string("# Kickstart: Fireflies meeting sync"),
            "turns": .array([
                .object([
                    "id": .string("1"),
                    "role": .string("user"),
                    "text": .string("Sync Fireflies"),
                    "timestamp": .string(""),
                ]),
                .object([
                    "id": .string("2"),
                    "role": .string("assistant"),
                    "text": .string("Synced the meeting."),
                    "timestamp": .string(""),
                ]),
            ]),
        ]))
        precondition(detail?.title == "Fireflies meeting sync")
        precondition(detail?.turns.count == 2)
        precondition(detail?.turns.first?.isUser == true)
        precondition(detail?.copyText.contains("Kickstart") == true)
        precondition(ClaudeSessionDetail(.object(["title": .string("x")])) == nil,
                     "session detail without turns or copy is dropped")
    }

    private static func checkPetSpriteStore() {
        precondition(PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.png")))
        precondition(PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.PNG")))
        precondition(PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.gif")))
        precondition(!PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.exe")))
        precondition(!PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.svg")))

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pet-sprite-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 1x1 PNG. Copied bytes must match so pixel art is not resampled.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let source = tmp.appendingPathComponent("face.png")
        try! png.write(to: source)
        let support = tmp.appendingPathComponent("support", isDirectory: true)
        let dest = try! PetSpriteStore.install(from: source, into: support)
        precondition(dest.lastPathComponent == "session-pet-sprite.png")
        precondition((try! Data(contentsOf: dest)) == png, "pixel art must be copied, not re-encoded")
        precondition(PetSpriteStore.existingSpriteURL(in: support)?.path == dest.path)

        let empty = tmp.appendingPathComponent("empty.png")
        try! Data().write(to: empty)
        do {
            _ = try PetSpriteStore.install(from: empty, into: support)
            precondition(false, "empty sprite must be refused")
        } catch PetSpriteStore.InstallError.empty {
        } catch {
            precondition(false, "empty sprite must throw InstallError.empty, got \(error)")
        }

        PetSpriteStore.remove(from: support)
        precondition(PetSpriteStore.existingSpriteURL(in: support) == nil)
        precondition(!PetSpriteStore.isAllowedImage(URL(fileURLWithPath: "/tmp/face.zip")))
    }

    private static func checkPetSpritePoses() {
        // D4: completing only shows .done when NOTHING is still working or
        // waiting, and waiting-with-no-running beats the fight ladder.
        precondition(PetSpritePose.resolve(sessionCount: 1, workingCount: 1, waitingCount: 0, focusState: "running", completing: false) == .working)
        precondition(PetSpritePose.resolve(sessionCount: 1, workingCount: 0, waitingCount: 1, focusState: "waiting", completing: false) == .waiting)
        precondition(PetSpritePose.resolve(sessionCount: 1, workingCount: 0, waitingCount: 0, focusState: "idle", completing: false) == .patrol)
        precondition(PetSpritePose.resolve(sessionCount: 2, workingCount: 0, waitingCount: 0, focusState: "idle", completing: false) == .patrol,
                     "two idle-alive sessions are a patrol, not a duel — droids must agree with the ledger")
        precondition(PetSpritePose.resolve(sessionCount: 3, workingCount: 3, waitingCount: 0, focusState: "running", completing: false) == .trio)
        precondition(PetSpritePose.resolve(sessionCount: 4, workingCount: 4, waitingCount: 0, focusState: "running", completing: false) == .swarm)
        precondition(PetSpritePose.resolve(sessionCount: 5, workingCount: 0, waitingCount: 0, focusState: "idle", completing: false) == .patrol,
                     "five idle-alive sessions summon zero droids")
        precondition(PetSpritePose.resolve(sessionCount: 3, workingCount: 1, waitingCount: 0, focusState: "recent", completing: false) == .working,
                     "the 2026-08-30 screenshot: 1 RUNNING over three alive is ONE droid, not a trio")
        precondition(PetSpritePose.resolve(sessionCount: 4, workingCount: 1, waitingCount: 1, focusState: "running", completing: false) == .duel,
                     "one running + one waiting is a duel — in-play count, not alive count")
        precondition(PetSpritePose.resolve(sessionCount: 1, workingCount: 0, waitingCount: 0, focusState: "running", completing: true) == .done)
        precondition(PetSpritePose.resolve(sessionCount: 3, workingCount: 3, waitingCount: 0, focusState: "running", completing: false, attention: true) == .attention)
        precondition(PetSpritePose.resolve(sessionCount: 1, workingCount: 0, waitingCount: 0, focusState: "error", completing: false) == .error)
        precondition(PetSpritePose.resolve(sessionCount: 4, workingCount: 3, waitingCount: 0, focusState: "running", completing: true) == .trio,
                     "one of four finishing must not flash .done over a live fight (three still in play)")
        precondition(PetSpritePose.resolve(sessionCount: 4, workingCount: 0, waitingCount: 0, focusState: "idle", completing: true) == .done)
        precondition(PetSpritePose.resolve(sessionCount: 2, workingCount: 0, waitingCount: 1, focusState: "waiting", completing: true) == .waiting)
        precondition(PetSpritePose.resolve(sessionCount: 4, workingCount: 0, waitingCount: 1, focusState: "waiting", completing: false) == .waiting,
                     "one waiting + three idle-alive is amber, not a swarm")
        // Calm motion (0.5.165): the fight ladder rests, alerts still break
        // through, and — the part that matters — the LEDGER is untouched, so
        // choosing calm never costs a single count.
        for (label, session, working, waiting, focus) in [
            ("one running", 1, 1, 0, "running"),
            ("duel", 2, 2, 0, "running"),
            ("trio", 3, 3, 0, "running"),
            ("swarm", 5, 5, 0, "running"),
            ("waiting", 2, 0, 1, "waiting"),
            ("idle-alive", 3, 0, 0, "recent"),
        ] as [(String, Int, Int, Int, String)] {
            let loud = PetSpritePose.resolve(
                sessionCount: session, workingCount: working, waitingCount: waiting,
                focusState: focus, completing: false)
            let calm = PetSpritePose.resolve(
                sessionCount: session, workingCount: working, waitingCount: waiting,
                focusState: focus, completing: false, calm: true)
            precondition(calm == .idle,
                         "calm motion must rest on idle for \(label), got \(calm)")
            if session > 1 {
                precondition(loud != calm,
                             "\(label) must actually differ from calm, or the fixture proves nothing")
            }
        }
        // Completing flashes success loudly; calm keeps it quiet.
        precondition(PetSpritePose.resolve(
            sessionCount: 1, workingCount: 0, waitingCount: 0, focusState: "running",
            completing: true, calm: true) == .idle)
        // Alerts are NOT a motion preference: both still break through.
        precondition(PetSpritePose.resolve(
            sessionCount: 3, workingCount: 3, waitingCount: 0, focusState: "error",
            completing: false, calm: true) == .error,
            "an error must still reach the figure in calm motion")
        precondition(PetSpritePose.resolve(
            sessionCount: 3, workingCount: 3, waitingCount: 0, focusState: "running",
            completing: false, attention: true, calm: true) == .attention,
            "attention must still reach the figure in calm motion")
        // calmed() is total: every pose has a calm answer, and only the two
        // alert poses survive it.
        for pose in PetSpritePose.allCases {
            let calm = PetSpritePose.calmed(pose)
            precondition(calm == .idle || calm == .error || calm == .attention,
                         "calmed(\(pose)) escaped the calm set as \(calm)")
        }
        // Calm changes the FIGURE only. The ledger is computed from the same
        // sessions and must be byte-identical either way — the entire promise
        // is "lower motion, same information".
        func fleet(_ id: String, _ state: String) -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string(id), "name": .string(id), "workspace": .string("w"),
                "state": .string(state), "alive": .bool(true),
            ]))!
        }
        let sessions = [fleet("a", "running"), fleet("b", "running"),
                        fleet("c", "waiting"), fleet("d", "recent")]
        let chips = [PetCompletion(id: "claude:x", sessionId: "x", name: "x", provider: "claude",
                                   workspace: "w", finishedAt: Date(), seen: false)]
        let ledger = PetLedger.resolve(sessions: sessions, completions: chips)
        precondition(ledger.running == 2 && ledger.waiting == 1 && ledger.done == 1,
                     "the ledger must report the fleet regardless of motion preference")
        precondition(ledger.caption == "1 WAITING · 2 RUNNING · 1 DONE",
                     "calm motion must not change one character of the status caption")
        // 0.5.316: WAITING is absent at 0 and present at 1 or more.
        let idleLedger = PetLedger.resolve(sessions: [fleet("a", "running"), fleet("d", "recent")], completions: chips)
        let twoWaiting = PetLedger.resolve(sessions: [fleet("c", "waiting"), fleet("e", "waiting")], completions: [])
        precondition(ledger.showsWaitingPill && twoWaiting.showsWaitingPill && !idleLedger.showsWaitingPill
                        && !PetLedger(running: 0, waiting: 0, done: 8, unseen: 0).showsWaitingPill,
                     "the WAITING pill shows only while a session waits")
        // 0.5.316 (Miles 15:55): DONE is absent at 0 unless its own list is open, present at 1 or more.
        let noneDone = PetLedger(running: 2, waiting: 0, done: 0, unseen: 0)
        precondition(!noneDone.showsDonePill(listOpen: false) && noneDone.showsDonePill(listOpen: true)
                        && PetLedger(running: 0, waiting: 0, done: 1, unseen: 1).showsDonePill(listOpen: false)
                        && ledger.showsDonePill(listOpen: false),
                     "the DONE pill shows only while something finished is listed or its list is open")

        precondition(PetSpritePose.matching(fileName: "01-idle-strip.png") == .idle)
        precondition(PetSpritePose.matching(fileName: "02-search-strip-alpha.png") == .waiting)
        precondition(PetSpritePose.matching(fileName: "03-grep-strip-alpha.png") == .working)
        precondition(PetSpritePose.matching(fileName: "04-combat-strip-alpha.png") == .swarm)
        precondition(PetSpritePose.matching(fileName: "05-success-strip.png") == .done)
        precondition(PetSpritePose.matching(fileName: "02-lightsaber-run-v2.png") == .working)
        precondition(PetSpritePose.matching(fileName: "03-droid-combat-v2.png") == .duel)
        precondition(PetSpritePose.matching(fileName: "01-core-agent-states-v2.png") == nil)
        precondition(PetSpritePose.matching(fileName: "00-master-turnaround.png") == nil)

        var kit = PetSpriteKit()
        kit.poses[.swarm] = [rgbImage(width: 2, height: 2) { _, _ in (10, 10, 10, 255) }]
        precondition(kit.frames(for: .duel).count == 1, "a V1 combat strip must cover a two-session duel")
        precondition(kit.frames(for: .patrol).isEmpty, "patrol must not invent frames")

        let board = rgbImage(width: 4, height: 2) { x, y in
            (UInt8(x * 60 + 20), UInt8(y * 80 + 40), 200, 255)
        }
        let cells = PetSpriteStrip.sliceGrid(board, columns: 2, rows: 2)
        precondition(cells.count == 4, "a 2x2 board must yield 4 cells")
        for cell in cells {
            guard let cg = PetSpriteStrip.raster(cell) else {
                preconditionFailure("grid cell must rasterize")
            }
            precondition(cg.width == 2)
            precondition(cg.height == 1)
        }

        let strip = rgbImage(width: 6, height: 1) { x, _ in
            (UInt8(x * 40), 0, 255, 255)
        }
        let frames = PetSpriteStrip.slice(strip, frames: 6)
        precondition(frames.count == 6, "a 6-wide strip must yield 6 frames")
        for frame in frames {
            guard let cg = PetSpriteStrip.raster(frame) else {
                preconditionFailure("sliced frame must rasterize")
            }
            precondition(cg.width == 1, "each frame of a 6x1 strip is 1px wide, got \(cg.width)")
            precondition(cg.height == 1)
        }

        let paper = rgbImage(width: 5, height: 5) { x, y in
            if x == 2 && y == 2 { return (10, 10, 10, 255) }
            return (254, 254, 254, 255)
        }
        precondition(PetSpriteAlpha.needsPaperKnockout(paper))
        let cleaned = PetSpriteAlpha.knockOutEdgePaper(paper)
        let corner = rgbaPixel(cleaned, x: 0, y: 0)
        precondition(corner.3 < 16, "edge paper must become transparent, got alpha \(corner.3)")
        let center = rgbaPixel(cleaned, x: 2, y: 2)
        precondition(center.3 > 200, "interior ink must stay, got alpha \(center.3)")
        precondition(center.0 < 40, "interior ink must stay dark, got \(center.0)")

        let checker = rgbImage(width: 5, height: 5) { x, y in
            if x == 2 && y == 2 { return (10, 10, 10, 255) }
            return (200, 200, 200, 255)
        }
        precondition(PetSpriteAlpha.needsPaperKnockout(checker), "checkerboard gray is paper")

        let pole = rgbImage(width: 2, height: 300) { _, y in
            if y < 40 { return (220, 20, 20, 255) }
            if y > 259 { return (20, 20, 220, 255) }
            return (20, 180, 20, 255)
        }
        let scaled = PetSpriteStrip.fitHeight(pole, maxHeight: 256)
        let top = rgbaPixel(scaled, x: 0, y: 0)
        let bottom = rgbaPixel(scaled, x: 0, y: 255)
        precondition(top.0 > 150 && top.2 < 80, "fitHeight must keep the top red, got \(top)")
        precondition(bottom.2 > 150 && bottom.0 < 80, "fitHeight must keep the bottom blue, got \(bottom)")

        let padded = rgbImage(width: 80, height: 80) { x, y in
            if (37...42).contains(x) && (37...42).contains(y) { return (10, 10, 10, 255) }
            return (254, 254, 254, 255)
        }
        let cropped = PetSpriteStrip.cropOpaque(PetSpriteAlpha.knockOutEdgePaper(padded))
        guard let cropCG = PetSpriteStrip.raster(cropped) else {
            preconditionFailure("cropped sprite must rasterize")
        }
        precondition(cropCG.height < 60, "crop must drop the empty cell, got \(cropCG.height)")
        precondition(cropCG.width < 60, "crop must drop the empty cell, got \(cropCG.width)")

        let islandBoard = rgbImage(width: 40, height: 8) { x, _ in
            let inBlob = (2..<8).contains(x) || (12..<18).contains(x)
                || (22..<28).contains(x) || (32..<38).contains(x)
            return inBlob ? (10, 10, 10, 255) : (0, 0, 0, 0)
        }
        let islands = PetSpriteStrip.sliceRowByIslands(islandBoard, count: 4)
        precondition(islands.count == 4, "uneven scenes must split on gutters, got \(islands.count)")

        var cineKit = PetSpriteKit()
        cineKit.poses[.trio] = [rgbImage(width: 2, height: 2) { _, _ in (10, 10, 10, 255) }]
        cineKit.cinematic = (0..<4).map { i in
            rgbImage(width: 2, height: 2) { _, _ in (UInt8(40 + i * 40), 10, 10, 255) }
        }
        // Trio animates rather than showing the still, but climbs the ladder
        // only to its own rung — playing all four made three sessions and five
        // identical and showed the lone patrol scene during a three-way.
        precondition(cineKit.frames(for: .trio).count == 3,
                     "three-session fight must animate the ladder up to trio")
        precondition(cineKit.frames(for: .swarm).count == 4,
                     "swarm plays the full ladder")

        // A direct multi-frame combat strip is more specific than the ladder.
        // V3 packs install animated trio/swarm poses beside the bundled
        // cinematic, so the direct strips must not be shadowed forever.
        cineKit.poses[.trio] = (0..<6).map { i in
            rgbImage(width: 2, height: 2) { _, _ in (10, UInt8(40 + i * 20), 10, 255) }
        }
        cineKit.poses[.swarm] = (0..<6).map { i in
            rgbImage(width: 2, height: 2) { _, _ in (10, 10, UInt8(40 + i * 20), 255) }
        }
        precondition(cineKit.frames(for: .trio).count == 6,
                     "direct animated trio must beat the cinematic ladder")
        precondition(cineKit.frames(for: .swarm).count == 6,
                     "direct animated swarm must beat the cinematic ladder")

        let colored = rgbImage(width: 4, height: 4) { x, y in
            let col = x / 2
            let row = y / 2
            if row == 0 && col == 0 { return (220, 20, 20, 255) }
            if row == 0 && col == 1 { return (20, 220, 20, 255) }
            if row == 1 && col == 0 { return (20, 20, 220, 255) }
            return (220, 220, 20, 255)
        }

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pet-pack-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let search = tmp.appendingPathComponent("02-search-strip.png")
        let searchAlpha = tmp.appendingPathComponent("02-search-strip-alpha.png")
        let combat = tmp.appendingPathComponent("04-combat-strip-alpha.png")
        try! pngData(strip).write(to: search)
        // Spaced 8-scene strip: installPose must record the natural island
        // count, and here nature and the manifest agree at 8.
        let spacedStrip = rgbImage(width: 160, height: 8) { x, _ in
            let inBlob = (x % 20) < 8 && x / 20 < 8
            return inBlob ? (10, 10, 10, 255) : (0, 0, 0, 0)
        }
        try! pngData(spacedStrip).write(to: searchAlpha)
        try! pngData(strip).write(to: combat)
        let scanned = PetSpritePack.scanFiles(in: tmp)
        let waiting = scanned.first { $0.pose == .waiting }
        let swarm = scanned.first { $0.pose == .swarm }
        precondition(waiting?.url.lastPathComponent == "02-search-strip-alpha.png",
                     "an alpha strip wins over the baked original")
        precondition(swarm?.frames == 10, "combat defaults to 10 frames")

        let boardFile = tmp.appendingPathComponent("01-core-agent-states-v2.png")
        try! pngData(board).write(to: boardFile)
        let recognized = PetSpritePack.recognizedBoard(boardFile)
        precondition(recognized?.columns == 6 && recognized?.rows == 2)
        precondition(recognized?.cells.count == 12)

        let gridSupport = tmp.appendingPathComponent("grid-support", isDirectory: true)
        try! PetSpriteStore.installGrid(
            from: boardFile,
            columns: 2,
            rows: 2,
            cells: [(.idle, 0), (.error, 3)],
            into: gridSupport
        )
        precondition(PetSpriteStore.existingPoseURL(.idle, in: gridSupport) != nil)
        precondition(PetSpriteStore.existingPoseURL(.error, in: gridSupport) != nil)
        precondition(PetSpriteStore.loadStateMap(in: gridSupport)[.error]?.frames == 1)

        let colorFile = tmp.appendingPathComponent("color-grid.png")
        try! pngData(colored).write(to: colorFile)
        let colorSupport = tmp.appendingPathComponent("color-support", isDirectory: true)
        try! PetSpriteStore.installGrid(
            from: colorFile,
            columns: 2,
            rows: 2,
            cells: [(.idle, 0), (.error, 3)],
            into: colorSupport
        )
        let idleInstalled = NSImage(contentsOf: PetSpriteStore.existingPoseURL(.idle, in: colorSupport)!)!
        guard let idleCG = PetSpriteStrip.raster(idleInstalled) else {
            preconditionFailure("installed idle cell must rasterize")
        }
        let idlePix = rgbaPixel(idleInstalled, x: idleCG.width / 2, y: idleCG.height / 2)
        precondition(idlePix.0 > 150 && idlePix.2 < 80,
                     "top-left cell must stay red and upright after install, got \(idlePix)")

        let manifest = """
        {"poses":{"idle":{"file":"02-search-strip.png","frames":4}}}
        """.data(using: .utf8)!
        try! manifest.write(to: tmp.appendingPathComponent("manifest.json"))
        let loaded = try! PetSpritePack.load(from: tmp)
        precondition(loaded.contains { $0.pose == .idle && $0.frames == 4 },
                     "manifest frames win over filename defaults")

        let support = tmp.appendingPathComponent("support", isDirectory: true)
        let dest = try! PetSpriteStore.installPose(.waiting, from: searchAlpha, frames: 8, into: support)
        precondition(dest.lastPathComponent == "session-pet-waiting.png")
        let map = PetSpriteStore.loadStateMap(in: support)
        precondition(map[.waiting]?.frames == 8)
        PetSpriteStore.setFrames(.waiting, frames: 5, in: support)
        precondition(PetSpriteStore.loadStateMap(in: support)[.waiting]?.frames == 5)
        try! checkPackActivation(home: tmp, source: tmp, strip: searchAlpha)
        print("COS Control: pet sprite poses passed")
    }

    private static func checkPackActivation(home: URL, source: URL, strip: URL) throws {
        let fm = FileManager.default
        let root = PetSpriteStore.applicationSupportDirectory(home: home)
        let cache = SessionListCache.fileURL(support: root)
        let nested = root.appendingPathComponent("Meetings/notes.md")
        try fm.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("previous contents".utf8)
        for file in [cache, nested, root.appendingPathComponent(PetSpriteStore.cinematicFileName)] {
            try original.write(to: file)
        }
        precondition(PetSpriteStore.supportDirectory(home: home) == root)
        let legacyPose = root.appendingPathComponent(PetSpriteStore.poseFileName(.waiting))
        try fm.copyItem(at: strip, to: legacyPose)
        precondition(PetSpriteStore.loadStateMap(in: root)[.waiting] != nil)
        let manifest = source.appendingPathComponent("manifest.json")
        func declare(_ files: [String: String]) throws {
            let poses = files.mapValues { ["file": $0, "frames": 8] as [String: Any] }
            try JSONSerialization.data(withJSONObject: ["poses": poses]).write(to: manifest)
        }
        try declare(["idle": strip.lastPathComponent, "working": strip.lastPathComponent])
        try PetSpriteStore.installPack(from: source, in: root)
        let active = PetSpriteStore.supportDirectory(home: home)
        precondition(active != root)
        let map = PetSpriteStore.loadStateMap(in: active)
        precondition(map[.idle]?.frames == 8 && map[.working]?.frames == 8)
        precondition(!fm.fileExists(atPath: active.appendingPathComponent(PetSpriteStore.cinematicFileName).path))
        let oldMap = try Data(contentsOf: active.appendingPathComponent(PetSpriteStore.stateFileName))
        for broken in ["missing.png", "broken.png"] {
            try declare(["idle": strip.lastPathComponent, "working": broken])
            if broken == "broken.png" { try original.write(to: source.appendingPathComponent(broken)) }
            do {
                try PetSpriteStore.installPack(from: source, in: root)
                preconditionFailure("incomplete pack was accepted")
            } catch {}
            precondition(try! Data(contentsOf: active.appendingPathComponent(PetSpriteStore.stateFileName)) == oldMap)
        }
        try declare(["idle": strip.lastPathComponent])
        try PetSpriteStore.installPack(from: manifest, in: root)
        precondition(Set(PetSpriteStore.loadStateMap(in: active).keys) == [.idle])
        PetSpriteStore.removeAll(from: active)
        precondition(PetSpriteStore.loadStateMap(in: active).isEmpty)
        precondition(PetSpriteStore.supportDirectory(home: home) == active)
        precondition(fm.fileExists(atPath: legacyPose.path))
        // A pre-existing unowned folder at the reserved name must survive as well.
        try fm.moveItem(at: active, to: home.appendingPathComponent("previous-pack"))
        try fm.createDirectory(at: active, withIntermediateDirectories: false)
        let other = active.appendingPathComponent("notes.txt")
        try original.write(to: other)
        do {
            try PetSpriteStore.installPack(from: source, in: root)
            preconditionFailure("an unowned folder was replaced")
        } catch {}
        for file in [cache, nested, other, root.appendingPathComponent(PetSpriteStore.cinematicFileName)] {
            precondition(try! Data(contentsOf: file) == original)
        }
        // Exercise reset on the fallback legacy layout with an outdated state map.
        precondition(PetSpriteStore.supportDirectory(home: home) == root)
        let unrelated = root.appendingPathComponent("meeting-cover.png")
        try original.write(to: unrelated)
        let state = ["poses": ["idle": ["file": unrelated.lastPathComponent], "working": ["file": "Meetings/notes.md"]]]
        try JSONSerialization.data(withJSONObject: state).write(to: root.appendingPathComponent(PetSpriteStore.stateFileName))
        PetSpriteStore.removeAll(from: root)
        for file in [cache, nested, other, unrelated] { precondition(try! Data(contentsOf: file) == original) }
        precondition(!fm.fileExists(atPath: legacyPose.path))
        precondition(try! fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".sprite-pack-") })
    }

    private static func rgbImage(
        width: Int,
        height: Int,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) -> NSImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let index = (y * width + x) * 4
                pixels[index] = r
                pixels[index + 1] = g
                pixels[index + 2] = b
                pixels[index + 3] = a
            }
        }
        let data = Data(pixels) as CFData
        let provider = CGDataProvider(data: data)!
        let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }

    private static func pngData(_ image: NSImage) -> Data {
        let tiff = image.tiffRepresentation!
        let rep = NSBitmapImageRep(data: tiff)!
        return rep.representation(using: .png, properties: [:])!
    }

    private static func rgbaPixel(_ image: NSImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        guard let cg = PetSpriteStrip.raster(image) else { return (0, 0, 0, 0) }
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        // A bitmap-context draw is orientation-true: buffer row 0 IS the top
        // scanline. This reader used to invert the row (height-1-y), which
        // cancelled the pipeline's own spurious flip — green tests, upside-down
        // production. Read raster order; never re-add the inversion.
        let index = (y * cg.width + x) * 4
        return (pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3])
    }

    private static func checkPetSize() {
        let medium = PetSize.load(preset: nil, pixels: nil)
        precondition(medium.preset == .medium)
        precondition(medium.pixels == 64, "medium is the original sprite size")
        precondition(PetSize.load(preset: "small", pixels: nil).pixels == 48,
                     "small is 25 percent under medium")
        precondition(PetSize.load(preset: "large", pixels: nil).pixels == 80,
                     "large is 25 percent over medium")
        let custom = PetSize.load(preset: "custom", pixels: 72)
        precondition(custom.preset == .custom)
        precondition(custom.pixels == 72)
        precondition(PetSize.load(preset: "custom", pixels: 12).pixels == 32,
                     "custom pixels clamp at the floor")
        precondition(PetSize.load(preset: "custom", pixels: 400).pixels == 128,
                     "custom pixels clamp at the ceiling")
        precondition(PetSize.load(preset: "CUSTOM", pixels: 90).pixels == 90)
        precondition(PetSize.load(preset: "huge", pixels: 90).preset == .medium,
                     "an unknown preset falls back to medium")
        precondition(abs(PetSize.load(preset: "small", pixels: nil).scale - 0.75) < 0.001)
        precondition(PetSize.load(preset: "medium", pixels: nil).length(248) == 248)
        let hidden = CGRect(x: 12, y: -401, width: 310, height: 362)
        let primary = CGRect(x: 0, y: 0, width: 2880, height: 1590)
        let healed = PetPanelFrame.clamped(hidden, screens: [primary])
        precondition(primary.intersects(healed),
                     "an off-screen pet frame must snap back onto a display")
        precondition(healed.minY >= primary.minY)
        // Which rows the slot must disambiguate. Pure, so this is executed
        // rather than grepped (Miles, 2026-09-01).
        let dupPair = PetRowIdentity.indistinguishable([
            (id: "a", name: "Codex session", workspace: "MU-Chief-Staff"),
            (id: "b", name: "Codex session", workspace: "MU-Chief-Staff"),
            (id: "c", name: "Fireflies meeting sync", workspace: "MU-Chief-Staff"),
        ])
        precondition(dupPair == ["a", "b"],
                     "rows sharing a name AND a workspace must both be flagged; got \(dupPair)")
        // Same name, DIFFERENT workspace: the workspace already tells them
        // apart, so neither row may lose it.
        precondition(PetRowIdentity.indistinguishable([
            (id: "a", name: "Codex session", workspace: "MU-Chief-Staff"),
            (id: "b", name: "Codex session", workspace: "cos-glasses-app"),
        ]).isEmpty, "a shared name across different workspaces is not ambiguous")
        // An empty name is not a name; it must never group rows together.
        precondition(PetRowIdentity.indistinguishable([
            (id: "a", name: "", workspace: "w"),
            (id: "b", name: "   ", workspace: "w"),
        ]).isEmpty, "blank names must not be treated as a shared identity")
        // Three-way collision — the live index had eight.
        precondition(PetRowIdentity.indistinguishable([
            (id: "a", name: "You match a search query", workspace: "w"),
            (id: "b", name: "You match a search query", workspace: "w"),
            (id: "c", name: "You match a search query", workspace: "w"),
        ]).count == 3, "every member of a collision group is flagged, not just the extras")
        // Whitespace must not create a false distinction.
        precondition(PetRowIdentity.indistinguishable([
            (id: "a", name: "Codex session ", workspace: "w"),
            (id: "b", name: "Codex session", workspace: " w"),
        ]) == ["a", "b"], "names and workspaces are compared trimmed")
        // The clock label is time-only and stable for a fixed locale/zone.
        // Built from components, not a magic epoch — the first attempt hardcoded
        // one and was two hours out, which the assertion caught.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let stamp = utc.date(from: DateComponents(
            year: 2026, month: 9, day: 1, hour: 14, minute: 41))!
        let clock = PetRowIdentity.clockLabel(
            stamp, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        precondition(clock.contains("41") && (clock.contains("PM") || clock.contains("pm")),
                     "the slot's clock label must read as a wall-clock time; got \(clock)")
        precondition(!clock.contains("2026") && !clock.contains("Sep"),
                     "the clock label must be time-only — the 57pt slot has no room for a date")

        let parked = CGRect(x: 2500, y: 40, width: 260, height: 180)
        precondition(PetPanelFrame.clamped(parked, screens: [primary]) == parked,
                     "an on-screen pet frame stays put")

        // The parked figure must not move when a list opens. The panel is
        // anchored by its BOTTOM edge and the menu grows UPWARD, so the figure
        // holds still and the list appears above it. Sliding down is correct in
        // exactly one case: parked so high that the open menu would leave the
        // display (Miles, 2026-09-01).
        let shortScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let collapsed = CGSize(width: 490, height: 249)
        let opened = CGSize(width: 490, height: 640)

        // Parked at the BOTTOM: the figure must not move at all, and the menu
        // must not push it off the display. This is the case that regressed.
        let lowPark = CGPoint(x: 400, y: 0)
        let lowClosed = PetPanelFrame.positioned(size: collapsed, anchor: lowPark, screens: [shortScreen])
        let lowOpen = PetPanelFrame.positioned(size: opened, anchor: lowPark, screens: [shortScreen])
        precondition(lowClosed.minY == lowPark.y && lowOpen.minY == lowPark.y,
                     "a bottom-parked figure moved when the menu opened: bottom went from "
                     + "\(lowClosed.minY) to \(lowOpen.minY); it gets pushed off the display")
        precondition(lowOpen.maxY > lowClosed.maxY,
                     "the menu must grow UPWARD, above the figure")
        precondition(lowOpen.height == opened.height,
                     "a panel with room above it must not be shrunk")

        // Mid-screen park with room above: identical rule, nothing moves.
        let midPark = CGPoint(x: 400, y: 200)
        precondition(PetPanelFrame.positioned(size: opened, anchor: midPark, screens: [shortScreen])
                     == CGRect(origin: midPark, size: opened),
                     "a panel that already fits must be returned untouched")

        // Parked at the TOP: here, and only here, the panel slides down so the
        // menu stays on screen.
        // Closed (249) fits at y=640; open (640) does not. That is precisely the
        // "parked at the top" case and nothing else.
        let highPark = CGPoint(x: 400, y: 640)
        let highOpen = PetPanelFrame.positioned(size: opened, anchor: highPark, screens: [shortScreen])
        precondition(highOpen.maxY <= shortScreen.maxY,
                     "an open menu must never run off the top of the display")
        precondition(highOpen.minY < highPark.y,
                     "a top-parked figure is expected to slide down to keep the menu on screen")
        precondition(highOpen.height == opened.height,
                     "the top-parked case moves the panel; it must not also shrink it")

        // Closing returns to exactly where it was parked, from either case.
        precondition(PetPanelFrame.positioned(size: collapsed, anchor: highPark, screens: [shortScreen])
                     == CGRect(origin: highPark, size: collapsed),
                     "closing must land back on the parked frame")
    }

    /// Agents list rows, not Cursor window titles. Contains matching against
    /// windows raises the IDE because the workspace name sits in both.
    // MARK: - Pet sprite pipeline (executable, not source-grep)

    /// Opaque violet ink block: passes isSpriteInk (alpha high, saturated, not paper).
    private static func spriteProbe(
        width: Int,
        height: Int,
        blobs: [(x: Int, w: Int, y: Int, h: Int)],
        gray: Bool = false
    ) -> NSImage {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32
        ) else { preconditionFailure("probe rep") }
        let clear = NSColor(calibratedRed: 0, green: 0, blue: 0, alpha: 0)
        let ink = gray
            ? NSColor(calibratedRed: 0.42, green: 0.43, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.25, green: 0.16, blue: 0.55, alpha: 1)
        for y in 0..<height {
            for x in 0..<width { rep.setColor(clear, atX: x, y: y) }
        }
        for blob in blobs {
            for y in blob.y..<min(height, blob.y + blob.h) {
                for x in blob.x..<min(width, blob.x + blob.w) { rep.setColor(ink, atX: x, y: y) }
            }
        }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    private static func inkFraction(_ image: NSImage, topHalf: Bool) -> Double {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return -1 }
        let h = rep.pixelsHigh
        let w = rep.pixelsWide
        let rows = topHalf ? 0..<(h / 2) : (h / 2)..<h
        var hits = 0
        var total = 0
        for y in rows {
            for x in 0..<w {
                total += 1
                if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 { hits += 1 }
            }
        }
        return total == 0 ? -1 : Double(hits) / Double(total)
    }

    private static func checkPetSpritePipeline() {
        // ORIENTATION: ink lives ONLY in the top rows. Every public transform
        // must keep it there — one spurious flip in a buffer round trip shipped
        // upside-down duel scenes on 0.5.111.
        let topHeavy = spriteProbe(width: 64, height: 48, blobs: [(x: 4, w: 56, y: 4, h: 16)])
        let scaled = PetSpriteStrip.fitHeight(topHeavy, maxHeight: 24)
        precondition(inkFraction(scaled, topHalf: true) > 0.4,
                     "fitHeight lost the top-heavy ink: vertical flip in the buffer round trip")
        precondition(inkFraction(scaled, topHalf: false) < 0.05,
                     "fitHeight moved ink to the bottom: vertical flip in the buffer round trip")
        let cropped = PetSpriteStrip.cropOpaque(topHeavy, paddingRatio: 0.1)
        precondition(cropped.size.height < topHeavy.size.height,
                     "cropOpaque did not trim the empty bottom")
        precondition(inkFraction(cropped, topHalf: true) > 0.2,
                     "cropOpaque cropped the mirrored region: bbox measured on a flipped buffer")
        let prepared = PetSpriteStrip.prepare(topHeavy, frames: 1)
        precondition(inkFraction(prepared.image, topHalf: true) > inkFraction(prepared.image, topHalf: false),
                     "prepare flipped a top-heavy sprite")

        // VALLEY GATE. Both halves are mutation-checked: reverting the gate or
        // widening the window back to width/(count*3) must fail here. Earlier
        // fixtures could not tell the versions apart — one had perfectly empty
        // windows (the gate is a no-op), another uniform ink (the tie-break
        // already returned centre) — so seven mutations survived, including
        // deleting the gate outright.
        //
        // Case A: the emptiest column in the window is INKED and only mildly
        // better than the grid column (8 rows vs 12 of 100). The gate keeps the
        // authored cut; the old rule slid onto the thin spot.
        // Segments, not overlaps: spriteProbe only ADDS ink, so a "thin spot"
        // drawn on top of the bridge is not thinner at all.
        let mildlyBetter = spriteProbe(width: 400, height: 100, blobs: [
            (x: 10, w: 161, y: 10, h: 80),    // figure one, ends at 170
            (x: 171, w: 43, y: 44, h: 12),    // bridge, 12 rows, through the grid cut at 200
            (x: 214, w: 12, y: 46, h: 8),     // 8 rows — better, but not clearly so
            (x: 226, w: 4, y: 44, h: 12),     // bridge resumes
            (x: 230, w: 160, y: 10, h: 80),   // figure two
        ])
        do {
            let f = PetSpriteStrip.sliceStripByValleys(mildlyBetter, frames: 2)
            precondition(f.count == 2, "declared count survives")
            precondition(abs(Int(f[0].size.width) - 200) <= 1,
                         "a merely-thinner column must not pull the cut off the grid, got \(Int(f[0].size.width))")
        }

        // Case B: the only clean column sits outside cell/6 but inside the old
        // width/(count*3) sweep. The narrow window must not reach it.
        var farBlobs: [(x: Int, w: Int, y: Int, h: Int)] = [(x: 10, w: 180, y: 10, h: 80)]
        for x in stride(from: 190, to: 249, by: 1) { farBlobs.append((x: x, w: 1, y: 40, h: 20)) }
        farBlobs.append((x: 252, w: 140, y: 10, h: 80))
        let farValley = spriteProbe(width: 400, height: 100, blobs: farBlobs)
        do {
            let f = PetSpriteStrip.sliceStripByValleys(farValley, frames: 2)
            precondition(f.count == 2, "declared count survives")
            precondition(Int(f[0].size.width) < 240,
                         "the cut reached a column the narrow window excludes, got \(Int(f[0].size.width))")
        }

        // Case C: a genuine gap NEAR the grid cut still moves the cut, and both
        // figures survive whole.
        let realValley = spriteProbe(width: 400, height: 100, blobs: [
            (x: 10, w: 200, y: 10, h: 80),
            (x: 232, w: 158, y: 10, h: 80),
        ])
        do {
            let moved = PetSpriteStrip.sliceStripByValleys(realValley, frames: 2)
            precondition(moved.count == 2, "declared count survives a real valley")
            precondition(Int(moved[0].size.width) != 200,
                         "a genuine gap must pull the cut off the grid position")
            guard let b = PetSpriteStrip.inkBounds(moved[0]), let c = PetSpriteStrip.inkBounds(moved[1]) else {
                preconditionFailure("both valley frames must hold ink")
            }
            precondition(b.w == 200, "figure one was clipped, kept \(b.w) of 200 px")
            precondition(c.w == 158, "figure two was clipped, kept \(c.w) of 158 px")
        }

        // CELL BOARDS: islands + gap merge, forced to the manifest cell count.
        // The narrow 'bolt' 20px from scene one must ride with it.
        let strip = spriteProbe(width: 1600, height: 100, blobs: [
            (x: 80, w: 240, y: 20, h: 60),
            (x: 340, w: 40, y: 30, h: 20),
            (x: 700, w: 240, y: 20, h: 60),
            (x: 1200, w: 240, y: 20, h: 60),
        ])
        let forced = PetSpriteStrip.sliceRowByIslands(strip, count: 3, forceCount: true)
        precondition(forced.count == 3, "forceCount 3 failed on a 3-scene board")
        let forcedPair = PetSpriteStrip.sliceRowByIslands(strip, count: 2, forceCount: true)
        precondition(forcedPair.count == 2, "forceCount must merge closest scenes down to the cell count")

        // STRIPS: the declared frame count is intent. Cuts nudge to empty
        // valleys, so the bolt stays with scene one and no figure is bisected.
        let valley = PetSpriteStrip.sliceStripByValleys(strip, frames: 3)
        precondition(valley.count == 3, "valley slice must honor the declared frame count")
        precondition(valley[0].size.width > 380 && valley[0].size.width < 700,
                     "first cut must land in the empty span past the bolt, got width \(valley[0].size.width)")
        for frame in valley {
            precondition(inkFraction(frame, topHalf: true) + inkFraction(frame, topHalf: false) > 0,
                         "every valley frame keeps its scene")
        }
        let solid = spriteProbe(width: 160, height: 8, blobs: [(x: 0, w: 160, y: 0, h: 8)])
        precondition(PetSpriteStrip.sliceStripByValleys(solid, frames: 8).count == 8,
                     "continuous art must degrade to the equal slice")
        let prep = PetSpriteStrip.prepare(strip, frames: 3)
        precondition(prep.frames == 3,
                     "prepare must report the stitched frame count, got \(prep.frames)")

        // EDGE-SLIVER SUPPRESSION: a cut through a figure leaves truncated
        // neighbor content at the frame edge; it must be erased, while the
        // primary figure survives even when it reaches the edge itself.
        let bled = spriteProbe(width: 200, height: 40, blobs: [
            (x: 0, w: 10, y: 8, h: 24),
            (x: 60, w: 80, y: 8, h: 24),
            (x: 192, w: 8, y: 8, h: 24),
        ])
        let clean = PetSpriteStrip.suppressTruncatedEdgeSlivers(bled)
        do {
            guard let tiff = clean.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("suppressed frame must rasterize")
            }
            precondition((rep.colorAt(x: 4, y: 20)?.alphaComponent ?? 1) < 0.1,
                         "left edge sliver must be erased")
            precondition((rep.colorAt(x: 196, y: 20)?.alphaComponent ?? 1) < 0.1,
                         "right edge sliver must be erased")
            precondition((rep.colorAt(x: 100, y: 20)?.alphaComponent ?? 0) > 0.5,
                         "the primary figure must survive sliver suppression")
        }
        // The hero touches the edge AND a second component exists, so the
        // filter is genuinely exercised (a one-blob frame returns early and
        // asserts nothing).
        let edgeHero = spriteProbe(width: 200, height: 40, blobs: [
            (x: 0, w: 120, y: 8, h: 24),
            (x: 150, w: 10, y: 18, h: 6),
        ])
        do {
            guard let tiff = PetSpriteStrip.suppressTruncatedEdgeSlivers(edgeHero).tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("edge-hero frame must rasterize")
            }
            precondition((rep.colorAt(x: 4, y: 20)?.alphaComponent ?? 0) > 0.5,
                         "a primary figure touching the edge is the subject, not a sliver")
        }
        // A bisected neighbour at 42% of the primary's AREA survived the old
        // area rule; its cut face spans the full frame height, so the row-span
        // rule catches it.
        let bigSliver = spriteProbe(width: 200, height: 40, blobs: [
            (x: 40, w: 100, y: 4, h: 32),
            (x: 168, w: 32, y: 4, h: 32),
        ])
        do {
            guard let tiff = PetSpriteStrip.suppressTruncatedEdgeSlivers(bigSliver).tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("big-sliver frame must rasterize")
            }
            precondition((rep.colorAt(x: 190, y: 20)?.alphaComponent ?? 1) < 0.1,
                         "a bisected neighbour must be erased whatever its area")
            precondition((rep.colorAt(x: 90, y: 20)?.alphaComponent ?? 0) > 0.5,
                         "the primary must survive")
        }
        // A small fragment CUT by the boundary is spillover however few rows it
        // spans — the real case is a 5%-area bolt from the next scene against
        // the left edge, which both an area rule and a cut-face-height rule
        // kept, and which reads on screen as a flash in the corner.
        let bolt = spriteProbe(width: 200, height: 40, blobs: [
            (x: 40, w: 100, y: 4, h: 32),
            (x: 194, w: 6, y: 18, h: 4),
        ])
        do {
            guard let tiff = PetSpriteStrip.suppressTruncatedEdgeSlivers(bolt).tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("bolt frame must rasterize")
            }
            precondition((rep.colorAt(x: 196, y: 19)?.alphaComponent ?? 1) < 0.1,
                         "a fragment cut by the frame boundary is spillover and must go")
        }
        // Detail composed INSIDE the frame is part of the scene and stays.
        let insideDetail = spriteProbe(width: 200, height: 40, blobs: [
            (x: 40, w: 100, y: 4, h: 32),
            (x: 160, w: 8, y: 18, h: 4),
        ])
        do {
            guard let tiff = PetSpriteStrip.suppressTruncatedEdgeSlivers(insideDetail).tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("inside-detail frame must rasterize")
            }
            precondition((rep.colorAt(x: 163, y: 19)?.alphaComponent ?? 0) > 0.5,
                         "a bolt inside the frame belongs to its scene and stays")
        }
        // A sliver whose COLUMNS overlap the figure is invisible to a column
        // projection; only 2D components catch it (three run-cycle slivers hid
        // this way on 0.5.115).
        let overlapped = spriteProbe(width: 200, height: 40, blobs: [
            (x: 40, w: 120, y: 4, h: 20),
            (x: 150, w: 50, y: 30, h: 8),
        ])
        do {
            guard let tiff = PetSpriteStrip.suppressTruncatedEdgeSlivers(overlapped).tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) else {
                preconditionFailure("overlap frame must rasterize")
            }
            precondition((rep.colorAt(x: 190, y: 34)?.alphaComponent ?? 1) < 0.1,
                         "a column-overlapping edge sliver must still be erased")
            precondition((rep.colorAt(x: 100, y: 14)?.alphaComponent ?? 0) > 0.5,
                         "the figure must survive overlap-sliver suppression")
        }

        // SUBJECTLESS FRAMES: a story strip's droid-only scenes read as the
        // character blinking out. Colour content separates them (measured on
        // the combat board: hero 0.21-0.43, droid-only 0.012-0.10).
        let heroFrame = spriteProbe(width: 100, height: 40, blobs: [(x: 20, w: 60, y: 8, h: 24)])
        let droidFrame = spriteProbe(width: 100, height: 40, blobs: [(x: 20, w: 60, y: 8, h: 24)], gray: true)
        precondition(PetSpriteStrip.chromaFraction(heroFrame) > 0.9,
                     "a saturated frame must score near 1, got \(PetSpriteStrip.chromaFraction(heroFrame))")
        precondition(PetSpriteStrip.chromaFraction(droidFrame) < 0.1,
                     "a neutral frame must score near 0, got \(PetSpriteStrip.chromaFraction(droidFrame))")
        let story = [heroFrame, heroFrame, droidFrame, heroFrame, heroFrame]
        precondition(PetSpriteStrip.dropSubjectlessFrames(story).count == 4,
                     "the subjectless scene must be dropped from a story strip")
        let allGray = [droidFrame, droidFrame, droidFrame, droidFrame]
        precondition(PetSpriteStrip.dropSubjectlessFrames(allGray).count == 4,
                     "a uniformly monochrome pack is not a story strip; keep every frame")
        let mostlyGray = [droidFrame, droidFrame, droidFrame, heroFrame]
        precondition(PetSpriteStrip.dropSubjectlessFrames(mostlyGray).count == 4,
                     "never drop more than half a strip")
        precondition(PetSpriteStrip.dropSubjectlessFrames([heroFrame, droidFrame]).count == 2,
                     "a two-frame loop is left alone")

        // Realistic margins, not a 1.0/0.0 fixture: the combat board measures
        // heroes 0.21-0.43 and droid-only scenes 0.012-0.10, so the cut must
        // separate at THOSE values, not at a convenient extreme.
        // Three groups, as measured: bare droid 0.012, droid holding the blade
        // 0.10, heroes 0.21+. Both subjectless scenes must fall, and the
        // dimmest hero must survive.
        func cutFor(_ values: [Double]) -> Double {
            let s = values.sorted()
            let mid = s.count / 2
            let median = s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
            var cut = 0.0
            for j in 1..<s.count where s[j] <= median {
                if s[j] / max(s[j - 1], 0.0001) >= 1.7 { cut = (s[j - 1] + s[j]) / 2 }
            }
            return cut
        }
        let realCut = cutFor([0.21, 0.43, 0.012, 0.25, 0.10, 0.38])
        precondition(0.012 < realCut && 0.10 < realCut,
                     "both measured subjectless scenes must fall below the cut, got \(realCut)")
        precondition(0.21 > realCut,
                     "the dimmest measured hero frame must survive, cut \(realCut)")
        // A real run cycle has no decisive gap and must keep every frame.
        precondition(cutFor([0.29, 0.31, 0.31, 0.33, 0.35, 0.36, 0.37, 0.48]) == 0,
                     "a uniform run cycle must produce no cut")

        // ONE WIDTH: the panel and the rendered frame must agree, or the card
        // reserves space the art does not fill (or clips art it does).
        let cinematicAspect: CGFloat = 0.97
        let panel = PetSpritePose.swarm.renderSize(64, scale: 1.5, aspect: cinematicAspect)
        precondition(abs(panel.width - (panel.height * cinematicAspect).rounded()) < 1.5,
                     "renderSize must follow the measured aspect, got \(panel)")
        precondition(panel.width < PetSpritePose.swarm.spriteWidth(64, scale: 1.5),
                     "narrow art must claim less width than the fixed 2.6 default")
        let wide = PetSpritePose.swarm.renderSize(64, scale: 1.5, aspect: 9)
        precondition(wide.width <= (wide.height * 3.6).rounded() + 1,
                     "an absurd aspect must still be clamped so the frame cannot exceed the panel")
        precondition(PetSpritePose.swarm.spriteHeight(64, scale: 1.5)
                        == PetSpritePose.working.spriteHeight(64, scale: 1.5),
                     "cinematic and solo poses must share one authored height")
        var viewportKit = PetSpriteKit()
        viewportKit.poses[.idle] = [spriteProbe(
            width: 80, height: 100, blobs: [(x: 20, w: 40, y: 10, h: 80)]
        )]
        viewportKit.poses[.swarm] = [spriteProbe(
            width: 180, height: 100, blobs: [(x: 10, w: 160, y: 10, h: 80)]
        )]
        let viewport = viewportKit.viewportSize(pixels: 64, scale: 2)
        precondition(viewport.height == 128,
                     "the collapsed stage height must not change with session count")
        for pose in PetSpritePose.liveCases {
            let resolvedAspect = viewportKit.resolvedAspect(for: pose)
            let poseSize = pose.renderSize(64, scale: 2, aspect: resolvedAspect)
            precondition(poseSize.width <= viewport.width && poseSize.height <= viewport.height,
                         "the stable viewport must cover \(pose.rawValue)")
        }
        let idleDoubledViewport = viewportKit.viewportSize(
            pixels: 64, scale: 2, poseScales: [.idle: 2]
        )
        precondition(idleDoubledViewport.height == 256,
                     "a pack-owned 2x idle must reserve its full unclipped height")
        let emptyViewport = PetSpriteKit().viewportSize(pixels: 64, scale: 2)
        precondition(emptyViewport.width == emptyViewport.height,
                     "the square COS figure must not reserve a 2.6x cinematic viewport")
        for pose in PetSpritePose.liveCases {
            let emptyAspect = PetSpriteKit.resolvedAspect(frames: [])
            let rendered = pose.renderSize(64, scale: 2, aspect: emptyAspect)
            precondition(rendered == emptyViewport,
                         "empty \(pose.rawValue) rendering and its reserved viewport must agree")
        }

        // ESCALATION LADDER: three sessions must not look like five.
        var ladder = PetSpriteKit()
        ladder.cinematic = (0..<4).map { i in
            spriteProbe(width: 40, height: 40, blobs: [(x: 4 + i, w: 8, y: 4, h: 8)])
        }
        precondition(ladder.frames(for: .trio).count == 3,
                     "trio must climb the ladder only to its own rung")
        precondition(ladder.frames(for: .swarm).count == 4,
                     "swarm plays the full ladder")

        // ACTIVITY PLAYLIST: patrol is the one ambient transition. Running and
        // combat use authored story strips so their causal frame order cannot
        // be interrupted or replaced by a higher-session fallback.
        precondition(!PetSpritePose.working.usesActivityPlaylist)
        precondition(PetSpritePose.patrol.usesActivityPlaylist)
        precondition(!PetSpritePose.duel.usesActivityPlaylist)
        precondition(!PetSpritePose.idle.usesActivityPlaylist)
        var actionBeats = 0
        for segment in 0..<600 where PetPlaylist.isActionSegment(segment) { actionBeats += 1 }
        precondition(actionBeats > 120 && actionBeats < 280,
                     "action should be a minority of beats, got \(actionBeats)/600")
        precondition(PetPlaylist.isActionSegment(7) == PetPlaylist.isActionSegment(7),
                     "the schedule must be deterministic")
        var runs = 0, longest = 0, current = 0
        for segment in 0..<600 {
            if PetPlaylist.isActionSegment(segment) { current += 1; longest = max(longest, current) }
            else { if current > 0 { runs += 1 }; current = 0 }
        }
        precondition(runs > 40, "action beats must recur, not clump into one stretch")
        precondition(longest <= 2,
                     "a burst is at most two beats; a third is a loop, longest was \(longest)")
        let restPlan = PetPlaylist.plan(elapsed: 0.0, actionCount: 8, restCounts: [8], interval: 0.1)
        precondition(restPlan.index == 0, "a beat starts at its first frame")
        let midPlan = PetPlaylist.plan(elapsed: 0.35, actionCount: 8, restCounts: [8], interval: 0.1)
        precondition(midPlan.index == 3, "frames step at the pose interval, got \(midPlan.index)")
        let wrapPlan = PetPlaylist.plan(elapsed: 1.25, actionCount: 4, restCounts: [4], interval: 0.1)
        precondition(wrapPlan.index < 4, "the index must stay inside the clip")
        precondition(PetPlaylist.plan(elapsed: -5, actionCount: 8, restCounts: [8], interval: 0.1).index == 0,
                     "a negative clock must not index out of the clip")
        precondition(PetPlaylist.plan(elapsed: 3, actionCount: 0, restCounts: [], interval: 0).index == 0,
                     "an empty clip must degrade safely")
        precondition(PetPlaylist.plan(elapsed: 3, actionCount: 6, restCounts: [], interval: 0.1).useAction,
                     "with no rest clips the action must still play")
        guard let restSegment = (0..<100).first(where: { !PetPlaylist.isActionSegment($0) }) else {
            preconditionFailure("the deterministic playlist must contain a rest beat")
        }
        let slowerRest = PetPlaylist.plan(
            elapsed: Double(restSegment) * PetPlaylist.segmentSeconds + 0.35,
            actionCount: 8,
            restCounts: [8],
            interval: 0.1,
            restIntervals: [0.2]
        )
        precondition(!slowerRest.useAction && slowerRest.index == 1,
                     "secondary strips must retain their authored interval, got \(slowerRest)")
        var exactKit = PetSpriteKit()
        exactKit.poses[.duel] = [
            spriteProbe(width: 40, height: 40, blobs: [(x: 8, w: 24, y: 8, h: 24)]),
            spriteProbe(width: 40, height: 40, blobs: [(x: 9, w: 22, y: 8, h: 24)]),
        ]
        precondition(exactKit.exactFrames(for: .trio).isEmpty,
                     "secondary clips must not resolve through a higher-session fallback")

        // REST ROTATION: patrol's settled beats must spread across its two calm
        // exact clips (idle and waiting) without starving either one.
        var restUse = [Int: Int]()
        var restBeats = 0
        for segment in 0..<600 where !PetPlaylist.isActionSegment(segment) {
            restBeats += 1
            restUse[PetPlaylist.restClip(segment, count: 2), default: 0] += 1
        }
        precondition(restUse.count == 2, "both calm patrol clips must appear, saw \(restUse.count)")
        let leanest = restUse.values.min() ?? 0
        precondition(Double(leanest) > Double(restBeats) / 2.0 * 0.5,
                     "no rest clip may be starved, leanest got \(leanest) of \(restBeats)")
        precondition(PetPlaylist.restClip(9, count: 2) == PetPlaylist.restClip(9, count: 2),
                     "rest selection must be deterministic")
        precondition(PetPlaylist.restClip(9, count: 1) == 0, "a single rest clip is always index 0")

        // STRIP NORMALISATION: authored size differences must SURVIVE, and ink
        // must share a baseline. Per-frame fitHeight rendered a short pose and
        // a tall pose at the same height — the character resizing mid-animation.
        let shortPose = spriteProbe(width: 120, height: 120, blobs: [(x: 40, w: 30, y: 70, h: 30)])
        let tallPose = spriteProbe(width: 120, height: 120, blobs: [(x: 40, w: 30, y: 40, h: 60)])
        let normalized = PetSpriteStrip.normalizeStrip([shortPose, tallPose])
        precondition(normalized.count == 2, "normalisation must not change the frame count")
        guard let nShort = PetSpriteStrip.inkBounds(normalized[0]),
              let nTall = PetSpriteStrip.inkBounds(normalized[1]) else {
            preconditionFailure("normalised frames must hold ink")
        }
        precondition(normalized[0].size == normalized[1].size,
                     "every frame shares one canvas, so one scale applies to all")
        let sizeRatio = Double(nTall.h) / Double(nShort.h)
        precondition(sizeRatio > 1.8 && sizeRatio < 2.2,
                     "the 2:1 authored height ratio must survive, got \(String(format: "%.2f", sizeRatio))")
        precondition(abs((nShort.y + nShort.h) - (nTall.y + nTall.h)) <= 1,
                     "ink bottoms must land on a shared baseline")
        // Frames must also reach the SAME canvas independently of their own ink
        // box; that is what guarantees one scale downstream, since fitHeight
        // applies the same factor to identically sized inputs.
        let wideEffect = spriteProbe(width: 120, height: 120, blobs: [(x: 10, w: 100, y: 80, h: 20)])
        let three = PetSpriteStrip.normalizeStrip([shortPose, tallPose, wideEffect])
        precondition(Set(three.map(\.size.width)).count == 1 && Set(three.map(\.size.height)).count == 1,
                     "a frame with a wide effect must share the strip's canvas, not get its own")

        // AUTHORED MILES STORIES: every session-count state owns one directed,
        // physically continuous strip. Running bookends one and two sessions;
        // trio and swarm keep Miles plus their droids present until contact.
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let defaultPet = repositoryRoot.appendingPathComponent("Resources/DefaultPet")
        let shippedMap = PetSpriteStore.loadStateMap(in: defaultPet)
        precondition(PetSpriteStrip.clampFrames(-1) == 1
                        && PetSpriteStrip.clampFrames(17) == 17
                        && PetSpriteStrip.clampFrames(23) == 23
                        && PetSpriteStrip.clampFrames(25) == 25
                        && PetSpriteStrip.clampFrames(52) == 52
                        && PetSpriteStrip.clampFrames(64) == 64
                        && PetSpriteStrip.clampFrames(99) == 99
                        && PetSpriteStrip.clampFrames(129) == 129
                        && PetSpriteStrip.clampFrames(184) == 184
                        && PetSpriteStrip.clampFrames(256) == 256
                        && PetSpriteStrip.clampFrames(257) == 256,
                     "authored counts above 16 must survive the bounded frame contract")
        // 0.5.328: Version 15 (V15), approved 2026-10-19 (installation-v1-5): each session's pose strip is its first cast's full
        // strip, four shuffled casts on Session 1 and three on Sessions 2 to 4. 0.5.325 to 0.5.327 shipped V14 timing-v2,
        // 0.5.316 to 0.5.324 V12.6.
        let authoredStories: [(pose: PetSpritePose, file: String, frames: Int)] = [
            (.working, "windu-pack15-working-a-full-1x.png", 46),
            (.duel, "windu-pack15-duel-a-full-1x.png", 37),
            (.trio, "windu-pack15-trio-a-full-1x.png", 43),
            (.swarm, "windu-pack15-swarm-a-full-1x.png", 64),
        ]
        // V12.6 frames whose art may reach the cell edge by design (droids entering and leaving, the jump and saber
        // arcs above the frame), 1-based. The list is shared with SpriteRenderContract (its 6 px gate), so it lives in
        // one fixture; any OTHER frame touching an edge is a cut or a crop.
        let edgeFixture = try! JSONSerialization.jsonObject(with: Data(contentsOf: repositoryRoot
            .appendingPathComponent("Tests/fixtures/sprite-render/approved-exceptions.json"))) as! [String: Any]
        let edgeLists = edgeFixture["edgeFrames"] as! [String: [Int]]
        var approvedEdgeFrames: [PetSpritePose: Set<Int>] = [:]
        for pose in [PetSpritePose.working, .duel, .trio, .swarm] {
            approvedEdgeFrames[pose] = Set(edgeLists["DefaultPet/\(pose.rawValue)"] ?? [])
        }
        // The reviewed hold structure: consecutive identical cells at 0.08 s per tick (2 = a 160 ms hold). Measured on the
        // V15 pack (0.5.328): Session 1 keeps V13's sprint holds; Sessions 2 to 4 have none left, because V15's bolts
        // travel through what were held cells (V14 held duel F3 to F4 with a frozen beam).
        let approvedRuns: [PetSpritePose: [Int]] = [
            .working: [2, 2, 2] + Array(repeating: 1, count: 22) + Array(repeating: 2, count: 9),
            .duel: Array(repeating: 1, count: 37), // F37 is F1 again (the seam), not a hold of F36
            .trio: Array(repeating: 1, count: 43),
            .swarm: Array(repeating: 1, count: 64),
        ]
        var storyFrames: [PetSpritePose: [NSImage]] = [:]
        for story in authoredStories {
            precondition(shippedMap[story.pose]?.file == story.file
                            && shippedMap[story.pose]?.frames == story.frames,
                         "\(story.pose.rawValue) must map to its approved story and declared count")
            guard let image = NSImage(contentsOf: defaultPet.appendingPathComponent(story.file))
            else { preconditionFailure("Miles \(story.pose.rawValue) story must be readable") }
            let frames = PetSpriteStrip.slice(image, frames: story.frames)
            precondition(frames.count == story.frames,
                         "\(story.pose.rawValue) must slice to its authored count")
            storyFrames[story.pose] = frames
        }
        func subjectColorCounts(_ frame: NSImage) -> (hero: Int, droidEye: Int) {
            guard let cg = PetSpriteStrip.raster(frame) else { return (0, 0) }
            var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            pixels.withUnsafeMutableBytes { raw in
                guard let context = CGContext(
                    data: raw.baseAddress,
                    width: cg.width,
                    height: cg.height,
                    bitsPerComponent: 8,
                    bytesPerRow: cg.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            var hero = 0
            var droidEye = 0
            for y in 0..<cg.height {
                for x in 0..<cg.width {
                    let index = (y * cg.width + x) * 4
                    let r = Int(pixels[index])
                    let g = Int(pixels[index + 1])
                    let b = Int(pixels[index + 2])
                    let a = Int(pixels[index + 3])
                    guard a > 32 else { continue }
                    if r > 75 && g > 30 && g < 155 && b < 75 { hero += 1 }
                    if r > 125 && g < 70 && b < 70 {
                        droidEye += 1
                    }
                }
            }
            return (hero, droidEye)
        }
        for story in authoredStories {
            let frames = storyFrames[story.pose]!
            for (index, frame) in frames.enumerated() {
                guard let raster = PetSpriteStrip.raster(frame),
                      let box = PetSpriteStrip.inkBounds(frame) else {
                    preconditionFailure("\(story.pose.rawValue) frame \(index) must contain art")
                }
                let insideCell = box.x >= 3 && box.x + box.w <= raster.width - 3
                    && box.y >= 3 && box.y + box.h <= raster.height - 3
                precondition(insideCell || approvedEdgeFrames[story.pose]!.contains(index + 1),
                             "\(story.pose.rawValue) frame \(index + 1) reaches a cell edge outside the approved entrances")
                // Swarm's late sprint-away beat intentionally pulls Miles back
                // to sell depth before the next rush; 80px still rejects the
                // genuinely tiny legacy figures without rejecting that shot.
                precondition(box.h >= 80,
                             "\(story.pose.rawValue) frame \(index) is undersized (\(box.h)px ink)")
                let subjects = subjectColorCounts(frame)
                precondition(subjects.hero >= 20,
                             "\(story.pose.rawValue) frame \(index) drops Miles")
                // V12.6 has no droid-free beat in Two, Three or Four-plus (measured on the reviewed strips).
                if story.pose == .duel || story.pose == .trio || story.pose == .swarm {
                    precondition(subjects.droidEye >= 1,
                                 "\(story.pose.rawValue) frame \(index) drops every droid")
                }
            }
            let runs = frames.reduce(into: [[Data]]()) { grouped, frame in
                let data = pngData(frame)
                if grouped.last?.last == data {
                    grouped[grouped.count - 1].append(data)
                } else {
                    grouped.append([data])
                }
            }
            precondition(runs.map(\.count) == approvedRuns[story.pose]!,
                         "\(story.pose.rawValue) holds drifted from the reviewed V15 cadence: \(runs.map(\.count))")
            // Only Two closes its loop on a repeat of its first cell (V12.4: "last frame equals the first"); any other
            // duplicated seam is an unreviewed stall. V15 keeps it with its seam lock (the first V15 bake lost it).
            precondition((pngData(frames.first!) == pngData(frames.last!)) == (story.pose == .duel),
                         "\(story.pose.rawValue) seam differs from the reviewed V15 loop")
        }

        // SHIPPED DEFAULT: seeds an empty install, and never overwrites the
        // user's own sprites (which would undo Choose sprite or Use COS figure).
        precondition(PetSpriteStore.bundledCharacters.count == 4,
                     "this release must expose Miles plus the three Jedi character additions")
        precondition(PetSpriteStore.bundledCharacter(id: "jedi-miles-windu")?.displayName
                        == "Jedi Miles Windu",
                     "the bundled character registry must resolve Miles by stable id")
        let addedCharacters = [
            ("jedi-nia-solari", "Jedi Nia Solari", "BundledCharacters/jedi-nia-solari"),
            ("jedi-elara-vale", "Jedi Elara Vale", "BundledCharacters/jedi-elara-vale"),
            ("jedi-rowan-vale", "Jedi Rowan Vale", "BundledCharacters/jedi-rowan-vale"),
        ]
        for (id, name, folder) in addedCharacters {
            guard let character = PetSpriteStore.bundledCharacter(id: id) else {
                preconditionFailure("the bundled character registry must resolve \(id)")
            }
            precondition(character.displayName == name,
                         "\(id) must keep the name shown in the character gallery")
            precondition(character.folderName == folder,
                         "\(id) must resolve its packaged resource folder")
        }
        precondition(PetSpriteStore.defaultCharacterName == "Cloud Puff" && PetSpriteStore.defaultCharacterID == "cloud-puff",
                     "fresh installs must use Cloud Puff")
        let seedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cos-seed-\(ProcessInfo.processInfo.processIdentifier)")
        let seedSource = seedRoot.appendingPathComponent("DefaultPet", isDirectory: true)
        let seedDest = seedRoot.appendingPathComponent("support", isDirectory: true)
        try? FileManager.default.removeItem(at: seedRoot)
        try! FileManager.default.createDirectory(at: seedSource, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: seedDest, withIntermediateDirectories: true)
        let seedArt = spriteProbe(width: 40, height: 40, blobs: [(x: 8, w: 24, y: 8, h: 24)])
        try! NSBitmapImageRep(data: seedArt.tiffRepresentation!)!
            .representation(using: .png, properties: [:])!
            .write(to: seedSource.appendingPathComponent("session-pet-idle.png"))
        try! Data(#"{"poses":{"idle":{"file":"session-pet-idle.png","frames":1}}}"#.utf8)
            .write(to: seedSource.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.installDefault(into: seedDest, from: seedSource),
                     "an empty install must be seeded with the shipped character")
        precondition(PetSpriteStore.loadStateMap(in: seedDest)[.idle]?.frames == 1,
                     "the seeded state map must be readable")
        precondition(!PetSpriteStore.installDefault(into: seedDest, from: seedSource),
                     "seeding must never overwrite sprites that are already installed")
        precondition(!PetSpriteStore.installDefault(into: seedDest, from: nil),
                     "a build without the bundled character must degrade quietly")

        let bundledRoot = repositoryRoot.appendingPathComponent(
            "Resources/BundledCharacters", isDirectory: true
        )
        let legacyJediMap = #"{"poses":{"attention":{"file":"session-pet-idle.png","frames":1},"done":{"file":"session-pet-idle.png","frames":1},"duel":{"file":"session-pet-duel.png","frames":4},"error":{"file":"session-pet-idle.png","frames":1},"idle":{"file":"session-pet-idle.png","frames":1},"patrol":{"file":"session-pet-idle.png","frames":1},"swarm":{"file":"session-pet-swarm.png","frames":4},"trio":{"file":"session-pet-trio.png","frames":4},"waiting":{"file":"session-pet-idle.png","frames":1},"working":{"file":"session-pet-idle.png","frames":1}}}"#
        for (id, _, _) in addedCharacters {
            let source = bundledRoot.appendingPathComponent(id, isDirectory: true)
            let legacyDest = seedRoot.appendingPathComponent("legacy-\(id)", isDirectory: true)
            try! FileManager.default.createDirectory(at: legacyDest, withIntermediateDirectories: true)
            for file in [
                "session-pet-idle.png", "session-pet-duel.png",
                "session-pet-trio.png", "session-pet-swarm.png",
            ] {
                try! FileManager.default.copyItem(
                    at: source.appendingPathComponent(file),
                    to: legacyDest.appendingPathComponent(file)
                )
            }
            try! Data(legacyJediMap.utf8).write(
                to: legacyDest.appendingPathComponent("session-pet-states.json"),
                options: .atomic
            )
            precondition(PetSpriteStore.refreshRecognizedBundledCharacter(
                into: legacyDest, sourceRootOverride: bundledRoot
            ) == .refreshed(id), "\(id) must upgrade from retained four-frame art")
            let upgraded = PetSpriteStore.loadStateMap(in: legacyDest)
            let upgradedIntervals = PetSpriteStore.loadFrameIntervals(in: legacyDest)
            let approvedCounts = id == "jedi-nia-solari" ? [28, 52, 59, 77]
                : (id == "jedi-elara-vale" ? [67, 51, 59, 77] : [56, 54, 63, 85])
            for (pose, count) in zip([PetSpritePose.working, .duel, .trio, .swarm], approvedCounts) {
                precondition(upgraded[pose]?.frames == count,
                             "\(id) did not receive its approved story count")
            }
            precondition(upgraded[.idle]?.file == "combat-20261018-session-pet-idle-v2.png"
                            && upgraded[.idle]?.frames == 8,
                         "\(id) migration must land the authored idle")
            let expectedWorkingInterval = id == "jedi-nia-solari" ? 0.08 : 0.06
            let expectedSwarmInterval = id == "jedi-nia-solari" ? 0.055 : (id == "jedi-rowan-vale" ? 0.065 : 0.06)
            precondition(abs((upgradedIntervals[.working] ?? 0) - expectedWorkingInterval) < 0.000001
                            && abs((upgradedIntervals[.swarm] ?? 0) - expectedSwarmInterval) < 0.000001,
                         "\(id) did not preserve its authored story cadence")

            let customDest = seedRoot.appendingPathComponent("custom-\(id)", isDirectory: true)
            try! FileManager.default.createDirectory(at: customDest, withIntermediateDirectories: true)
            for file in [
                "session-pet-idle.png", "session-pet-duel.png",
                "session-pet-trio.png", "session-pet-swarm.png",
            ] {
                try! FileManager.default.copyItem(
                    at: source.appendingPathComponent(file),
                    to: customDest.appendingPathComponent(file)
                )
            }
            try! Data(legacyJediMap.utf8).write(
                to: customDest.appendingPathComponent("session-pet-states.json"),
                options: .atomic
            )
            let customData = Data("custom duel art".utf8)
            try! customData.write(
                to: customDest.appendingPathComponent("session-pet-duel.png"),
                options: .atomic
            )
            precondition(PetSpriteStore.refreshRecognizedBundledCharacter(
                into: customDest, sourceRootOverride: bundledRoot
            ) == .notApplicable, "a customized \(id) pack must never be overwritten")
            precondition(try! Data(contentsOf: customDest.appendingPathComponent(
                "session-pet-duel.png"
            )) == customData, "\(id) migration changed customized bytes")
        }

        // 0.5.138 shipped Elara's complete V1 stories with an oversized white
        // extraction matte around the green saber. Generation 9 recognizes
        // only those exact retained bytes. Generation 15 promotes them directly
        // to the approved V2 idle and combat strips.
        let elaraSource = bundledRoot.appendingPathComponent(
            "jedi-elara-vale", isDirectory: true
        )
        let elaraV1Template = seedRoot.appendingPathComponent(
            "elara-v1-template", isDirectory: true
        )
        try! FileManager.default.createDirectory(
            at: elaraV1Template, withIntermediateDirectories: true
        )
        for file in [
            "session-pet-idle.png",
            "session-pet-working-story-v1.png",
            "session-pet-duel-story-v1.png",
            "session-pet-trio-story-v1.png",
            "session-pet-swarm-story-v1.png",
        ] {
            try! FileManager.default.copyItem(
                at: elaraSource.appendingPathComponent(file),
                to: elaraV1Template.appendingPathComponent(file)
            )
        }
        let elaraV1Map = #"{"poses":{"attention":{"file":"session-pet-idle.png","frames":1},"done":{"file":"session-pet-idle.png","frames":1},"duel":{"file":"session-pet-duel-story-v1.png","frames":12,"interval":0.14},"error":{"file":"session-pet-idle.png","frames":1},"idle":{"file":"session-pet-idle.png","frames":1},"patrol":{"file":"session-pet-idle.png","frames":1},"swarm":{"file":"session-pet-swarm-story-v1.png","frames":16,"interval":0.2},"trio":{"file":"session-pet-trio-story-v1.png","frames":13,"interval":0.18},"waiting":{"file":"session-pet-idle.png","frames":1},"working":{"file":"session-pet-working-story-v1.png","frames":16,"interval":0.1}}}"#
        try! Data(elaraV1Map.utf8).write(
            to: elaraV1Template.appendingPathComponent("session-pet-states.json"),
            options: .atomic
        )
        let elaraV1Dest = seedRoot.appendingPathComponent(
            "elara-v1-stock", isDirectory: true
        )
        try! FileManager.default.copyItem(at: elaraV1Template, to: elaraV1Dest)
        let elaraV1Result = PetSpriteStore.refreshRecognizedBundledCharacter(
            into: elaraV1Dest, sourceRootOverride: bundledRoot
        )
        precondition(elaraV1Result == .refreshed("jedi-elara-vale"),
        "the retained Elara V1 story pack must upgrade to approved combat art")
        let elaraV1Refreshed = PetSpriteStore.loadStateMap(in: elaraV1Dest)
        for pose in [PetSpritePose.working, .duel, .trio, .swarm] {
            precondition(elaraV1Refreshed[pose]?.file
                            == (pose == .working ? "combat-20261018-working-motion-full.png"
                                : "jedi360-v2-elara-\(pose.rawValue)-a-full-1x.png"),
                         "Elara combat migration did not replace \(pose.rawValue)")
        }

        let customElaraV1 = seedRoot.appendingPathComponent(
            "elara-v1-custom", isDirectory: true
        )
        try! FileManager.default.copyItem(at: elaraV1Template, to: customElaraV1)
        let customElaraBytes = Data("custom Elara story art".utf8)
        try! customElaraBytes.write(
            to: customElaraV1.appendingPathComponent("session-pet-working-story-v1.png"),
            options: .atomic
        )
        precondition(PetSpriteStore.refreshRecognizedBundledCharacter(
            into: customElaraV1, sourceRootOverride: bundledRoot
        ) == .notApplicable,
        "Elara V1.1 migration must not overwrite customized story art")
        precondition(try! Data(contentsOf: customElaraV1.appendingPathComponent(
            "session-pet-working-story-v1.png"
        )) == customElaraBytes, "Elara V1.1 migration changed customized bytes")

        let legacyTemplate = seedRoot.appendingPathComponent("legacy-template", isDirectory: true)
        try! FileManager.default.createDirectory(at: legacyTemplate, withIntermediateDirectories: true)
        for file in try! FileManager.default.contentsOfDirectory(
            at: defaultPet, includingPropertiesForKeys: nil
        ) where ["png", "json"].contains(file.pathExtension.lowercased()) {
            try! FileManager.default.copyItem(
                at: file, to: legacyTemplate.appendingPathComponent(file.lastPathComponent)
            )
        }
        // 0.5.314's published stock map (generation 19). V12.6 replaces every pose, so the refresh is checked
        // pose by pose against the bundled map, not only the four stories.
        let stock0514Map = #"{"poses":{"attention":{"file":"session-pet-attention.png","frames":6},"done":{"file":"session-pet-done.png","frames":8},"duel":{"file":"session-pet-duel-two-droid-v15-2.png","frames":17,"interval":0.11},"error":{"file":"session-pet-error.png","frames":8},"idle":{"file":"session-pet-idle.png","frames":8,"renderScale":1.45},"patrol":{"file":"session-pet-patrol.png","frames":8},"swarm":{"file":"session-pet-swarm-story-v16.png","frames":52,"interval":0.11},"trio":{"file":"session-pet-trio-story-v17.png","frames":26,"interval":0.11},"waiting":{"file":"session-pet-waiting.png","frames":8},"working":{"file":"session-pet-working-one-droid-v15-2.png","frames":16,"interval":0.1}}}"#
        let bundledMiles = PetSpriteStore.loadStateMap(in: defaultPet)
        let bundledIntervals = PetSpriteStore.loadFrameIntervals(in: defaultPet)
        // 0.5.328: the whole bundled Version 15 pack, every pose, file, count and cadence, every rotation layer and every
        // retina strip: the same cast and retina blocks as the bundle and all files present, byte for byte.
        func rotationRows(_ dir: URL) -> [String: Data] {
            let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("session-pet-states.json"))) as! [String: Any]
            var rows: [String: Data] = [:]
            for (pose, row) in json["poses"] as! [String: [String: Any]] {
                if let rotation = row["rotation"] { rows[pose] = try! JSONSerialization.data(withJSONObject: rotation, options: [.sortedKeys]) }
            }
            return rows
        }
        let bundledRotations = rotationRows(defaultPet)
        let bundledLayers = Set(PetSpriteStore.loadRotations(in: defaultPet).values.flatMap { $0.manifest.variants.flatMap { [$0.file, $0.bodyFile, $0.entryFile] } })
        func retinaRows(_ dir: URL) -> [String: Data] {
            let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("session-pet-states.json"))) as! [String: Any]
            var rows: [String: Data] = [:]
            for (pose, row) in json["poses"] as! [String: [String: Any]] {
                if let retina = row["retina"] { rows[pose] = try! JSONSerialization.data(withJSONObject: retina, options: [.sortedKeys]) }
            }
            return rows
        }
        let bundledRetinaRows = retinaRows(defaultPet)
        let bundledRetinaFiles = Set(bundledRetinaRows.values.flatMap { PetRetinaRow(try! JSONSerialization.jsonObject(with: $0))!.files })
        precondition(bundledRetinaRows.count == 7 && bundledRetinaFiles.count == 51,
                     "the bundled V15 pack carries retina strips on seven poses: 51 files with the swarm segments")
        precondition(bundledRotations.keys.sorted() == ["duel", "swarm", "trio", "working"] && bundledLayers.count == 39,
                     "the bundled V15 pack declares four casts on working and three on duel, trio and swarm: 39 layers")
        func isWholeBundled(_ dir: URL) -> Bool {
            let map = PetSpriteStore.loadStateMap(in: dir)
            let intervals = PetSpriteStore.loadFrameIntervals(in: dir)
            return bundledMiles.count == 10 && map.count == bundledMiles.count && bundledMiles.allSatisfy { pose, row in
                map[pose]?.file == row.file && map[pose]?.frames == row.frames
                    && (try? Data(contentsOf: dir.appendingPathComponent(row.file)))
                        == (try? Data(contentsOf: defaultPet.appendingPathComponent(row.file)))
                    && intervals[pose].map { abs($0 - (bundledIntervals[pose] ?? -1)) < 0.000001 } ?? (bundledIntervals[pose] == nil)
            } && rotationRows(dir) == bundledRotations && bundledLayers.allSatisfy { file in
                (try? Data(contentsOf: dir.appendingPathComponent(file))) == (try? Data(contentsOf: defaultPet.appendingPathComponent(file)))
            } && retinaRows(dir) == bundledRetinaRows && bundledRetinaFiles.allSatisfy { file in
                (try? Data(contentsOf: dir.appendingPathComponent(file))) == (try? Data(contentsOf: defaultPet.appendingPathComponent(file)))
            } && PetSpriteStore.loadRotations(in: dir).count == 4
        }
        let legacyMilesMap = #"{"poses":{"idle":{"file":"session-pet-idle.png","frames":8},"patrol":{"file":"session-pet-patrol.png","frames":8},"waiting":{"file":"session-pet-waiting.png","frames":8},"working":{"file":"session-pet-working.png","frames":8},"done":{"file":"session-pet-done.png","frames":8},"error":{"file":"session-pet-error.png","frames":8},"attention":{"file":"session-pet-attention.png","frames":6},"duel":{"file":"session-pet-duel.png","frames":8,"interval":0.14666666666666667},"trio":{"file":"session-pet-trio.png","frames":6},"swarm":{"file":"session-pet-swarm.png","frames":6}}}"#
        try! Data(legacyMilesMap.utf8).write(
            to: legacyTemplate.appendingPathComponent("session-pet-states.json"), options: .atomic
        )
        let refreshDest = seedRoot.appendingPathComponent("legacy-miles", isDirectory: true)
        try! FileManager.default.copyItem(at: legacyTemplate, to: refreshDest)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: refreshDest, from: defaultPet
        ) == .refreshed, "the recognized pre-story Miles pack must refresh once")
        let refreshedMap = PetSpriteStore.loadStateMap(in: refreshDest)
        let refreshedScales = PetSpriteStore.loadRenderScales(in: refreshDest)
        precondition(refreshedMap[.working]?.frames == 46
                        && refreshedMap[.duel]?.frames == 37
                        && refreshedMap[.trio]?.frames == 43
                        && refreshedMap[.swarm]?.frames == 64,
                     "the refresh must install all four authored story strips")
        precondition(isWholeBundled(refreshDest), "the refresh must land the whole bundled Version 15 pack, every pose")
        precondition(refreshedScales[.idle] == 1.0 && refreshedScales[.working] == 0.75,
                     "the refresh must land the pack-owned Miles idle and Session 1 scales")
        // The live 0.5.141 defect: the seed carries the stale V15-1 duel
        // interval (0.1467), and the refresh replaces the duel FILE — so the
        // cadence must come from the bundle, not be retained. Retention left
        // the 17-frame V15.2 duel playing 33% slow on Miles's machine.
        let refreshedIntervals = PetSpriteStore.loadFrameIntervals(in: refreshDest)
        precondition(refreshedIntervals[.duel].map { abs($0 - 0.08) < 0.0001 } == true,
                     "a pose whose art is replaced must take the bundled interval, "
                     + "got \(String(describing: refreshedIntervals[.duel]))")
        precondition(refreshedMap[.patrol]?.file == "session-pet-patrol-polish-v3.png",
                     "V12.6 is new art in every pose: patrol is promoted too")

        let priorStoryTemplate = seedRoot.appendingPathComponent(
            "prior-story-template", isDirectory: true
        )
        try! FileManager.default.copyItem(at: legacyTemplate, to: priorStoryTemplate)
        let priorStoryMap = #"{"poses":{"idle":{"file":"session-pet-idle.png","frames":8},"patrol":{"file":"session-pet-patrol.png","frames":8},"waiting":{"file":"session-pet-waiting.png","frames":8},"working":{"file":"session-pet-working-error-story.png","frames":16},"done":{"file":"session-pet-done.png","frames":8},"error":{"file":"session-pet-error.png","frames":8},"attention":{"file":"session-pet-attention.png","frames":6},"duel":{"file":"session-pet-duel-two-droid-v5.png","frames":13},"trio":{"file":"session-pet-trio.png","frames":6},"swarm":{"file":"session-pet-swarm.png","frames":6}}}"#
        try! Data(priorStoryMap.utf8).write(
            to: priorStoryTemplate.appendingPathComponent("session-pet-states.json"),
            options: .atomic
        )
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: priorStoryTemplate, from: defaultPet
        ) == .refreshed, "the retained prior story pack must upgrade to Version 15")
        let priorRefreshedMap = PetSpriteStore.loadStateMap(in: priorStoryTemplate)
        for story in authoredStories {
            precondition(priorRefreshedMap[story.pose]?.file == story.file
                            && priorRefreshedMap[story.pose]?.frames == story.frames,
                         "prior story refresh must promote \(story.pose.rawValue) to Version 15")
        }

        // 0.5.134 already stamped the previous art generation after installing
        // V7. Generation 5 must recognize that exact retained pack and advance
        // it to V15.1 instead of leaving existing Miles users behind.
        let v7Template = seedRoot.appendingPathComponent("v7-template", isDirectory: true)
        try! FileManager.default.copyItem(at: legacyTemplate, to: v7Template)
        let v7Map = #"{"poses":{"idle":{"file":"session-pet-idle.png","frames":8},"patrol":{"file":"session-pet-patrol.png","frames":8},"waiting":{"file":"session-pet-waiting.png","frames":8},"working":{"file":"session-pet-working-story-v7.png","frames":16},"done":{"file":"session-pet-done.png","frames":8},"error":{"file":"session-pet-error.png","frames":8},"attention":{"file":"session-pet-attention.png","frames":6},"duel":{"file":"session-pet-duel-story-v7.png","frames":16},"trio":{"file":"session-pet-trio-story-v7.png","frames":12},"swarm":{"file":"session-pet-swarm-story-v7.png","frames":16}}}"#
        try! Data(v7Map.utf8).write(
            to: v7Template.appendingPathComponent("session-pet-states.json"), options: .atomic
        )
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: v7Template, from: defaultPet
        ) == .refreshed, "the retained V7 Miles pack must upgrade to Version 15")
        let v7RefreshedMap = PetSpriteStore.loadStateMap(in: v7Template)
        for story in authoredStories {
            precondition(v7RefreshedMap[story.pose]?.file == story.file
                            && v7RefreshedMap[story.pose]?.frames == story.frames,
                         "V7 refresh must promote \(story.pose.rawValue) to Version 15")
        }

        // 0.5.138 shipped V15 even though V15.1 had been approved in canary.
        // Generation 8 must recognize those exact retained bytes and replace
        // them with V15.1 rather than stranding the current installed app.
        let v15Template = seedRoot.appendingPathComponent("v15-template", isDirectory: true)
        try! FileManager.default.copyItem(at: legacyTemplate, to: v15Template)
        let v15Map = #"{"poses":{"idle":{"file":"session-pet-idle.png","frames":8},"patrol":{"file":"session-pet-patrol.png","frames":8},"waiting":{"file":"session-pet-waiting.png","frames":8},"working":{"file":"session-pet-working-one-droid-v15.png","frames":16},"done":{"file":"session-pet-done.png","frames":8},"error":{"file":"session-pet-error.png","frames":8},"attention":{"file":"session-pet-attention.png","frames":6},"duel":{"file":"session-pet-duel-two-droid-v15.png","frames":13},"trio":{"file":"session-pet-trio-story-v15.png","frames":13},"swarm":{"file":"session-pet-swarm-story-v15.png","frames":16}}}"#
        try! Data(v15Map.utf8).write(
            to: v15Template.appendingPathComponent("session-pet-states.json"), options: .atomic
        )
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: v15Template, from: defaultPet
        ) == .refreshed, "the retained V15 Miles pack must upgrade to Version 15")
        let v15RefreshedMap = PetSpriteStore.loadStateMap(in: v15Template)
        for story in authoredStories {
            precondition(v15RefreshedMap[story.pose]?.file == story.file
                            && v15RefreshedMap[story.pose]?.frames == story.frames,
                         "V15 refresh must promote \(story.pose.rawValue) to Version 15")
        }
        precondition(PetSpriteStore.loadRenderScales(in: v15Template)[.idle] == 1.0,
                     "V15 refresh must land the approved V12.6 1.0x idle scale")
        precondition(isWholeBundled(v15Template), "V15 refresh must land the whole bundled Version 15 pack")

        // 0.5.139 already carries the V15.1 story bytes and a stock 2x idle
        // scale. Generation 11 must recognize that exact install, upgrade the
        // stories and stock scale, and preserve a manually-authored scale.
        let stockV151 = seedRoot.appendingPathComponent("stock-v15-1", isDirectory: true)
        try! FileManager.default.copyItem(at: defaultPet, to: stockV151)
        let stockMapURL = stockV151.appendingPathComponent("session-pet-states.json")
        try! Data(stock0514Map.utf8).write(to: stockMapURL, options: .atomic)
        var stockPayload = try! JSONSerialization.jsonObject(
            with: Data(contentsOf: stockMapURL)
        ) as! [String: Any]
        var stockPoses = stockPayload["poses"] as! [String: [String: Any]]
        // Exercise the actual published V15.1 source map, not a clone of the
        // new map. Retained old bytes are required for the recognition gate.
        for (pose, file, count) in [
            ("working", "session-pet-working-one-droid-v15-1.png", 16),
            ("duel", "session-pet-duel-two-droid-v15-1.png", 12),
            ("trio", "session-pet-trio-story-v15-1.png", 13),
            ("swarm", "session-pet-swarm-story-v15-1.png", 16),
        ] {
            stockPoses[pose]?["file"] = file
            stockPoses[pose]?["frames"] = count
        }
        stockPoses[PetSpritePose.idle.rawValue]?["renderScale"] = 2
        stockPayload["poses"] = stockPoses
        try! JSONSerialization.data(
            withJSONObject: stockPayload, options: [.prettyPrinted, .sortedKeys]
        ).write(to: stockMapURL, options: .atomic)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: stockV151, from: defaultPet
        ) == .refreshed, "the retained V15.1 Miles pack must accept the idle correction")
        precondition(PetSpriteStore.loadRenderScales(in: stockV151)[.idle] == 1.0,
                     "the retained stock 2x Miles idle must normalize to the V12.6 1.0x")
        let migratedV152 = PetSpriteStore.loadStateMap(in: stockV151)
        for story in authoredStories {
            precondition(migratedV152[story.pose]?.file == story.file
                            && migratedV152[story.pose]?.frames == story.frames,
                         "published V15.1 must migrate every story to the approved pack")
        }
        let migratedIntervals = PetSpriteStore.loadFrameIntervals(in: stockV151)
        precondition(abs((migratedIntervals[.duel] ?? 0) - 0.08) < 0.000001,
                     "the duel migration must play all 37 V12.6 frames at 0.08s")

        // The public 0.5.142 pack already stamped generation 12. Keep its old
        // bytes available so generation 13 recognizes it without overwriting
        // any custom art that happens to use the same filename.
        let stockV152 = seedRoot.appendingPathComponent("stock-v15-2", isDirectory: true)
        try! FileManager.default.copyItem(at: defaultPet, to: stockV152)
        let v152MapURL = stockV152.appendingPathComponent("session-pet-states.json")
        try! Data(stock0514Map.utf8).write(to: v152MapURL, options: .atomic)
        var v152Payload = try! JSONSerialization.jsonObject(
            with: Data(contentsOf: v152MapURL)
        ) as! [String: Any]
        var v152Poses = v152Payload["poses"] as! [String: [String: Any]]
        v152Poses["swarm"]?["file"] = "session-pet-swarm-story-v15-2.png"
        v152Poses["swarm"]?["frames"] = 23
        v152Poses["idle"]?["renderScale"] = 1.75
        v152Payload["poses"] = v152Poses
        try! JSONSerialization.data(withJSONObject: v152Payload).write(
            to: v152MapURL, options: .atomic
        )
        let customV152 = seedRoot.appendingPathComponent("custom-v15-2", isDirectory: true)
        try! FileManager.default.copyItem(at: stockV152, to: customV152)
        let customizedSwarm = customV152.appendingPathComponent("session-pet-swarm-story-v15-2.png")
        var customSwarmData = try! Data(contentsOf: customizedSwarm)
        customSwarmData.append(Data("custom artwork".utf8))
        try! customSwarmData.write(to: customizedSwarm, options: .atomic)
        let customMapBefore = try! Data(contentsOf: customV152.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: customV152, from: defaultPet
        ) == .notApplicable, "customized V15.2 bytes must not migrate")
        precondition(try! Data(contentsOf: customizedSwarm) == customSwarmData,
                     "customized V15.2 swarm bytes changed")
        precondition(try! Data(contentsOf: customV152.appendingPathComponent("session-pet-states.json")) == customMapBefore,
                     "customized V15.2 state map changed")
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: stockV152, from: defaultPet
        ) == .refreshed, "published V15.2 must receive the approved V15.4 swarm")
        let v153Map = PetSpriteStore.loadStateMap(in: stockV152)
        for story in authoredStories {
            precondition(v153Map[story.pose]?.file == story.file
                         && v153Map[story.pose]?.frames == story.frames,
                         "V15.2 migration must retain every approved story mapping")
        }
        precondition(abs((PetSpriteStore.loadFrameIntervals(in: stockV152)[.swarm] ?? 0) - 0.08) < 0.000001,
                     "the swarm migration must take the authored 0.08-second V12.6 cadence")
        precondition(PetSpriteStore.loadRenderScales(in: stockV152)[.idle] == 1.75,
                     "V15.2 migration must preserve custom pose scale")
        precondition(try! Data(contentsOf: stockV152.appendingPathComponent("windu-pack15-swarm-a-full-1x.png"))
                     == Data(contentsOf: defaultPet.appendingPathComponent("windu-pack15-swarm-a-full-1x.png")),
                     "V15 installed swarm bytes must match the approved bundle")

        // Public 0.5.148 has V15.3, 25 swarm frames and a stock 3x idle.
        // Exercise that exact mapping, not just a copy of the new defaults.
        for idleScale in [3.0, 1.3, 1.45, 1.75] {
            let currentStock = seedRoot.appendingPathComponent(
                "stock-v15-3-\(idleScale)", isDirectory: true
            )
            try! FileManager.default.copyItem(at: defaultPet, to: currentStock)
            let mapURL = currentStock.appendingPathComponent("session-pet-states.json")
            try! Data(stock0514Map.utf8).write(to: mapURL, options: .atomic)
            var payload = try! JSONSerialization.jsonObject(
                with: Data(contentsOf: mapURL)
            ) as! [String: Any]
            var poses = payload["poses"] as! [String: [String: Any]]
            poses["swarm"]?["file"] = "session-pet-swarm-story-v15-3.png"
            poses["swarm"]?["frames"] = 25
            poses["idle"]?["renderScale"] = idleScale
            payload["poses"] = poses
            try! JSONSerialization.data(withJSONObject: payload).write(to: mapURL, options: .atomic)
            let priorWorking = try! Data(contentsOf: currentStock.appendingPathComponent(
                "session-pet-working-one-droid-v15-2.png"
            ))
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(
                into: currentStock, from: defaultPet
            ) == .refreshed, "published V15.3 must upgrade to Version 15")
            let upgraded = PetSpriteStore.loadStateMap(in: currentStock)
            precondition(upgraded[.swarm]?.file == "windu-pack15-swarm-a-full-1x.png"
                         && upgraded[.swarm]?.frames == 64, "all 64 cadence cells must land")
            precondition(isWholeBundled(currentStock), "published V15.3 must take the whole bundled Version 15 pack")
            let expectedScale = idleScale == 1.75 ? 1.75 : 1.0
            precondition(abs((PetSpriteStore.loadRenderScales(in: currentStock)[.idle] ?? 0)
                             - expectedScale) < 0.000001,
                         "stock 3x, 1.3x and 1.45x idle take V12.6's 1.0x; a custom scale stays")
            precondition(try! Data(contentsOf: currentStock.appendingPathComponent(
                "session-pet-working-one-droid-v15-2.png"
            )) == priorWorking, "the one-session strip must remain byte-identical")
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(
                into: currentStock, from: defaultPet
            ) == .current, "repeating the refresh finds the pack current and writes nothing")
            precondition(abs((PetSpriteStore.loadRenderScales(in: currentStock)[.idle] ?? 0)
                             - expectedScale) < 0.000001, "repeated refresh must preserve scale")
        }

        let customScaleV151 = seedRoot.appendingPathComponent(
            "custom-scale-v15-1", isDirectory: true
        )
        try! FileManager.default.copyItem(at: defaultPet, to: customScaleV151)
        let customScaleMapURL = customScaleV151.appendingPathComponent(
            "session-pet-states.json"
        )
        try! Data(stock0514Map.utf8).write(to: customScaleMapURL, options: .atomic)
        var customScalePayload = try! JSONSerialization.jsonObject(
            with: Data(contentsOf: customScaleMapURL)
        ) as! [String: Any]
        var customScalePoses = customScalePayload["poses"] as! [String: [String: Any]]
        customScalePoses[PetSpritePose.idle.rawValue]?["renderScale"] = 1.5
        customScalePayload["poses"] = customScalePoses
        try! JSONSerialization.data(
            withJSONObject: customScalePayload, options: [.prettyPrinted, .sortedKeys]
        ).write(to: customScaleMapURL, options: .atomic)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: customScaleV151, from: defaultPet
        ) == .refreshed, "custom-scale stock art must remain eligible for story refresh")
        precondition(PetSpriteStore.loadRenderScales(in: customScaleV151)[.idle] == 1.5,
                     "a manually-authored Miles idle scale must remain untouched")

        for pose in [PetSpritePose.working, .duel, .trio, .swarm, .patrol] {
            let customDest = seedRoot.appendingPathComponent(
                "custom-\(pose.rawValue)", isDirectory: true
            )
            try! FileManager.default.copyItem(at: legacyTemplate, to: customDest)
            let customData = Data("custom \(pose.rawValue) art".utf8)
            try! customData.write(
                to: customDest.appendingPathComponent(PetSpriteStore.poseFileName(pose)),
                options: .atomic
            )
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(
                into: customDest, from: defaultPet
            ) == .notApplicable, "a customized \(pose.rawValue) pose must never be overwritten")
            precondition((try! Data(contentsOf: customDest.appendingPathComponent(
                PetSpriteStore.poseFileName(pose)
            ))) == customData, "migration changed customized \(pose.rawValue) bytes")
        }

        // 0.5.316 GENERATION 20: the exact 0.5.314 stock pack is promoted to the whole bundled pack (V15 from 0.5.328); a customised
        // 0.5.314 pack is left alone; an install that already IS V12.6 (Miles's Mac, installed by hand) is a no-op.
        let stock0514 = seedRoot.appendingPathComponent("stock-0-5-314", isDirectory: true)
        try! FileManager.default.copyItem(at: legacyTemplate, to: stock0514)
        try! Data(stock0514Map.utf8).write(
            to: stock0514.appendingPathComponent("session-pet-states.json"), options: .atomic
        )
        let customised0514 = seedRoot.appendingPathComponent("custom-0-5-314", isDirectory: true)
        try! FileManager.default.copyItem(at: stock0514, to: customised0514)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: stock0514, from: defaultPet
        ) == .refreshed, "the exact 0.5.314 stock Miles pack must be promoted to Version 15")
        precondition(isWholeBundled(stock0514), "0.5.314 stock must take every V15 pose, file, count and cadence")
        let promotedScales = PetSpriteStore.loadRenderScales(in: stock0514)
        precondition(promotedScales[.idle] == 1.0 && promotedScales[.working] == 0.75,
                     "the stock 1.45x idle takes V12.6's 1.0x and Session 1 its 0.75x")
        let promotedMap = try! Data(contentsOf: stock0514.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: stock0514, from: defaultPet
        ) == .current, "a promoted pack is current on the next launch")
        precondition(try! Data(contentsOf: stock0514.appendingPathComponent("session-pet-states.json")) == promotedMap,
                     "a current pack's map is not rewritten")

        let customisedTrio = customised0514.appendingPathComponent("session-pet-trio-story-v17.png")
        var customisedTrioData = try! Data(contentsOf: customisedTrio)
        customisedTrioData.append(Data("custom trio".utf8))
        try! customisedTrioData.write(to: customisedTrio, options: .atomic)
        let customisedMapBefore = try! Data(contentsOf: customised0514.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: customised0514, from: defaultPet
        ) == .notApplicable, "a customised 0.5.314 pack must never be promoted")
        precondition(try! Data(contentsOf: customisedTrio) == customisedTrioData
                        && (try! Data(contentsOf: customised0514.appendingPathComponent("session-pet-states.json"))) == customisedMapBefore,
                     "a customised 0.5.314 pack's bytes and map are untouched")

        // 0.5.328 GENERATION 23: Version 15 is the bundled Miles pack. The EXACT stock V12.6 map (0.5.316 to 0.5.324) and
        // both exact stock V14 maps (flat as 0.5.325 to 0.5.327 shipped it, layers under rotation/v14-timing-v2/ as Miles
        // installed it) are promoted with every rotation layer and no file deleted; any change the person made keeps
        // their pack out; V15 already installed is current and never written.
        let petFM = FileManager.default
        func canonicalMap(_ dir: URL) -> Data {
            let value = try! JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: dir.appendingPathComponent("session-pet-states.json")))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return try! encoder.encode(value)
        }
        func snapshot(_ dir: URL) -> [String: Data] {
            var files: [String: Data] = [:]
            for url in petFM.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])!.compactMap({ $0 as? URL })
            where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files[String(url.path.dropFirst(dir.path.count))] = try! Data(contentsOf: url)
            }
            return files
        }
        func dates(_ dir: URL) -> [String: Date] {
            var out: [String: Date] = [:]
            for url in petFM.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])!.compactMap({ $0 as? URL }) {
                out[url.path] = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            return out
        }
        let history = try! JSONSerialization.jsonObject(with: Data(contentsOf: defaultPet.appendingPathComponent("stock-state-history.json"))) as! [String: Any]
        let v126State = (history["maps"] as! [[String: Any]]).first!["state"] as! [String: Any]
        let v126Rows = v126State["poses"] as! [String: [String: Any]]
        precondition(v126Rows.count == 10 && (v126Rows["duel"]?["file"] as? String) == "session-pet-duel-tail-tighter-v12-5.png"
                        && v126Rows.values.allSatisfy({ $0["rotation"] == nil }),
                     "the stock history holds the shipped V12.6 map, without casts")
        func stockV126(_ name: String, edit: (inout [String: [String: Any]]) -> Void = { _ in }) -> URL {
            let dir = seedRoot.appendingPathComponent(name, isDirectory: true)
            try! petFM.createDirectory(at: dir, withIntermediateDirectories: true)
            for row in v126Rows.values {
                let file = row["file"] as! String
                if !petFM.fileExists(atPath: dir.appendingPathComponent(file).path) {
                    try! petFM.copyItem(at: defaultPet.appendingPathComponent(file), to: dir.appendingPathComponent(file))
                }
            }
            var rows = v126Rows
            edit(&rows)
            try! JSONSerialization.data(withJSONObject: ["poses": rows], options: [.prettyPrinted, .sortedKeys])
                .write(to: dir.appendingPathComponent("session-pet-states.json"), options: .atomic)
            return dir
        }

        let exactV126 = stockV126("stock-v12-6")
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: exactV126, from: defaultPet) == .refreshed,
                     "the exact stock V12.6 Miles pack must be promoted to Version 15")
        precondition(isWholeBundled(exactV126), "V12.6 stock must take every V15 pose, count, cadence and all 39 rotation layers")
        precondition(canonicalMap(exactV126) == canonicalMap(defaultPet), "the promoted map is the bundled V15 map exactly")
        precondition(PetSpriteStore.loadRotations(in: exactV126).mapValues(\.variants.count) == [.working: 4, .duel: 3, .trio: 3, .swarm: 3],
                     "every promoted cast loads at runtime: four on Session 1, three on Sessions 2 to 4")
        let promotedV15Map = try! Data(contentsOf: exactV126.appendingPathComponent("session-pet-states.json"))
        let promotedDates = dates(exactV126)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: exactV126, from: defaultPet) == .current
                        && (try! Data(contentsOf: exactV126.appendingPathComponent("session-pet-states.json"))) == promotedV15Map
                        && dates(exactV126) == promotedDates,
                     "a promoted pack is current on the next launch and is not written")

        // V15 installed by hand, flat names (as on Miles's Mac from 2026-10-19): current, nothing written.
        let flatV15 = seedRoot.appendingPathComponent("flat-v15", isDirectory: true)
        try! petFM.createDirectory(at: flatV15, withIntermediateDirectories: true)
        for file in Set(bundledMiles.values.map(\.file)).union(bundledLayers).union(bundledRetinaFiles).union(["session-pet-states.json"]) {
            try! petFM.copyItem(at: defaultPet.appendingPathComponent(file), to: flatV15.appendingPathComponent(file))
        }
        let flatDates = dates(flatV15), flatBytes = snapshot(flatV15)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: flatV15, from: defaultPet) == .current
                        && snapshot(flatV15) == flatBytes && dates(flatV15) == flatDates,
                     "flat V15 is current: no rewrite")
        // The same V15 with one cast layer of the person's own: not current, not stock, untouched.
        let editedV15 = seedRoot.appendingPathComponent("edited-v15-layer", isDirectory: true)
        try! petFM.copyItem(at: flatV15, to: editedV15)
        let editedV15Layer = editedV15.appendingPathComponent("windu-pack15-trio-b-body-1x.png")
        var editedV15Data = try! Data(contentsOf: editedV15Layer)
        editedV15Data.append(Data("edited".utf8))
        try! editedV15Data.write(to: editedV15Layer, options: .atomic)
        let editedV15Bytes = snapshot(editedV15)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: editedV15, from: defaultPet) == .notApplicable
                        && snapshot(editedV15) == editedV15Bytes,
                     "a V15 cast layer the person changed is neither current nor stock: untouched")
        // The same for a retina segment: a 2x strip the person changed keeps the pack from being current.
        let editedRetina = seedRoot.appendingPathComponent("edited-v15-retina", isDirectory: true)
        try! petFM.copyItem(at: flatV15, to: editedRetina)
        let editedRetinaFile = editedRetina.appendingPathComponent("windu-pack15-swarm-b-body-2x-s2.png")
        var editedRetinaData = try! Data(contentsOf: editedRetinaFile)
        editedRetinaData.append(Data("edited".utf8))
        try! editedRetinaData.write(to: editedRetinaFile, options: .atomic)
        let editedRetinaBytes = snapshot(editedRetina)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: editedRetina, from: defaultPet) == .notApplicable
                        && snapshot(editedRetina) == editedRetinaBytes,
                     "a V15 retina segment the person changed is neither current nor stock: untouched")

        // V14, both exact stock forms (the history's maps), with its retained V13 strips. Its cast layers no longer ship
        // and the upgrade reads only pose strips, so none are written here; any present would stay on disk untouched.
        let v14Maps = (history["maps"] as! [[String: Any]]).dropFirst().map { $0["state"] as! [String: Any] }
        precondition(v14Maps.count == 2 && v14Maps.allSatisfy { (($0["poses"] as! [String: [String: Any]])["duel"]?["file"] as? String) == "session-pet-duel-v13.png" },
                     "the stock history holds V14 flat and V14 as Miles installed it")
        func stockV14(_ name: String, form: Int, edit: (inout [String: [String: Any]]) -> Void = { _ in }) -> URL {
            let dir = seedRoot.appendingPathComponent(name, isDirectory: true)
            try! petFM.createDirectory(at: dir, withIntermediateDirectories: true)
            var rows = v14Maps[form]["poses"] as! [String: [String: Any]]
            for row in rows.values {
                let file = row["file"] as! String
                if !petFM.fileExists(atPath: dir.appendingPathComponent(file).path) {
                    try! petFM.copyItem(at: defaultPet.appendingPathComponent(file), to: dir.appendingPathComponent(file))
                }
            }
            edit(&rows)
            try! JSONSerialization.data(withJSONObject: ["poses": rows], options: [.prettyPrinted, .sortedKeys])
                .write(to: dir.appendingPathComponent("session-pet-states.json"), options: .atomic)
            return dir
        }
        for (form, label) in [(0, "flat"), (1, "rotation/ subfolder")] {
            let dir = stockV14("stock-v14-\(form)", form: form)
            let before = snapshot(dir)
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: dir, from: defaultPet) == .refreshed,
                         "stock V14 (\(label)) must be promoted to Version 15")
            precondition(isWholeBundled(dir) && canonicalMap(dir) == canonicalMap(defaultPet),
                         "stock V14 (\(label)) takes the whole V15 pack, its map exactly")
            let after = snapshot(dir)
            precondition(before.allSatisfy { path, data in path.hasSuffix("session-pet-states.json") || after[path] == data },
                         "the V14 to V15 upgrade deletes or changes no V14 file (\(label))")
        }
        // Any change to V14 makes it the person's pack: speed, a frame count, its casts dropped, or a strip.
        for (name, edit) in [
            ("tuned-v14", { (rows: inout [String: [String: Any]]) in rows["waiting"]?["interval"] = 0.2 }),
            ("recounted-v14", { (rows: inout [String: [String: Any]]) in rows["trio"]?["frames"] = 21 }),
            ("v13-no-casts", { (rows: inout [String: [String: Any]]) in for pose in ["duel", "trio", "swarm"] { rows[pose]?["rotation"] = nil } }),
        ] as [(String, (inout [String: [String: Any]]) -> Void)] {
            for form in [0, 1] {
                let dir = stockV14("\(name)-\(form)", form: form, edit: edit)
                let before = snapshot(dir)
                precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: dir, from: defaultPet) == .notApplicable
                                && snapshot(dir) == before, "a \(name) pack is the person's: untouched")
            }
        }
        let editedV14 = stockV14("edited-v14", form: 0)
        let editedV14Duel = editedV14.appendingPathComponent("session-pet-duel-v13.png")
        var editedV14Data = try! Data(contentsOf: editedV14Duel)
        editedV14Data.append(Data("edited".utf8))
        try! editedV14Data.write(to: editedV14Duel, options: .atomic)
        let editedV14Bytes = snapshot(editedV14)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: editedV14, from: defaultPet) == .notApplicable
                        && snapshot(editedV14) == editedV14Bytes, "an edited V14 strip is neither current nor stock: untouched")

        // Any change to V12.6 makes it the person's pack: speed, scale, count or a strip.
        for (name, edit) in [
            ("tuned-v12-6", { (rows: inout [String: [String: Any]]) in rows["duel"]?["interval"] = 0.12 }),
            ("scaled-v12-6", { (rows: inout [String: [String: Any]]) in rows["idle"]?["renderScale"] = 1.5 }),
            ("recounted-v12-6", { (rows: inout [String: [String: Any]]) in rows["trio"]?["frames"] = 21 }),
            ("extra-key-v12-6", { (rows: inout [String: [String: Any]]) in rows["waiting"]?["note"] = "mine" }),
        ] as [(String, (inout [String: [String: Any]]) -> Void)] {
            let dir = stockV126(name, edit: edit)
            let before = snapshot(dir)
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: dir, from: defaultPet) == .notApplicable
                            && snapshot(dir) == before, "a \(name) pack is the person's: untouched")
        }
        let editedV126 = stockV126("edited-v12-6")
        let editedDuel = editedV126.appendingPathComponent("session-pet-duel-tail-tighter-v12-5.png")
        var editedDuelData = try! Data(contentsOf: editedDuel)
        editedDuelData.append(Data("edited".utf8))
        try! editedDuelData.write(to: editedDuel, options: .atomic)
        let editedBefore = snapshot(editedV126)
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: editedV126, from: defaultPet) == .notApplicable
                        && snapshot(editedV126) == editedBefore, "an edited V12.6 strip is neither current nor stock: untouched")

        // Interrupted: one cast layer missing from the source. Nothing activates; the V12.6 map and its strips still load;
        // a retry from a complete source (over a stale half-written layer) succeeds.
        let partialSource = seedRoot.appendingPathComponent("partial-source", isDirectory: true)
        try! petFM.copyItem(at: defaultPet, to: partialSource)
        func layer(_ name: String) -> String { "windu-pack15-" + name + "-1x.png" }
        try! petFM.removeItem(at: partialSource.appendingPathComponent(layer("swarm-c-entry")))
        let interrupted = stockV126("interrupted-v12-6")
        let interruptedMap = try! Data(contentsOf: interrupted.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: interrupted, from: partialSource) == .failed
                        && (try! Data(contentsOf: interrupted.appendingPathComponent("session-pet-states.json"))) == interruptedMap,
                     "a missing cast layer refuses the upgrade before the map changes")
        let stillV126 = PetSpriteStore.loadStateMap(in: interrupted)
        precondition(stillV126.count == 10 && stillV126.allSatisfy { _, row in
            NSImage(contentsOf: interrupted.appendingPathComponent(row.file)) != nil
        }, "after a refused upgrade the V12.6 pack still loads")
        try! Data("half written".utf8).write(to: interrupted.appendingPathComponent(layer("duel-a-full")))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: interrupted, from: defaultPet) == .refreshed
                        && isWholeBundled(interrupted), "the retry lands every layer, over a stale half-written one")
        // A layer the size of another pose's strip would never play: refused, map unchanged.
        let wrongSize = seedRoot.appendingPathComponent("wrong-size-source", isDirectory: true)
        try! petFM.copyItem(at: defaultPet, to: wrongSize)
        try! petFM.removeItem(at: wrongSize.appendingPathComponent(layer("trio-a-body")))
        try! petFM.copyItem(at: defaultPet.appendingPathComponent(layer("duel-a-body")),
                         to: wrongSize.appendingPathComponent(layer("trio-a-body")))
        let wrongDest = stockV126("wrong-size-v12-6")
        let wrongMap = try! Data(contentsOf: wrongDest.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: wrongDest, from: wrongSize) == .failed
                        && (try! Data(contentsOf: wrongDest.appendingPathComponent("session-pet-states.json"))) == wrongMap,
                     "a cast layer that does not match its strip refuses the upgrade")
        // 0.5.328: the retina strips are part of the upgrade too. A missing segment, or a segment that is not twice the 1x
        // cell, refuses the whole upgrade before the map changes.
        for (name, damage) in [
            ("retina-missing-source", { (dir: URL) in try! petFM.removeItem(at: dir.appendingPathComponent("windu-pack15-swarm-b-body-2x-s2.png")) }),
            ("retina-wrong-size-source", { (dir: URL) in
                try! petFM.removeItem(at: dir.appendingPathComponent("windu-pack15-duel-c-entry-2x.png"))
                try! petFM.copyItem(at: dir.appendingPathComponent("windu-pack15-duel-c-entry-1x.png"),
                                    to: dir.appendingPathComponent("windu-pack15-duel-c-entry-2x.png"))
            }),
        ] as [(String, (URL) -> Void)] {
            let damaged = seedRoot.appendingPathComponent(name, isDirectory: true)
            try! petFM.copyItem(at: defaultPet, to: damaged)
            damage(damaged)
            let dest = stockV126("\(name)-v12-6")
            let before = try! Data(contentsOf: dest.appendingPathComponent("session-pet-states.json"))
            precondition(PetSpriteStore.refreshRecognizedBundledDefault(into: dest, from: damaged) == .failed
                            && (try! Data(contentsOf: dest.appendingPathComponent("session-pet-states.json"))) == before,
                         "\(name): a bad retina strip refuses the upgrade before the map changes")
        }

        let brokenSource = seedRoot.appendingPathComponent("broken-source", isDirectory: true)
        try! FileManager.default.copyItem(at: defaultPet, to: brokenSource)
        try! FileManager.default.removeItem(
            at: brokenSource.appendingPathComponent("windu-pack15-swarm-a-full-1x.png")
        )
        let retryDest = seedRoot.appendingPathComponent("retryable-legacy", isDirectory: true)
        try! FileManager.default.copyItem(at: legacyTemplate, to: retryDest)
        let oldMapData = try! Data(contentsOf: retryDest.appendingPathComponent("session-pet-states.json"))
        precondition(PetSpriteStore.refreshRecognizedBundledDefault(
            into: retryDest, from: brokenSource
        ) == .failed, "a missing story asset must report a retryable migration failure")
        precondition(try! Data(contentsOf: retryDest.appendingPathComponent(
            "session-pet-states.json"
        )) == oldMapData, "failed refresh must leave the old state map active")
        try? FileManager.default.removeItem(at: seedRoot)

        // CHARACTER DIAL: scales the figure, never the card.
        precondition(PetCharacterScale.clamp(40) == PetCharacterScale.minPercent)
        precondition(PetCharacterScale.clamp(9000) == PetCharacterScale.maxPercent)
        precondition(PetCharacterScale.defaultPercent == 300)
        precondition(PetCharacterScale.maxPercent == 600)
        precondition(PetCharacterScale.migratedLegacyPercent(nil) == 300,
                     "a fresh install doubles the legacy 150% default")
        precondition(PetCharacterScale.migratedLegacyPercent(300) == 600,
                     "someone already at the old maximum must visibly grow after updating")
        precondition(PetCharacterScale.migratedLegacyPercent(40) == 200,
                     "migration clamps to the old range before doubling")
        let scaleSuite = "com.gotcos.control.tests.character-scale.\(UUID().uuidString)"
        let scaleDefaults = UserDefaults(suiteName: scaleSuite)!
        defer { scaleDefaults.removePersistentDomain(forName: scaleSuite) }
        scaleDefaults.set(300, forKey: "percent")
        precondition(PetCharacterScale.loadPersistedPercent(
            defaults: scaleDefaults,
            percentKey: "percent",
            generationKey: "generation",
            generation: 2
        ) == 600)
        precondition(scaleDefaults.integer(forKey: "percent") == 600
                     && scaleDefaults.integer(forKey: "generation") == 2,
                     "first load must persist both the doubled value and its generation")
        precondition(PetCharacterScale.loadPersistedPercent(
            defaults: scaleDefaults,
            percentKey: "percent",
            generationKey: "generation",
            generation: 2
        ) == 600, "restart must not double a migrated preference twice")
        precondition(PetCharacterScale.factor(200) == 2.0)

        // CHARACTER SPEED: scales the playback clock, never sprite or card geometry.
        precondition(PetAnimationSpeed.defaultPercent == 100)
        precondition(PetAnimationSpeed.clamp(1) == 25)
        precondition(PetAnimationSpeed.clamp(900) == 200)
        precondition(PetAnimationSpeed.factor(25) == 0.25)
        precondition(PetAnimationSpeed.factor(200) == 2.0)
        let speedSuite = "com.gotcos.control.tests.animation-speed.\(UUID().uuidString)"
        let speedDefaults = UserDefaults(suiteName: speedSuite)!
        defer { speedDefaults.removePersistentDomain(forName: speedSuite) }
        precondition(PetAnimationSpeed.loadPersistedPercent(
            defaults: speedDefaults,
            percentKey: "speed"
        ) == 100, "a fresh install must play authored speed")
        speedDefaults.set(10, forKey: "speed")
        precondition(PetAnimationSpeed.loadPersistedPercent(
            defaults: speedDefaults,
            percentKey: "speed"
        ) == 25, "a stored speed must clamp before playback")

        precondition(PetSpritePose.idle.spriteHeight(64, scale: 2) == 128,
                     "the character dial must scale the sprite frame")
        precondition(PetSpritePose.swarm.spriteHeight(64, scale: 2) == 128,
                     "multi-session art must not grow 1.55x above the solo character")
        precondition(PetSpritePose.idle.spriteHeight(64) == 64,
                     "an unscaled call must stay at the configured pixel size")
        precondition(PetSize(preset: .medium, customPixels: 64).length(22) == 22,
                     "card metrics must not read the character dial")
        let fitted = PetSpritePose.swarm.fittedCharacterScale(
            6,
            pixels: 128,
            aspect: 0.9,
            available: CGSize(width: 1440, height: 900),
            reservedChrome: CGSize(width: 72, height: 360)
        )
        let fittedSize = PetSpritePose.swarm.renderSize(128, scale: fitted, aspect: 0.9)
        precondition(fittedSize.height <= 540.5,
                     "maximum cinematic art must fit above the reserved chrome")
        precondition(PetSpritePose.swarm.fittedCharacterScale(
            6,
            pixels: 80,
            aspect: 0.9,
            available: CGSize(width: 2880, height: 1590),
            reservedChrome: CGSize(width: 45, height: 225)
        ) == 6, "Miles's saved 80px setting must receive the full doubled scale")

        // CINEMATIC COUNT PERSISTENCE: playback must slice the stitched strip
        // by its true cell count, not an aspect guess (996/256 -> 3 over a
        // 4-cell strip bled half-droids across every frame edge).
        let cineTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cos-cine-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: cineTmp)
        try! FileManager.default.createDirectory(at: cineTmp, withIntermediateDirectories: true)
        let board = spriteProbe(width: 1600, height: 100, blobs: [
            (x: 60, w: 240, y: 20, h: 60),
            (x: 460, w: 240, y: 20, h: 60),
            (x: 860, w: 240, y: 20, h: 60),
            (x: 1260, w: 240, y: 20, h: 60),
        ])
        let boardURL = cineTmp.appendingPathComponent("04-escalation.png")
        try! NSBitmapImageRep(data: board.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: boardURL)
        try! PetSpriteStore.installGrid(from: boardURL, columns: 4, rows: 1,
                                        cells: PetSpritePose.escalationCells, into: cineTmp)
        precondition(PetSpriteStore.cinematicFrameCount(in: cineTmp) == 4,
                     "installGrid must persist the cinematic strip's true frame count")
        // A newly chosen sprite for a cinematic pose must retire the stitched
        // strip; frames(for:) prefers it, so a stale strip would render the old
        // pack's art forever.
        let singleURL = cineTmp.appendingPathComponent("one-scene.png")
        let single = spriteProbe(width: 120, height: 100, blobs: [(x: 20, w: 80, y: 20, h: 60)])
        try! NSBitmapImageRep(data: single.tiffRepresentation!)!
            .representation(using: .png, properties: [:])!.write(to: singleURL)
        // A PACK install runs boards and pose strips in one manifest loop, and
        // the combat strip (.duel) comes after the escalation board. Retiring
        // the cinematic there would delete the strip the board just wrote.
        _ = try! PetSpriteStore.installPose(.duel, from: singleURL, frames: 1,
                                            into: cineTmp, retireCinematic: false)
        precondition(PetSpriteStore.cinematicFrameCount(in: cineTmp) == 4,
                     "a pack's own pose strip must not delete the board's cinematic")
        _ = try! PetSpriteStore.installPose(.trio, from: singleURL, frames: 1, into: cineTmp)
        precondition(PetSpriteStore.cinematicFrameCount(in: cineTmp) == nil,
                     "choosing a cinematic pose sprite must retire the stale stitched strip")
        PetSpriteStore.removeAll(from: cineTmp)
        precondition(PetSpriteStore.cinematicFrameCount(in: cineTmp) == nil,
                     "removeAll must clear the cinematic frame-count meta")
        try? FileManager.default.removeItem(at: cineTmp)
    }

    private static func checkCursorAgentTabMatch() {
        precondition(CursorAgentTabMatch.matches("Hello there world", want: "Hello there world"))
        precondition(CursorAgentTabMatch.matches("HELLO THERE WORLD", want: "Hello there world"))
        precondition(!CursorAgentTabMatch.matches("short", want: "short"),
                     "short labels are too common to click")
        precondition(CursorAgentTabMatch.matches("Hello there…", want: "Hello there world extra"))
        precondition(CursorAgentTabMatch.matches("Hello there...", want: "Hello there world extra"))
        precondition(CursorAgentTabMatch.matches("Hello there world extra stuff", want: "Hello there world extra"))
        precondition(!CursorAgentTabMatch.matches("MU-Chief-Staff — ControllerModel.swift",
                                                  want: "ControllerModel.swift extra words"),
                     "an IDE window title must not match a session name")
        precondition(!CursorAgentTabMatch.matches("something else entirely here",
                                                  want: "Hello there world extra"))
        precondition(CursorAgentTabMatch.matches("Chat title. Voice profile creation bug",
                                                 want: "Voice profile creation bug"),
                     "Cursor's accessible row prefix must be stripped before matching")
        precondition(CursorAgentTabMatch.matches("chat title. HELLO THERE WORLD", want: "Hello there world"))
        precondition(!CursorAgentTabMatch.matches("Chat title. short", want: "short"),
                     "the minimum-length gate applies to the stripped label")
        precondition(CursorAgentTabMatch.matches("Chat title. Hello there…", want: "Hello there world extra"),
                     "prefix strip must compose with the truncation branch")
        precondition(
            ClaudeSessionRowMatch.matches(
                "Idle Reddit Posts GOTCOS.com(fork)",
                want: "Reddit Posts GOTCOS.com(fork)"
            ),
            "Claude sidebar rows prefix Idle"
        )
        precondition(
            ClaudeSessionRowMatch.matches(
                "Awaiting input Fireflies meeting sync",
                want: "Fireflies meeting sync"
            )
        )
        precondition(
            !CursorAgentTabMatch.matches(
                "Idle Reddit Posts GOTCOS.com(fork)",
                want: "Reddit Posts GOTCOS.com(fork)"
            ),
            "the Agents matcher must not treat Idle as part of the title"
        )
        precondition(
            !ClaudeSessionRowMatch.matches("Idle short", want: "short"),
            "short Claude labels are too common to click"
        )
    }

    private static func checkAppUpdateMerging() {
        let offer = AppUpdateInfo([
            "updateAvailable": .bool(true),
            "latestVersion": .string("0.5.89"),
            "latestBuild": .number(127),
            "reason": .string("newer"),
            "noticeId": .string("keep-me"),
            "noticeTitle": .string("Title"),
            "noticeBody": .string("Body"),
        ])
        precondition(offer.shouldSurface)
        precondition(offer.hasNotice)

        let unreachable = AppUpdateInfo([
            "updateAvailable": .bool(false),
            "reason": .string("unreachable"),
        ])
        let kept = AppUpdateInfo.merging(previous: offer, incoming: unreachable)
        precondition(kept.shouldSurface, "unreachable must not wipe a live offer")
        precondition(kept.latestVersion == "0.5.89")
        precondition(kept.hasNotice, "unreachable must not wipe the publisher notice")

        let malformed = AppUpdateInfo([
            "updateAvailable": .bool(false),
            "reason": .string("malformed"),
        ])
        precondition(AppUpdateInfo.merging(previous: offer, incoming: malformed).shouldSurface)

        let upToDate = AppUpdateInfo([
            "updateAvailable": .bool(false),
            "latestVersion": .string("0.5.89"),
            "reason": .string("upToDate"),
        ])
        let cleared = AppUpdateInfo.merging(previous: offer, incoming: upToDate)
        precondition(!cleared.shouldSurface, "upToDate must clear the badge")

        let kill = AppUpdateInfo([
            "updateAvailable": .bool(false),
            "reason": .string("killSwitch"),
        ])
        precondition(!AppUpdateInfo.merging(previous: offer, incoming: kill).shouldSurface)

        let idle = AppUpdateInfo()
        let fromIdle = AppUpdateInfo.merging(previous: idle, incoming: unreachable)
        precondition(!fromIdle.shouldSurface, "no prior offer means unreachable stays quiet")
        print("COS Control: AppUpdateInfo.merging sticky-offer contract passed")
    }

    private static func checkMenuBarIcon() {
        let running = MenuBarIcon.compose(systemName: "eyeglasses", variant: .normal)
        let runningBadge = MenuBarIcon.compose(systemName: "eyeglasses", variant: .updateReady)
        let down = MenuBarIcon.compose(systemName: "eyeglasses.slash", variant: .normal)
        let downBadge = MenuBarIcon.compose(systemName: "eyeglasses.slash", variant: .updateReady)
        let tiffs = [running, runningBadge, down, downBadge].map { $0.tiffRepresentation ?? Data() }
        precondition(tiffs.allSatisfy { !$0.isEmpty }, "composed status images must have pixels")
        precondition(Set(tiffs).count == 4, "running x update must produce 4 distinct images")
        // 2026-10-09: the plain glasses follow the menu bar (template); the update-ready glasses are gold (not a
        // template, which a menu bar would draw in one color).
        precondition(running.isTemplate && down.isTemplate, "the plain glasses stay a template image")
        precondition(!runningBadge.isTemplate && !downBadge.isTemplate, "the update-ready glasses carry their own color")
        precondition(runningBadge.size.height == running.size.height && runningBadge.size.width == running.size.width + MenuBarIcon.dotRoom,
                     "the ready glasses are the glyph 1:1 plus the dot's room on the right")
        precondition(running.size.width > running.size.height + 1,
                     "eyeglasses must stay landscape; a square canvas is the 0.5.90 skew")
        print("COS Control: MenuBarIcon compose distinctness passed")
    }

    private static func checkOpenPetsCatalogRow() {
        let row = OpenPetsCatalogRow(.object([
            "id": .string("tmuxai"),
            "displayName": .string("TmuxAI Official"),
            "description": .string("ignored"),
            "preview": .string("https://openpets.dev/pets/tmuxai-openpets/thumb.webp"),
            "zip": .string("https://zip.openpets.dev/pets/tmuxai-openpets/tmuxai.zip"),
            "category": .string("western"),
            "subcategory": .string("tools"),
        ]))
        precondition(row?.id == "tmuxai")
        precondition(row?.preview == "https://openpets.dev/pets/tmuxai-openpets/thumb.webp",
                     "preview must be the catalog URL, never synthesized from id")
        precondition(OpenPetsCatalogRow(.object(["displayName": .string("x")])) == nil)
        print("COS Control: OpenPets catalog row decode passed")
    }

    private static func checkOrphanCapture() {
        let recoverable = OrphanCapture(.object([
            "sessionId": .string("meeting_1786237535593"),
            "chunkFiles": .number(12),
            "ageHours": .number(2.5),
            "recovered": .bool(false),
            "recovering": .bool(false),
            "recoverable": .bool(true),
        ]))
        precondition(recoverable?.recoverable == true)
        precondition(recoverable?.label.contains("12 chunks") == true)
        precondition(OrphanCapture(.object(["chunkFiles": .number(12)])) == nil,
                     "orphan rows without sessionId are dropped")
        let stranded = StrandedCapture(.object([
            "sessionId": .string("meeting_live"),
            "idleMinutes": .number(40),
            "capturedMinutes": .number(18),
            "chunks": .number(90),
        ]))
        precondition(stranded?.label.contains("ready to save") == true && stranded?.canSave == true)
        let silent = StrandedCapture(.object(["sessionId": .string("silent"), "chunks": .number(0), "canSave": .bool(false), "transcriptState": .string("no_speech")]))
        precondition(silent?.canSave == false && silent?.label.contains("No usable speech detected") == true)
        let legacyEmpty = StrandedCapture(.object(["sessionId": .string("empty"), "chunks": .number(0)]))
        precondition(legacyEmpty?.canSave == false && legacyEmpty?.label.contains("Transcript unavailable") == true)
        precondition(stranded?.label.contains("Meetings to review") == false,
                     "stranded copy must never collide with Speakers review")
    }

    private static func confirmableVoice(
        label: String, reliability: String, asserted: Bool,
        isOwner: Bool = false, confirmed: Bool = false
    ) -> ReviewVoice? {
        ReviewVoice(.object([
            "label": .string(label),
            "segments": .number(1),
            "isOwner": .bool(isOwner),
            "reliability": .string(reliability),
            "nameAsserted": .bool(asserted),
            "confirmedByHuman": .bool(confirmed),
            "assertionBlockers": .array([.string("similarity 0.56 below 0.65")]),
            "thrashesWith": .array([]),
            "phrases": .array([]),
        ]))
    }

    /// Who can have their own candidate name vouched for.
    ///
    /// The case that prompted this: a row displaying "Unidentified voice" whose
    /// LABEL is already "Queen Ukaoma" at 0.56. A rename cannot express it
    /// (from == to is rejected server-side) and the match list excluded the
    /// name, so the panel offered no way forward at all.
    private static func checkConfirmEligibility() {
        precondition(confirmableVoice(label: "Queen Ukaoma", reliability: "weak", asserted: false)?
            .canConfirmCandidate == true, "a demoted candidate must be confirmable")
        precondition(confirmableVoice(label: "Luke Henry", reliability: "unreliable", asserted: false)?
            .canConfirmCandidate == true, "an unreliable candidate must be confirmable")

        // Nothing to confirm: no candidate was ever proposed.
        precondition(confirmableVoice(label: "Ext", reliability: "unattributed", asserted: false)?
            .canConfirmCandidate == false, "an unattributed row has no candidate")
        // Already asserted — confirming adds nothing.
        precondition(confirmableVoice(label: "Gina Obert", reliability: "confident", asserted: true)?
            .canConfirmCandidate == false, "an asserted name needs no confirmation")
        // The wearer is established by the device, not by vouching.
        precondition(confirmableVoice(label: "MU", reliability: "weak", asserted: false, isOwner: true)?
            .canConfirmCandidate == false, "the owner is never confirmed this way")
        // Idempotent: the button disappears once it has been used.
        precondition(confirmableVoice(label: "Queen Ukaoma", reliability: "weak", asserted: true, confirmed: true)?
            .canConfirmCandidate == false, "an already-confirmed row stops offering it")
        // Defensive, and the only case that actually exercises the confirmed
        // term: a server reporting confirmed WITHOUT asserting would be a bug,
        // and re-offering the action would append a second identical row to an
        // append-only ledger. The mutation that removes `!confirmedByHuman`
        // passes without this, because `!nameAsserted` short-circuits above.
        precondition(confirmableVoice(label: "Queen Ukaoma", reliability: "weak", asserted: false, confirmed: true)?
            .canConfirmCandidate == false, "confirmed never re-offers, even if the server did not assert")

        // 0.5.363: a one-click "Yes, this is ..." only at 0.65 or more. Weaker, and a row with no similarity, ask one step further in.
        func with(_ similarity: Double?) -> ReviewVoice? {
            var fields: [String: JSONValue] = ["label": .string("Ryan"), "segments": .number(1), "isOwner": .bool(false), "reliability": .string("weak"), "nameAsserted": .bool(false),
                                               "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]
            if let similarity { fields["meanSimilarity"] = .number(similarity) }
            return ReviewVoice(.object(fields))
        }
        precondition(with(0.58)?.confirmsInOneClick == false && with(0.58)?.canConfirmCandidate == true, "a weak candidate is not one click, and can still be confirmed")
        precondition(with(0.65)?.confirmsInOneClick == true && with(0.9)?.confirmsInOneClick == true && with(nil)?.confirmsInOneClick == false, "the bar is 0.65, and no similarity is not strong")

        // Old server: the flag is absent, which must read as not-confirmed
        // rather than crashing or defaulting to true.
        let legacy = ReviewVoice(.object([
            "label": .string("Queen Ukaoma"), "segments": .number(1), "isOwner": .bool(false),
            "reliability": .string("weak"), "nameAsserted": .bool(false),
            "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([]),
        ]))
        precondition(legacy?.confirmedByHuman == false, "absent flag reads as not confirmed")
        precondition(legacy?.canConfirmCandidate == true, "an old server still offers the action")
    }

    /// A review payload, optionally carrying the 6.21.26+ coverage field.
    private static func review(assertedSegments: Int?) -> SpeakerReview? {
        var o: [String: JSONValue] = [
            "sessionId": .string("meeting_1786109145248_0i1xv3"),
            "title": .string("International TEFL Engagement Scoping"),
            "segments": .number(379),
            "attributed": .bool(true),
            "durationMs": .number(1_800_000),
            "voices": .array([]),
            "timeline": .array([]),
        ]
        if let a = assertedSegments { o["assertedSegments"] = .number(Double(a)) }
        return SpeakerReview(.object(o))
    }

    /// An older server omits `assertedSegments`. It must read as UNKNOWN, never
    /// as zero: the house `?? 0` would render "0 of 379 segments named" on a
    /// perfectly well-attributed meeting — a confident false statement, and the
    /// same class as the 404-means-audio-expired bug guarded in run.sh.
    private static func checkAssertedSegmentsBackCompat() {
        precondition(review(assertedSegments: 177)?.assertedSegments == 177, "present value decodes")
        precondition(review(assertedSegments: 0)?.assertedSegments == 0, "a real zero survives")
        precondition(review(assertedSegments: nil)?.assertedSegments == nil, "absent must be nil, NOT 0")
        // The rest of the struct still decodes when the field is missing.
        precondition(review(assertedSegments: nil)?.segments == 379, "old server still usable")
    }

    /// Talk time must never be invented for a voice the panel will not name,
    /// and must read as UNKNOWN rather than zero on a server that omits it.
    private static func checkSpeakingTime() {
        func rv(_ label: String, _ ms: Int?, asserted: Bool) -> ReviewVoice? {
            var o: [String: JSONValue] = [
                "label": .string(label), "segments": .number(12),
                "reliability": .string(asserted ? "confident" : "weak"),
                "nameAsserted": .bool(asserted), "assertionBlockers": .array([]),
                "thrashesWith": .array([]), "phrases": .array([]),
            ]
            if let ms { o["speakingMs"] = .number(Double(ms)) }
            return ReviewVoice(.object(o))
        }
        func review(_ voices: [JSONValue], attributed: Int?, unattributed: Int?) -> SpeakerReview? {
            var o: [String: JSONValue] = [
                "sessionId": .string("meeting_x"), "title": .string("t"),
                "segments": .number(100), "attributed": .bool(true),
                "durationMs": .number(600_000), "voices": .array(voices),
                "timeline": .array([]),
            ]
            if let attributed { o["attributedSpeakingMs"] = .number(Double(attributed)) }
            if let unattributed { o["unattributedSpeakingMs"] = .number(Double(unattributed)) }
            return SpeakerReview(.object(o))
        }
        precondition(rv("A", 5000, asserted: true)?.speakingMs == 5000, "present decodes")
        precondition(rv("A", nil, asserted: true)?.speakingMs == nil, "absent must be nil, NOT 0")

        let named = rv("Gina", 30_000, asserted: true)!
        let weak = rv("Navaz", 10_000, asserted: false)!
        // Two named voices whose union is SMALLER than their sum — the crosstalk
        // case. Shares must still total 100%, not 105%.
        let two = review([
            .object(["label": .string("MU"), "segments": .number(1), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(258_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
            .object(["label": .string("Edward"), "segments": .number(1), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(156_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: 396_000, unattributed: 0)!
        let shares = two.voices.compactMap { two.shareOfIdentified($0) }
        precondition(shares.count == 2, "both named voices get a share")
        precondition(abs(shares.reduce(0, +) - 1.0) < 0.001,
                     "shares must total 100% — a union denominator gave 105%")

        // THE FLOOR. A share is a fraction of the IDENTIFIED speech, so at 40%
        // coverage "53%" can be 21% of the room. The clipboard has always
        // refused these; the panel drew them anyway on 170 of 355 real meetings
        // while a comment claimed the two could never disagree. Neither the gate
        // nor the 0.6 value had ANY execution coverage — both mutations passed.
        let lowCoverage = review([
            .object(["label": .string("MU"), "segments": .number(9), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(450_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
            .object(["label": .string("Niala Samnarine"), "segments": .number(5), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(314_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: 404_000, unattributed: 596_000)!
        precondition(abs((lowCoverage.speakingCoverage ?? 1) - 0.404) < 0.001, "40.4% coverage fixture")
        precondition(lowCoverage.voices.allSatisfy { lowCoverage.shareOfIdentified($0) == nil },
                     "no share may be reported below the coverage floor")

        // Just ABOVE the floor, the same rows must still get their shares — a
        // gate that suppressed everything would also pass the test above.
        let okCoverage = review([
            .object(["label": .string("MU"), "segments": .number(9), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(450_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
            .object(["label": .string("Niala Samnarine"), "segments": .number(5), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(314_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: 700_000, unattributed: 300_000)!
        precondition(lowCoverage.voices.count == okCoverage.voices.count, "same shape, different coverage")
        precondition(okCoverage.voices.compactMap { okCoverage.shareOfIdentified($0) }.count == 2,
                     "above the floor, shares are still reported")

        // Exactly AT the floor shows, matching the server's `>=` comparison.
        let atFloor = review([
            .object(["label": .string("MU"), "segments": .number(9), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(600_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
            .object(["label": .string("Gina Obert"), "segments": .number(4), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(200_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: 600_000, unattributed: 400_000)!
        precondition(atFloor.speakingCoverage == 0.6, "exactly the floor")
        precondition(atFloor.voices.compactMap { atFloor.shareOfIdentified($0) }.count == 2,
                     "0.6 itself must SHOW, matching the server's >= comparison")

        // UNKNOWN coverage must suppress too. The server writes
        // `coverage !== null && coverage >= FLOOR`; an `if let` on this side
        // would show a share precisely where we know least about it.
        let noCoverage = review([
            .object(["label": .string("MU"), "segments": .number(9), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(450_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
            .object(["label": .string("Gina Obert"), "segments": .number(4), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(120_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: nil, unattributed: nil)!
        precondition(noCoverage.speakingCoverage == nil, "coverage genuinely unknown")
        precondition(noCoverage.voices.allSatisfy { noCoverage.shareOfIdentified($0) == nil },
                     "unknown coverage must suppress shares, not show them")

        // The review must carry the SAME voices the share is computed over — the
        // denominator now reads `voices`, so a stub array yields no share.
        let r = review([
            .object(["label": .string("Gina"), "segments": .number(12), "reliability": .string("confident"),
                     "nameAsserted": .bool(true), "speakingMs": .number(30_000),
                     "assertionBlockers": .array([]), "thrashesWith": .array([]), "phrases": .array([])]),
        ], attributed: 30_000, unattributed: 10_000)!
        // Share is over NAMED speech, so the only named voice holds 100%.
        precondition(r.shareOfIdentified(named).map { abs($0 - 1.0) < 0.001 } == true, "share over named speech")
        // A voice the panel will not name gets no share at all.
        precondition(r.shareOfIdentified(weak) == nil, "unnamed voice must not get a share")
        // Coverage is named / (named + unnamed) = 75%.
        precondition(r.speakingCoverage.map { abs($0 - 0.75) < 0.001 } == true, "coverage")
        // An old server reporting neither bucket yields no coverage, not 0%.
        precondition(review([], attributed: nil, unattributed: nil)?.speakingCoverage == nil,
                     "absent buckets must be nil coverage, NOT zero")
    }

    /// The readable meeting: section selection, and the popover text transform.
    ///
    /// `MeetingContent` had ZERO execution coverage — the same gap SpeakerReview
    /// had, which is why `checkAssertedSegmentsBackCompat` exists.
    private static func checkMeetingContent() {
        func content(_ extra: [JSONValue] = [], summary: String = "the summary",
                     decisions: String = "   ") -> MeetingContent? {
            MeetingContent(.object([
                "sessionId": .string("meeting_x"),
                "title": .string("A Meeting"),
                "date": .string("2026-08-06"),
                "durationMin": .number(26),
                "scribeAvailable": .bool(true),
                "summary": .string(summary),
                "topics": .string(""),
                "decisions": .string(decisions),
                "actions": .string("### High Confidence\n- [ ] do the thing (**Gina**)"),
                "transcriptChars": .number(26789),
                "summaryChars": .number(2184),
                "fullChars": .number(28925),
                "coverage": .number(0.099),
                "sharesReported": .bool(false),
                "extras": .array(extra),
                "clipboardSummary": .string("s"),
                "clipboardFull": .string("f"),
            ]))
        }
        let c = content()!
        // Whitespace-only sections are dropped, not rendered as bare headings.
        precondition(c.sections.map(\.0) == ["Summary", "Action items"], "empty sections dropped")
        precondition(c.summaryChars == 2184 && c.fullChars == 28925, "both sizes decode")
        precondition(c.sharesReported == false, "share suppression carried from the server")

        // Unrecognised sections are carried, not discarded — v1 lost 116,820
        // characters corpus-wide including Miles's own Granola write-up.
        let withExtra = content([.object([
            "heading": .string("Granola Structured Notes (canonical)"),
            "body": .string("the canonical notes"),
        ])])!
        precondition(withExtra.sections.map(\.0).contains("Granola Structured Notes (canonical)"),
                     "extras reach the panel")
        // An empty-bodied extra is filtered at decode.
        let emptyExtra = content([.object([
            "heading": .string("Nothing"), "body": .string("   "),
        ])])!
        precondition(!emptyExtra.sections.map(\.0).contains("Nothing"), "blank extra dropped")

        // Text(_: String) does not parse markdown, so the panel softens it.
        let panel = MeetingContent.panelText(c.actions)
        precondition(!panel.contains("###"), "heading markers softened")
        precondition(!panel.contains("- [ ]"), "task box softened")
        precondition(!panel.contains("**"), "bold markers softened")
        // UNPAIRED markers are not emphasis. Stripping unconditionally turned
        // `2**3` into `23` and `**/blog` into `/blog` (18 real occurrences).
        precondition(MeetingContent.panelText("use 2**3 exponent").contains("2**3"),
                     "an unpaired ** is content, not emphasis")
        precondition(MeetingContent.panelText("ignore **/blog paths").contains("**/blog"),
                     "a glob is content, not emphasis")
        precondition(!MeetingContent.panelText("a **bold** word").contains("**"),
                     "a paired ** is still softened")

        // The inline write-up is bounded; the clipboard is not.
        let long = String(repeating: "word ", count: 2_000)
        let preview = MeetingContent.panelPreview(long)
        precondition(preview.count < 1_100, "the panel preview must be bounded")
        precondition(preview.contains("more characters"), "the remainder must be accounted for, not hidden")
        precondition(!preview.hasSuffix("wor"), "the cut must land on a word boundary")
        precondition(MeetingContent.panelPreview("short enough") == "short enough",
                     "a short section is untouched")
        precondition(panel.contains("HIGH CONFIDENCE"), "heading text survives, uppercased")
        precondition(panel.contains("do the thing"), "content survives")

        // A real scribe repeats its own `##` headings, so two sections can share a
        // display name. They must both survive as distinct entries — the panel
        // keys the ForEach by position for exactly this reason.
        let dupes = content([
            .object(["heading": .string("Notes"), "body": .string("first")]),
            .object(["heading": .string("Notes"), "body": .string("second")]),
        ])!
        precondition(dupes.sections.filter { $0.0 == "Notes" }.count == 2,
                     "duplicate headings must not collapse")

        // Never silence: a 404 names the version, anything else names the failure.
        precondition(MeetingContent.unavailableMessage(nil) == nil, "loaded content renders nothing")
        precondition(MeetingContent.unavailableMessage("route_absent")?.contains("6.21.28") == true,
                     "an old server is told which version it needs")
        precondition(MeetingContent.unavailableMessage("error")?.contains("could not be loaded") == true,
                     "a real failure is named, not hidden")
        precondition(MeetingContent.unavailableMessage("something new") != nil,
                     "an unrecognised reason still says something")

        // An older server sends none of it; init? must still succeed.
        // BLOCKER, measured against the running server: published 6.21.28 serves
        // /content WITHOUT summaryChars/fullChars, so `?? 0` labelled the button
        // "Full (1 KB)" for real 54,451-character payloads. The strings are
        // present in that same response, so they are the fallback.
        let noSizes = MeetingContent(.object([
            "sessionId": .string("meeting_sizes"),
            "clipboardSummary": .string(String(repeating: "s", count: 3_500)),
            "clipboardFull": .string(String(repeating: "f", count: 54_451)),
        ]))
        precondition(noSizes?.fullChars == 54_451, "fullChars falls back to the string length")
        precondition(noSizes?.summaryChars == 3_500, "summaryChars falls back to the string length")
        precondition((noSizes?.fullChars ?? 0) / 1024 == 53, "the KB label reads 53, not 1")
        // An explicit server-sent count still wins.
        let withSizes = MeetingContent(.object([
            "sessionId": .string("meeting_sizes2"),
            "clipboardFull": .string("short"),
            "fullChars": .number(99),
        ]))
        precondition(withSizes?.fullChars == 99, "an explicit fullChars wins over the string length")

        // 2026-08-07: "Clem Ukaoma" removed from a call that was only Miles and
        // Queen. All 8 label sites rewritten; the panel still read "Miles, Queen,
        // and Clem talk through...". The server records proseStale; the panel must
        // say it before the user reads the prose.
        let removedC = MeetingContent(.object([
            "sessionId": .string("meeting_rm"),
            "removedNames": .array([.object([
                "label": .string("Clem Ukaoma"), "proseStale": .bool(true),
            ])]),
        ]))
        precondition(removedC?.removedNames.count == 1, "removedNames decodes")
        let warn = MeetingContent.removalWarning(removedC?.removedNames ?? [])
        precondition(warn?.contains("You removed") == true, "the warning states the removal")
        precondition(warn?.contains("Clem Ukaoma") == true, "the warning names the person")
        precondition(warn?.contains("still uses the name") == true, "it explains why the prose is wrong")
        precondition(MeetingContent.removalWarning([(label: "X", proseStale: false)]) == nil,
                     "a clean-prose removal needs no warning above the write-up")
        precondition(MeetingContent.removalWarning([]) == nil, "no removals, no warning")
        precondition(MeetingContent(.object(["sessionId": .string("m")]))?.removedNames.isEmpty == true,
                     "absent removedNames decodes to empty, not a crash")

        let bare = MeetingContent(.object(["sessionId": .string("meeting_y")]))
        precondition(bare != nil && bare?.scribeAvailable == false, "older server degrades")
        precondition(bare?.sections.isEmpty == true, "no sections without bodies")
    }

    /// A fork inherits its parent's title, so the two rows are pixel-identical without
    /// a disambiguator. Measured 2026-08-18: two live sessions both named "COS-glasses
    /// Server work (meetings)" with distinct ids, and 8 duplicate-title groups in 69 rows.
    private static func checkAmbiguousTitles() {
        func session(_ id: String, _ name: String) -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string(id),
                "name": .string(name),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string("running"),
                "alive": .bool(true),
            ]))!
        }
        // The real case: a fork and its parent, distinct ids, identical name.
        let forked = [
            session("31732572-0018-422f-a6fb-47913e15cf31", "COS-glasses Server work (meetings)"),
            session("a4b2b4dd-e40c-4b08-8a11-c89a018c197d", "COS-glasses Server work (meetings)"),
            session("sess_solo", "Quilt portfolio SEO audit review"),
        ]
        let dupes = ClaudeSession.ambiguousTitles(in: forked)
        precondition(dupes == ["COS-glasses Server work (meetings)"],
                     "a fork and its parent must be flagged ambiguous, and nothing else")

        // A unique set flags nothing — the badge must not appear on every row.
        precondition(ClaudeSession.ambiguousTitles(in: [session("a", "One"), session("b", "Two")]).isEmpty,
                     "distinct titles must not be flagged")

        // Whitespace must not create a false distinction.
        precondition(ClaudeSession.ambiguousTitles(in: [session("a", "Same "), session("b", " Same")])
                     == ["Same"], "titles differing only by whitespace are the same title")

        // Untitled rows (7 measured) fall back through `title`: name -> workspace -> id.
        // So two untitled sessions in the SAME workspace genuinely share a title and ARE
        // indistinguishable — flagging them is correct, not a false positive. This
        // assertion originally claimed the opposite and the test caught it.
        precondition(ClaudeSession.ambiguousTitles(in: [session("a", ""), session("b", "")])
                     == ["MU-Chief-Staff"],
                     "two untitled rows in one workspace share a title and must be flagged")

        // The guard that matters: a title that resolves to empty is skipped, never
        // grouped. Unreachable via `title` today (it ends at the unique session id), so
        // this pins the guard rather than a live case.

        print("COS Control: fork/duplicate title disambiguation passed")
    }

    /// Dropping an idle row is a VIEW decision: nothing about the session
    /// changes, and any new activity supersedes the drop on its own.
    private static func checkPetDismissals() {
        func session(_ id: String, state: String, ageMinutes: Double) -> ClaudeSession {
            let stamp = ISO8601DateFormatter().string(
                from: Date().addingTimeInterval(-ageMinutes * 60)
            )
            return ClaudeSession(.object([
                "id": .string(id),
                "name": .string(id),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string(state),
                "alive": .bool(true),
                "updatedAt": .string(stamp),
            ]))!
        }

        let parked = session("a", state: "waiting", ageMinutes: 30)
        let fresh = session("b", state: "waiting", ageMinutes: 2)
        let busy = session("c", state: "running", ageMinutes: 90)

        precondition(PetDismissals.isDismissable(parked), "a 30-minute-idle row must be droppable")
        precondition(!PetDismissals.isDismissable(fresh), "a 2-minute-idle row must not be droppable")
        precondition(!PetDismissals.isDismissable(busy),
                     "a RUNNING row is never droppable however old its stamp")
        precondition(PetDismissals.idleGrace == 600, "the idle grace is meant to be ten minutes")

        var drops = PetDismissals()
        drops.dismiss(parked)
        precondition(drops.hides(parked), "the dismissed row is still listed")
        // Ids carry the provider prefix ("claude:a"), which is also what the
        // dismissal map keys on -- so the two must agree.
        precondition(drops.filter([parked, fresh, busy]).map(\.id) == ["claude:b", "claude:c"],
                     "only the dismissed row may disappear")
        precondition(drops.stamps.keys.first == parked.id,
                     "the map must key on the same id the filter compares")

        // Same id, new stamp: the session started moving again, so the drop
        // no longer applies. This is what keeps a drop from being a delete.
        let revived = session("a", state: "running", ageMinutes: 0)
        precondition(!drops.hides(revived), "activity must supersede a dismissal")

        // Pruning is against the UNFILTERED list. Pruning against the filtered
        // one would forget the drop on the very next poll and walk it back in.
        var kept = drops
        kept.prune(against: [parked, fresh, busy])
        precondition(kept.hides(parked), "pruning against the full list must keep a live dismissal")
        var forgotten = drops
        forgotten.prune(against: [fresh, busy])
        precondition(!forgotten.hides(parked), "a row that is gone must not be remembered forever")
        precondition(forgotten.stamps.isEmpty, "the dismissal map must not grow without bound")

        print("COS Control: idle pet rows drop from the list without touching the session")
    }

    /// D1: the per-id detector, execution-tested without ControllerModel.
    /// 0.5.229: COS automation's Claude runs are scheduled jobs. A job row reads as its job, the pet keeps
    /// one DONE row per job with today's run count, and the Sessions tab keeps today's finished runs.
    private static func checkScheduledJobs() {
        func job(_ native: String, _ state: String, label: String = "Meeting watcher") -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string(native), "name": .string("scripts-b8"), "workspace": .string("scripts"),
                "state": .string(state), "alive": .bool(state == "running"),
                "createdAt": .string("2026-09-14T19:57:14Z"), "updatedAt": .string("2026-09-14T19:58:00Z"),
                "origin": .string("job"), "jobLabel": .string(label), "jobScript": .string("sync_meetings.py"),
            ]))!
        }
        let running = job("3d8702ff", "running")
        precondition(running.isScheduledJob && running.title == "Meeting watcher" && running.providerLabel == "Scheduled job"
            && running.petLiveLine == "sync_meetings.py", "a job row reads as its job, its script and a Scheduled job badge")
        let plain = ClaudeSession(.object(["id": .string("5200eb02"), "name": .string("Event Hub"),
                                           "state": .string("running"), "alive": .bool(true)]))!
        precondition(!plain.isScheduledJob && plain.title == "Event Hub" && plain.providerLabel == "Claude" && plain.petLiveLine == "working",
            "a session without the job origin reads exactly as before")

        let now = ISO8601DateFormatter().date(from: "2026-09-14T20:00:00Z")!
        let emitted = PetCompletionDetector.diff(previous: [running, plain], current: [], suppressedIDs: [], now: now)
        let jobChip = emitted.first(where: \.isScheduledJob)
        precondition(emitted.count == 2 && jobChip?.id == "claude:job:Meeting watcher" && jobChip?.seen == true
            && jobChip?.runsToday == 1 && jobChip?.workspace == "Scheduled job" && jobChip?.summary == "sync_meetings.py",
            "a finished job emits its job's one row, already seen, counting one run")
        var ring = PetCompletionDetector.apply(existing: [], fresh: emitted, previous: [running, plain], current: [], now: now)
        let later = now.addingTimeInterval(120)
        let secondRun = job("9a1b2c3d", "running")
        ring = PetCompletionDetector.apply(
            existing: ring,
            fresh: PetCompletionDetector.diff(previous: [secondRun], current: [], suppressedIDs: [], now: later),
            previous: [secondRun], current: [], now: later)
        let collapsed = ring.filter(\.isScheduledJob)
        precondition(ring.count == 2 && collapsed.count == 1 && collapsed[0].runsToday == 2 && collapsed[0].finishedAt == later,
            "two runs of one job keep one row with the newest finish and a count of two")
        precondition(PetLedger.resolve(sessions: [], completions: ring).unseen == 1,
            "a job finishing never counts as NEW; the session's finish still does")
        precondition(collapsed[0].runsLabel(now: later) == "2 runs today"
            && collapsed[0].runsLabel(now: later.addingTimeInterval(24 * 3600)) == "2 runs",
            "the job row says how many runs finished today")
        let tomorrow = later.addingTimeInterval(24 * 3600)
        let nextDay = PetCompletionDetector.apply(
            existing: ring,
            fresh: PetCompletionDetector.diff(previous: [job("aa11bb22", "running")], current: [], suppressedIDs: [], now: tomorrow),
            previous: [], current: [], now: tomorrow)
        precondition(nextDay.filter(\.isScheduledJob).first?.runsToday == 1, "a new day starts the job's count again")
        let prefixTwins = PetCompletionDetector.canonicalized([
            PetCompletion(id: "claude:job:Meeting watcher", sessionId: "job:Meeting watcher", name: "Meeting watcher",
                          provider: "claude", workspace: "Scheduled job", finishedAt: now, seen: true, jobLabel: "Meeting watcher"),
            PetCompletion(id: "claude:job:Meeting watcher sync", sessionId: "job:Meeting watcher sync", name: "Meeting watcher sync",
                          provider: "claude", workspace: "Scheduled job", finishedAt: now, seen: true, jobLabel: "Meeting watcher sync"),
        ])
        precondition(prefixTwins.count == 2, "two jobs whose names share a prefix never merge into one row")
        let reopened = ClaudeSession.fromCompletion(collapsed[0])
        precondition(reopened?.isScheduledJob == true && reopened?.alive == false && reopened?.id == collapsed[0].id,
            "a finished job reopens as a job, not a live session, under the id the pet looks up")
        let encoded = try! JSONEncoder().encode([collapsed[0]])
        let decoded = try! JSONDecoder().decode([PetCompletion].self, from: encoded)
        precondition(decoded.first?.jobLabel == "Meeting watcher" && decoded.first?.runsToday == 2
            && decoded.first?.runsDay == collapsed[0].runsDay, "a job row survives relaunch")
        let legacy = try! JSONDecoder().decode([PetCompletion].self, from: Data(#"[{"id":"claude:x","sessionId":"x","finishedAt":0}]"#.utf8))
        precondition(legacy.first?.isScheduledJob == false && legacy.first?.runsToday == 0,
            "a row written before 0.5.229 still decodes as a session")

        var runs = ScheduledJobLedger.record(existing: [], previous: [running, plain], current: [], now: now)
        precondition(runs.count == 1 && runs[0].label == "Meeting watcher" && runs[0].script == "sync_meetings.py"
            && runs[0].duration == now.timeIntervalSince(running.createdDate!),
            "a finished job run is recorded with its start and finish; a finished session is not")
        runs = ScheduledJobLedger.record(existing: runs, previous: [running], current: [], now: later)
        precondition(runs.count == 1, "the same run is recorded once")
        precondition(ScheduledJobLedger.record(existing: [], previous: [running], current: [running], now: now).isEmpty,
            "a job still running has not finished")
        let yesterdayRun = ScheduledJobRun(id: "old", label: "Meeting watcher", script: "", startedAt: nil,
                                           finishedAt: now.addingTimeInterval(-30 * 3600))
        precondition(ScheduledJobLedger.prune([yesterdayRun] + runs, now: now).count == 1, "only today's runs are kept")
        let opened = ClaudeSession.fromJobRun(runs[0])
        precondition(opened?.isScheduledJob == true && opened?.alive == false && opened?.title == "Meeting watcher",
            "a finished run opens as its job")
        precondition(ScheduledJobRun.durationLabel(38) == "38s" && ScheduledJobRun.durationLabel(252) == "4m 12s"
            && ScheduledJobRun.durationLabel(3780) == "1h 3m", "durations read in seconds, minutes and hours")
        print("COS Control: scheduled job rows, one DONE row per job, and today's runs passed")
    }

    private static func checkPetCompletionDetector() {
        func sess(_ native: String, _ state: String, keepWarm: Bool = false) -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string(native),
                "name": .string(keepWarm ? "ready" : "task \(native)"),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string(state),
                "alive": .bool(true),
                "updatedAt": .string("2026-08-30T18:00:00Z"),
            ]))!
        }
        let now = Date()
        func diff(_ prev: [ClaudeSession], _ cur: [ClaudeSession],
                  suppressed: Set<String> = []) -> [PetCompletion] {
            PetCompletionDetector.diff(previous: prev, current: cur,
                                       suppressedIDs: suppressed, now: now)
        }

        // 1. two running -> one idle-alive: exactly one completion
        var out = diff([sess("a", "running"), sess("b", "running")],
                       [sess("a", "running"), sess("b", "recent")])
        precondition(out.count == 1 && out[0].id == "claude:b",
                     "one of two finishing must emit exactly that one")
        precondition(out[0].seen == false && out[0].sessionId == "b")

        // 2. four running -> one idle-alive: one completion
        out = diff((0..<4).map { sess("s\($0)", "running") },
                   [sess("s0", "running"), sess("s1", "running"),
                    sess("s2", "running"), sess("s3", "recent")])
        precondition(out.count == 1 && out[0].id == "claude:s3",
                     "D1: one of FOUR finishing is the fleet-boolean miss")

        // 3. four running -> all vanish: four completions
        out = diff((0..<4).map { sess("v\($0)", "running") }, [])
        precondition(out.count == 4, "vanished running rows all emit")

        // 4. running -> waiting: zero (a handoff, not a finish)
        out = diff([sess("w", "running")], [sess("w", "waiting")])
        precondition(out.isEmpty, "running->waiting must not emit")

        // 5. waiting vanishes: zero
        out = diff([sess("x", "waiting")], [])
        precondition(out.isEmpty, "a never-running prior must not emit")

        // 6. keep-warm suppressed
        out = diff([sess("k", "running")], [sess("k", "recent")], suppressed: ["claude:k"])
        precondition(out.isEmpty, "keep-warm reclassification is not a finish")

        // 7. hides()-suppressed disappearance is silent; the SAME id running
        //    again later (hides false, unsuppressed) then finishing emits.
        out = diff([sess("h", "running")], [], suppressed: ["claude:h"])
        precondition(out.isEmpty)
        out = diff([sess("h", "running")], [sess("h", "recent")])
        precondition(out.count == 1, "a re-run after a dismissal must emit")

        // 8. finish -> running again -> finish: one upserted row, seen false
        let first = diff([sess("u", "running")], [sess("u", "recent")])
        var ring = PetCompletionDetector.apply(
            existing: [], fresh: first,
            previous: [sess("u", "running")], current: [sess("u", "recent")], now: now)
        precondition(ring.count == 1)
        ring[0].seen = true
        // runs again -> chip drops while active
        ring = PetCompletionDetector.apply(
            existing: ring, fresh: [],
            previous: [sess("u", "recent")], current: [sess("u", "running")], now: now)
        precondition(ring.isEmpty, "a chip whose session is running again must drop")
        // finishes again -> fresh row, seen reset to false
        let second = diff([sess("u", "running")], [sess("u", "recent")])
        ring = PetCompletionDetector.apply(
            existing: [], fresh: second,
            previous: [sess("u", "running")], current: [sess("u", "recent")], now: now)
        precondition(ring.count == 1 && ring[0].seen == false,
                     "a re-finish is news again")

        // 8b. The upsert path itself: one poll captures run+finish, so the OLD
        //     seen chip is still in the ring when the fresh emit lands. The
        //     seen reset must happen through the upsert, not only via drop.
        var held = PetCompletionDetector.apply(
            existing: [], fresh: diff([sess("u", "running")], [sess("u", "recent")]),
            previous: [sess("u", "running")], current: [sess("u", "recent")], now: now)
        held[0].seen = true
        held = PetCompletionDetector.apply(
            existing: held,
            fresh: diff([sess("u", "running")], [sess("u", "recent")]),
            previous: [sess("u", "running")], current: [sess("u", "recent")], now: now)
        precondition(held.count == 1 && held[0].seen == false,
                     "an UPSERTED re-finish must reset seen — the drop path alone cannot")

        // 9. cap and age via apply
        let many = (0..<12).map { i in
            PetCompletion(id: "claude:m\(i)", sessionId: "m\(i)", name: "m\(i)",
                          provider: "claude", workspace: "", 
                          finishedAt: now.addingTimeInterval(Double(-i * 60)), seen: false)
        }
        ring = PetCompletionDetector.apply(existing: many, fresh: [], previous: [], current: [], now: now)
        precondition(ring.count == PetCompletionDetector.ringCap, "ring caps at \(PetCompletionDetector.ringCap)")
        let stale = [PetCompletion(id: "claude:old", sessionId: "old", name: "old",
                                   provider: "claude", workspace: "",
                                   finishedAt: now.addingTimeInterval(-5 * 3600), seen: false)]
        ring = PetCompletionDetector.apply(existing: stale, fresh: [], previous: [], current: [], now: now)
        precondition(ring.isEmpty, "a 5h-old chip ages out at 4h")

        // 10. One session, one chip: the live list carries the same session
        //     as a full UUID and an 8-char short id at once, and both emitted.
        let full = PetCompletion(id: "claude:9644b527-da59-46e8-8172-c49f4d236fc4",
                                 sessionId: "9644b527-da59-46e8-8172-c49f4d236fc4",
                                 name: "All right can you give me", provider: "claude",
                                 workspace: "MU-Chief-Staff", finishedAt: now, seen: true)
        let short = PetCompletion(id: "claude:9644b527", sessionId: "9644b527",
                                  name: "mu-chief-staff-13", provider: "claude",
                                  workspace: "", finishedAt: now.addingTimeInterval(10),
                                  seen: false)
        let other = PetCompletion(id: "claude:74a39ab4", sessionId: "74a39ab4",
                                  name: "mu-chief-staff-db", provider: "claude",
                                  workspace: "", finishedAt: now, seen: false)
        let merged = PetCompletionDetector.canonicalized([short, full, other])
        precondition(merged.count == 2, "full+short twins must collapse to one chip")
        let winner = merged.first { $0.sessionId.count > 8 }!
        precondition(winner.sessionId == full.sessionId,
                     "the FULL id must win — it is what the transcript lookup wants")
        precondition(winner.seen == false, "unseen wins a merge; news must not be hidden")
        precondition(abs(winner.finishedAt.timeIntervalSince(now) - 10) < 0.01,
                     "the newest finishedAt survives")
        precondition(merged.contains { $0.sessionId == "74a39ab4" },
                     "an unrelated short id must NOT be swallowed")
        // 10b. THROUGH apply(): a fresh short-id emit must merge into an
        //      existing full-id chip inside the pipeline itself, not only when
        //      canonicalized() is called directly.
        let viaApply = PetCompletionDetector.apply(
            existing: [full], fresh: [short], previous: [], current: [], now: now)
        precondition(viaApply.count == 1 && viaApply[0].sessionId == full.sessionId,
                     "apply() must canonicalize; a short-id twin emitted a second chip live")

        // A codex session sharing a prefix with a claude session stays separate.
        let cross = PetCompletionDetector.canonicalized([full,
            PetCompletion(id: "codex:9644b527", sessionId: "9644b527", name: "x",
                          provider: "codex", workspace: "", finishedAt: now, seen: false)])
        precondition(cross.count == 2, "provider is part of chip identity")

        // fromCompletion round-trips into a routable session
        let chip = PetCompletion(id: "claude:r", sessionId: "r", name: "R",
                                 provider: "claude", workspace: "W",
                                 finishedAt: now, seen: false)
        let revived = ClaudeSession.fromCompletion(chip)
        precondition(revived?.id == "claude:r" && revived?.isPetVisible == true,
                     "a chip must revive isPetVisible-shaped")

        print("COS Control: per-id completion detector emits once per finish")
    }

    /// Persistence: injected suite ONLY, live-fixture scrub, age-out, cap.
    private static func checkPetCompletionsPersist() {
        let suiteName = "com.gotcos.control.tests.pet-completions.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("suite")
        }
        defer { suite.removePersistentDomain(forName: suiteName) }
        let standardBefore = UserDefaults.standard.data(forKey: "cos.sessionPetCompletions")

        let now = Date()
        let rows = [
            PetCompletion(id: "claude:keep", sessionId: "keep", name: "K",
                          provider: "claude", workspace: "", finishedAt: now, seen: true),
            PetCompletion(id: "claude:a", sessionId: "a", name: "leaked fixture",
                          provider: "claude", workspace: "", finishedAt: now, seen: false),
            PetCompletion(id: "claude:old", sessionId: "old", name: "stale",
                          provider: "claude", workspace: "",
                          finishedAt: now.addingTimeInterval(-5 * 3600), seen: false),
        ]
        let data = try! JSONEncoder().encode(rows)
        // default Date strategy IS timeIntervalSinceReferenceDate — pin it,
        // because the live blob under this key stores exactly that number.
        let decoded = try! JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let raw = decoded.first { ($0["id"] as? String) == "claude:keep" }!["finishedAt"] as! Double
        precondition(abs(raw - now.timeIntervalSinceReferenceDate) < 1,
                     "Date must round-trip as timeIntervalSinceReferenceDate")
        suite.set(data, forKey: "cos.sessionPetCompletions")

        // partial blob (missing provider/workspace/seen) still decodes
        let partial = "[{\"id\":\"claude:p\",\"sessionId\":\"p\",\"finishedAt\":809798109.23}]"
        let partialRows = try! JSONDecoder().decode([PetCompletion].self, from: partial.data(using: .utf8)!)
        precondition(partialRows[0].provider == "" && partialRows[0].seen == false
                     && partialRows[0].name == "",
                     "custom decode must default missing fields")

        // load-order contract, replicated from loadPetCompletions
        var kept = (try! JSONDecoder().decode([PetCompletion].self,
                    from: suite.data(forKey: "cos.sessionPetCompletions")!))
            .filter { !$0.id.isEmpty && !$0.sessionId.isEmpty }
        kept.removeAll { $0.id == "claude:a" }
        kept.removeAll { now.timeIntervalSince($0.finishedAt) > PetCompletionDetector.maxAge }
        precondition(kept.count == 1 && kept[0].id == "claude:keep" && kept[0].seen == true,
                     "fixture scrubbed, stale aged out, seen survives")

        precondition(UserDefaults.standard.data(forKey: "cos.sessionPetCompletions") == standardBefore,
                     "tests must NEVER write UserDefaults.standard")
        print("COS Control: completion chips persist in an injected suite only")
    }

    /// Terminal-jump routing: the executable matrix that pins the tty
    /// falsification (Claude Desktop owned ttys006).
    private static func checkPetJumpRoute() {
        typealias R = PetJumpRoute
        precondition(R.route(entrypoint: "cli", hostBundleId: "com.googlecode.iterm2") == .terminal)
        precondition(R.route(entrypoint: "cli", hostBundleId: "com.apple.Terminal") == .terminal)
        precondition(R.route(entrypoint: " CLI ", hostBundleId: "com.googlecode.iterm2") == .terminal,
                     "entrypoint compares after trim + lowercase")
        precondition(R.route(entrypoint: "cli", hostBundleId: "com.todesktop.230313mzl4w4u92.helper") == .desktopSidebar)
        precondition(R.route(entrypoint: "cli", hostBundleId: nil) == .desktopSidebar, "tmux/no-app chain")
        precondition(R.route(entrypoint: "claude-desktop", hostBundleId: "com.googlecode.iterm2") == .desktopSidebar,
                     "a Desktop session in a tty-owning host must keep its sidebar jump")
        precondition(R.route(entrypoint: nil, hostBundleId: "com.googlecode.iterm2") == .desktopSidebar)
        precondition(R.route(entrypoint: "", hostBundleId: "com.googlecode.iterm2") == .desktopSidebar)
        precondition(R.route(entrypoint: "vscode", hostBundleId: "com.googlecode.iterm2") == .desktopSidebar,
                     "unknown future entrypoints fail closed to the sidebar")
        precondition(R.route(entrypoint: "cli", hostBundleId: "") == .desktopSidebar)

        // Negative membership for ALL THREE non-terminal tty owners the
        // 2026-08-30 census found. This is the falsification, pinned.
        for id in ["com.anthropic.claudefordesktop",
                   "com.todesktop.230313mzl4w4u92",
                   "com.openai.codex"] {
            precondition(!ClaudeSession.terminalHostBundleIds.contains(id),
                         "\(id) owns a tty on this machine and is NOT a terminal")
        }

        // procStart comparator: the 5h UTC regression arm is the trap.
        let utc = "Sun Aug 30 12:34:55 2026"       // what the JSON stores
        let epoch = 1788093295                      // == that instant
        precondition(R.procStartMatches(recorded: utc, kernelSeconds: epoch) == true)
        precondition(R.procStartMatches(recorded: utc, kernelSeconds: epoch + 1) == true, "±1s tolerance")
        precondition(R.procStartMatches(recorded: utc, kernelSeconds: epoch + 3) == false)
        precondition(R.procStartMatches(recorded: utc, kernelSeconds: epoch - 5 * 3600) == false,
                     "the local-time rendering of the same instant MUST fail — "
                     + "a naive comparison failed closed by exactly this offset")
        precondition(R.procStartMatches(recorded: "not a date", kernelSeconds: epoch) == nil,
                     "unparseable fails OPEN")
        precondition(R.procStartMatches(recorded: nil, kernelSeconds: epoch) == nil)
        precondition(R.procStartMatches(recorded: utc, kernelSeconds: nil) == nil)
        precondition(R.procStartMatches(recorded: "Sun Aug  3 07:34:55 2026",
                                        kernelSeconds: 1785742495) != nil,
                     "ctime double-space day padding must parse")
        print("COS Control: terminal routing is allowlist-gated and the UTC trap is pinned")
    }

    /// The ledger bar vocabulary (0.5.142). Every state Miles approved on the
    /// design canvas, asserted as EXACT strings so a mutation to caption
    /// ordering, the separator, or the NEW clause fails loudly.
    private static func checkPetLedger() {
        func live(_ id: String, _ state: String) -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string(id),
                "name": .string(id),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string(state),
                "alive": .bool(true),
            ]))!
        }
        func chip(_ id: String, seen: Bool) -> PetCompletion {
            PetCompletion(id: "claude:\(id)", sessionId: id, name: id, provider: "claude",
                          workspace: "w", finishedAt: Date(), seen: seen)
        }

        // Working day: green then gold, running leads the caption. The
        // idle-alive third session must not paint the bar.
        let working = PetLedger.resolve(
            sessions: [live("a", "running"), live("b", "running"), live("i", "recent")],
            completions: [chip("d1", seen: true), chip("d2", seen: false), chip("d3", seen: false)]
        )
        precondition(working.running == 2 && working.waiting == 0
                     && working.done == 3 && working.unseen == 2)
        precondition(working.caption == "2 RUNNING · 3 DONE")
        precondition(working.segments.map(\.kind) == [.running, .done],
                     "zero-count segments never render")
        precondition(!working.isQuiet)

        // Waiting takes the FRONT — bar order and caption order both.
        let waiting = PetLedger.resolve(
            sessions: [live("a", "waiting"), live("b", "running")],
            completions: [chip("d", seen: true)]
        )
        precondition(waiting.caption == "1 WAITING · 1 RUNNING · 1 DONE")
        precondition(waiting.segments.map(\.kind) == [.waiting, .running, .done])
        precondition(waiting.segments[0].count == 1)

        // All done: a gold day, fresh finishes called out as NEW.
        let allDone = PetLedger.resolve(
            sessions: [live("i", "recent")],
            completions: (0..<5).map { chip("d\($0)", seen: $0 >= 3) }
        )
        precondition(allDone.running == 0 && allDone.done == 5 && allDone.unseen == 3)
        precondition(allDone.caption == "5 DONE · 3 NEW")
        precondition(allDone.segments.map(\.kind) == [.done])

        // NEW is the all-done state's word, never a live-day ticker.
        let mixed = PetLedger.resolve(
            sessions: [live("a", "running")],
            completions: [chip("d", seen: false)]
        )
        precondition(mixed.caption == "1 RUNNING · 1 DONE")

        // Quiet pet: IDLE, no segments, nothing invented.
        let quiet = PetLedger.resolve(sessions: [live("i", "recent")], completions: [])
        precondition(quiet.isQuiet && quiet.caption == "IDLE" && quiet.segments.isEmpty)

        // 0.5.232: "error" is a FAILED turn (a rate limit, an overloaded engine) now
        // that the server reports one (glasses-server 6.48.0 StopFailure). It needs a
        // person the way a question does, so it rides the WAITING channel: the bar's
        // waiting count, the pet's WAITING ON YOU section, rank 1. The pose ladder still
        // answers `.error` for it first, so the two agree: an error is never running,
        // and it is counted where a person will look. (Until 0.5.231 the word was dormant
        // and counted nowhere.)
        let err = PetLedger.resolve(sessions: [live("e", "error")], completions: [])
        precondition(err.running == 0 && err.waiting == 1)
        precondition(ClaudeSession.petSections([live("e", "error")]).waiting.count == 1
                     && ClaudeSession.petSections([live("e", "error")]).idle.isEmpty,
                     "a failed session sits in WAITING ON YOU, never in the idle bucket")

        // Pose-aware panel viewport (0.5.145): stable envelope WIDTH so a poll
        // never re-centers the pet, CURRENT pose height so the ledger hugs the
        // figure. Height reserved for 3x idle above a 1x combat figure put the
        // bar ~700px over the character's head (Miles, 2026-08-30).
        let kit = PetSpriteKit()
        let scales: [PetSpritePose: CGFloat] = [.idle: 3]
        let envelope = kit.viewportSize(pixels: 100, scale: 1, poseScales: scales)
        let workingVp = kit.viewportSize(current: .working, pixels: 100, scale: 1, poseScales: scales)
        let idleVp = kit.viewportSize(current: .idle, pixels: 100, scale: 1, poseScales: scales)
        precondition(envelope.height == 300, "3x idle owns the envelope height")
        precondition(workingVp.width == envelope.width && idleVp.width == envelope.width,
                     "the panel width is the stable envelope; a pose change never re-centers")
        precondition(workingVp.height == 100,
                     "a 1x pose must not carry the 3x idle headroom above the figure")
        precondition(idleVp.height == 300, "the tallest pose still gets its full height")
        // Mission-row helpers (0.5.155, design B) — executable.
        let fleet = [live("r1", "running"), live("w1", "waiting"),
                     live("i1", "recent"), live("r2", "running")]
        let grouped = ClaudeSession.petSections(fleet)
        precondition(grouped.running.map(\.id) == ["claude:r1", "claude:r2"],
                     "running section keeps input order")
        precondition(grouped.waiting.map(\.id) == ["claude:w1"])
        precondition(grouped.idle.map(\.id) == ["claude:i1"],
                     "idle is everything neither running nor waiting")
        precondition(grouped.running.count + grouped.waiting.count + grouped.idle.count
                     == fleet.count, "sections partition — no row lost or doubled")

        func lineSession(_ state: String, summary: String = "", waitingFor: String = "") -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string("s"), "name": .string("s"),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string(state), "alive": .bool(true),
                "discussion_summary": .string(summary),
                "waitingFor": .string(waitingFor),
            ]))!
        }
        precondition(lineSession("running", summary: "indexing wk36 backlog").petLiveLine
                     == "indexing wk36 backlog", "a running row speaks its live summary")
        precondition(lineSession("running").petLiveLine == "working",
                     "an empty summary still says something honest")
        precondition(lineSession("waiting", waitingFor: "user").petLiveLine == "needs you",
                     "the raw 'user' token reads as prose")
        precondition(lineSession("waiting", waitingFor: "permission prompt").petLiveLine
                     == "permission prompt", "a named wait passes through")
        precondition(lineSession("waiting", summary: "old summary").petLiveLine == "needs you",
                     "waiting outranks a stale summary — the row must say it is blocked")

        let stamped = ClaudeSession(.object([
            "id": .string("t"), "name": .string("t"),
            "workspace": .string("w"), "state": .string("running"),
            "alive": .bool(true),
            "updatedAt": .string("2026-08-31T15:00:00Z"),
        ]))!
        let base = ISO8601DateFormatter().date(from: "2026-08-31T15:00:00Z")!
        precondition(stamped.compactAgeLabel(now: base.addingTimeInterval(4)) == "4s")
        precondition(stamped.compactAgeLabel(now: base.addingTimeInterval(12 * 60)) == "12m")
        precondition(stamped.compactAgeLabel(now: base.addingTimeInterval(3 * 3600)) == "3h")
        precondition(stamped.compactAgeLabel(now: base.addingTimeInterval(2 * 86400)) == "2d")

        // WAITING pill routing (0.5.158): jump only when there is nothing to
        // choose. Two waiting sessions and an arbitrary jump silently ignores
        // the other — the state where choosing matters most.
        precondition(ClaudeSession.petWaitingJumpTarget([]) == nil)
        precondition(ClaudeSession.petWaitingJumpTarget(
            [live("r", "running"), live("i", "recent")]) == nil,
            "no waiting session means no jump target")
        let onlyWaiting = ClaudeSession.petWaitingJumpTarget(
            [live("r", "running"), live("w", "waiting"), live("i", "recent")])
        precondition(onlyWaiting?.id == "claude:w",
                     "a single waiting session is jumped into directly")
        precondition(ClaudeSession.petWaitingJumpTarget(
            [live("w1", "waiting"), live("w2", "waiting")]) == nil,
            "two waiting sessions must open the list, never pick one arbitrarily")
        precondition(ClaudeSession.petWaitingJumpTarget(
            [live("w1", "waiting"), live("w2", "waiting"), live("w3", "waiting")]) == nil)

        print("COS Control: the ledger vocabulary matches the approved canvas")
    }

    /// The pet must come back to where it was parked. Measured on 2026-08-31:
    /// rebuilding each frame from the LAST CLAMPED origin walked a high-parked
    /// pet 450pt down the screen in a single open/close.
    private static func checkPetPanelAnchor() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let collapsed = CGSize(width: 260, height: 300)
        let expanded = CGSize(width: 260, height: 700)

        for anchorY in [CGFloat(28), 400, 650] {
            let anchor = CGPoint(x: 1200, y: anchorY)
            var rests: [CGFloat] = []
            for _ in 0..<3 {
                let open = PetPanelFrame.positioned(size: expanded, anchor: anchor, screens: [screen])
                precondition(open.maxY <= screen.maxY && open.minY >= screen.minY,
                             "an expanded pet must stay on screen (anchor y=\(anchorY))")
                rests.append(PetPanelFrame.positioned(size: collapsed, anchor: anchor,
                                                      screens: [screen]).origin.y)
            }
            // The invariant the user actually feels: the pet lands in the SAME
            // place after every close. No drift, cycle after cycle.
            precondition(Set(rests).count == 1,
                         "the pet must rest in one place across cycles (anchor y=\(anchorY))")
            // And where the parked frame genuinely fits, that place is the
            // anchor itself. A park the screen cannot hold is corrected once,
            // to the same corrected spot every time — never a little further.
            if anchorY + collapsed.height <= screen.maxY {
                precondition(rests[0] == anchorY,
                             "a pet parked where it fits must return exactly there (y=\(anchorY))")
            }
        }

        // The fixture must still exercise the bug: at a high park the naive
        // read-back path drifts, so positioned() is not merely an alias.
        // y=400: the closed panel fits there, the expanded one does not —
        // exactly the case Miles hit.
        let anchor = CGPoint(x: 1200, y: 400)
        var walked = CGRect(origin: anchor, size: collapsed)
        walked = PetPanelFrame.clamped(CGRect(origin: walked.origin, size: expanded), screens: [screen])
        walked = PetPanelFrame.clamped(CGRect(origin: walked.origin, size: collapsed), screens: [screen])
        precondition(walked.origin.y < anchor.y,
                     "the read-back path must still drift here or this fixture proves nothing")
        precondition(PetPanelFrame.positioned(size: collapsed, anchor: anchor, screens: [screen]).origin
                     == anchor, "positioned() must not inherit the drift")
        print("COS Control: a parked pet returns to its anchor after any open/close")
    }

    /// Search marking and filtering. Lives here rather than in the view
    /// precisely so it can be EXECUTED: while it sat in ActivityWindow, a
    /// mutation that disabled highlighting entirely passed every grep.
    private static func checkSearchMark() {
        let text = "The Thule Urban Glide is a thule stroller"
        let hits = SearchMark.ranges(in: text, query: "thule")
        precondition(hits.count == 2, "both mentions must be marked, got \(hits.count)")
        precondition(String(text[hits[0]]) == "Thule",
                     "the mark must cover the ORIGINAL casing, not the folded copy")
        precondition(String(text[hits[1]]) == "thule")
        precondition(SearchMark.ranges(in: text, query: "THULE").count == 2,
                     "marking is case-insensitive in both directions")
        precondition(SearchMark.ranges(in: text, query: "helicopter").isEmpty)
        // A one-character query would paint most of a paragraph.
        precondition(SearchMark.ranges(in: text, query: "t").isEmpty,
                     "a query under the minimum must mark nothing")
        precondition(SearchMark.ranges(in: text, query: "  ").isEmpty,
                     "whitespace is not a query")
        precondition(!SearchMark.ranges(in: text, query: "  thule  ").isEmpty,
                     "a padded query still marks; the box is not a trap")

        // Filtering: too-short means NO filter, never an empty list. An
        // inverted guard empties the view the moment you touch the box.
        precondition(SearchMark.matches(query: "t", in: ["anything"]),
                     "a query under the minimum must not filter the list away")
        precondition(SearchMark.matches(query: "", in: ["anything"]))
        precondition(SearchMark.matches(query: "stroller", in: ["the STROLLER tire", "other"]),
                     "a match on either field counts")
        precondition(!SearchMark.matches(query: "stroller", in: ["nothing here", "or here"]))
        print("COS Control: search marks the term and never empties a list by accident")
    }

    /// Platform marks. The load-bearing check is RESOLUTION: an SF Symbol
    /// name that does not exist on the shipped OS renders as nothing at all,
    /// so a typo would ship an invisible mark with a green suite.
    private static func checkPetProviderMarks() {
        typealias Mark = PetProvider.Mark
        for (provider, expected) in [("claude", Mark.asset("mark-claude")),
                                     ("codex", .asset("mark-codex")),
                                     ("cursor", .asset("mark-cursor")),
                                     ("local", .symbol("cpu")), ("ollama", .symbol("cpu")),
                                     ("", .asset("mark-claude")),
                                     ("  CURSOR  ", .asset("mark-cursor")),
                                     ("gemini", .asset("mark-claude"))] {
            precondition(PetProvider.mark(provider) == expected,
                         "\(provider) wears the wrong mark: \(PetProvider.mark(provider))")
        }
        let platforms = ["claude", "codex", "cursor", "local"]
        precondition(Set(platforms.map(PetProvider.mark)).count == platforms.count,
                     "two platforms wear the same mark; the point is telling them apart")

        // The load-bearing check. A bundled SVG that is missing, malformed or
        // empty renders as NOTHING, which no mapping assertion can see. Each
        // asset is loaded from the shipped Resources and rasterized, and the
        // ink is counted. Resolved from #filePath so the working directory
        // cannot make this vacuous.
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        for platform in platforms {
            switch PetProvider.mark(platform) {
            case .symbol(let name):
                precondition(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil,
                             "SF Symbol '\(name)' does not resolve; the row would be blank")
            case .asset(let name):
                let url = resources.appendingPathComponent("\(name).svg")
                precondition(FileManager.default.fileExists(atPath: url.path),
                             "\(name).svg is not in Resources; the row would render nothing")
                guard let image = NSImage(contentsOf: url) else {
                    preconditionFailure("\(name).svg does not load as an image")
                }
                precondition(image.size.width >= 8 && image.size.height >= 8,
                             "\(name).svg reports \(image.size) — an em-sized SVG lands at 1x1 "
                             + "and breaks layout; give it explicit pixel dimensions")
                let side = 32
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ) else { preconditionFailure("could not rasterize \(name)") }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
                NSGraphicsContext.restoreGraphicsState()
                var inked = 0
                for x in 0..<side {
                    for y in 0..<side where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
                        inked += 1
                    }
                }
                let coverage = Double(inked) / Double(side * side)
                precondition(coverage > 0.08,
                             "\(name).svg draws almost nothing (\(Int(coverage * 100))% ink) — "
                             + "the row would show an invisible mark")
                precondition(coverage < 0.95,
                             "\(name).svg draws a solid block (\(Int(coverage * 100))% ink) — "
                             + "a logo that fills its box is a fill, not a mark")
            }
        }
        print("COS Control: every platform mark is a real logo that actually draws")
    }

    /// The LIVE line ticker: computed from the monospaced advance, so the
    /// decision to move at all is deterministic.
    private static func checkPetTicker() {
        let fs: CGFloat = 8
        // Ground the ratio in the SHIPPED face. The old assertion multiplied
        // by the constant under test, so 0.75, 0.9 and 1.2 all passed it
        // (QA mutation, 2026-08-31) — the one claim that matters had no
        // coverage. Resolved from #filePath so CWD cannot make it vacuous.
        let fontURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts/JetBrainsMono.ttf")
        CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
        guard let mono = NSFont(name: "JetBrains Mono", size: 100) else {
            preconditionFailure("the shipped mono face must load: \(fontURL.path)")
        }
        let tenEms = NSAttributedString(string: "MMMMMMMMMM", attributes: [.font: mono])
            .size().width
        precondition(abs(tenEms / 1000 - PetTicker.advanceRatio) < 0.01,
                     "advanceRatio \(PetTicker.advanceRatio) does not match the shipped "
                     + "JetBrains Mono advance (\(tenEms / 1000))")

        // ASCII is exact against that ratio; everything else must be measured.
        precondition(PetTicker.width("abcd", fontSize: fs) == 4 * fs * PetTicker.advanceRatio)
        let cjk = "建立索引中"
        let naive = CGFloat(cjk.count) * fs * PetTicker.advanceRatio
        precondition(PetTicker.width(cjk, fontSize: fs) > naive,
                     "CJK falls back to a full-width face; the 0.6em estimate under-reports it")
        precondition(PetTicker.scrolls(cjk, fontSize: fs, container: naive + 4),
                     "a CJK summary that overflows its window must scroll — the count "
                     + "estimate called it a fit and the window clipped it silently")
        precondition(!PetTicker.scrolls("working", fontSize: fs, container: 120),
                     "text that fits must never move — a ticker that moves for nothing is noise")
        precondition(PetTicker.scrolls("indexing wk36 meeting backlog into the graph",
                                       fontSize: fs, container: 120),
                     "an overflowing summary must scroll")
        precondition(!PetTicker.scrolls("anything", fontSize: fs, container: 0),
                     "a zero-width container never scrolls")

        // One reading speed at every length: longer text takes longer, it
        // does not scroll faster.
        let short = String(repeating: "x", count: 50)
        let long = String(repeating: "x", count: 100)
        let dShort = PetTicker.loopDuration(short, fontSize: fs)
        let dLong = PetTicker.loopDuration(long, fontSize: fs)
        precondition(dLong > dShort, "a longer summary must take longer")
        let speedShort = (PetTicker.width(short, fontSize: fs) + PetTicker.gap) / CGFloat(dShort)
        let speedLong = (PetTicker.width(long, fontSize: fs) + PetTicker.gap) / CGFloat(dLong)
        precondition(abs(speedShort - speedLong) < 0.01,
                     "the ticker must travel at ONE speed regardless of length")
        precondition(PetTicker.loopDuration("", fontSize: fs) >= 1,
                     "duration never collapses to zero")
        // The window has to hold a readable phrase. At PetSize medium the row
        // measures 209pt (card padding 20, scroll inset 10, row leading 11,
        // dot 5, gap 5 off a 260pt panel), which is 38 ASCII characters at
        // 9pt — where the old in-column window held 17 and could not show one
        // whole word.
        let window: CGFloat = 209
        precondition(Int(window / (9 * PetTicker.advanceRatio)) >= 30,
                     "the ticker window must hold a phrase, not a fragment")
        print("COS Control: the live-line ticker moves only on overflow, at one speed")
    }

    /// Direction D (0.5.171). The row now says what a session DID, and the
    /// outcome is measured in the face it is DRAWN in.
    private static func checkPetRowOutcome() {
        // petLiveLine answers "what is it doing" and falls back to "working",
        // which is a lie once nothing is running. petOutcomeLine is the
        // finished-row voice, and it must never print an empty line.
        func sess(_ summary: String) -> ClaudeSession {
            ClaudeSession(.object([
                "id": .string("a"),
                "name": .string("task a"),
                "workspace": .string("MU-Chief-Staff"),
                "state": .string("running"),
                "alive": .bool(true),
                "discussion_summary": .string(summary),
                "updatedAt": .string("2026-08-30T18:00:00Z"),
            ]))!
        }
        let running = sess("Rebuilt the matrix")
        precondition(running.petOutcomeLine == "Rebuilt the matrix")
        let blank = sess("   ")
        precondition(blank.petOutcomeLine == "Finished",
                     "an empty summary must fall back to the old literal, never to \"working\"")
        precondition(blank.petLiveLine == "working",
                     "petLiveLine keeps its own fallback; the two are different questions")
        precondition(blank.petIdleLine == "idle",
                     "an idle pet row with no summary says idle, never working")
        precondition(running.petIdleLine == "Rebuilt the matrix",
                     "an idle pet row keeps its summary")

        // The outcome is captured at the moment the session stops, from the
        // value already in scope there. Without this every finished row prints
        // the same three tokens no matter how wide it gets.
        let done = PetCompletionDetector.diff(
            previous: [running], current: [], suppressedIDs: [], now: Date()
        )
        precondition(done.count == 1)
        precondition(done[0].summary == "Rebuilt the matrix",
                     "the finish must carry the outcome, not discover it later")

        // A row written before 0.5.171 has no summary key at all. It must still
        // decode, and it must render the old literal rather than an empty line.
        let legacy = """
        {"id":"claude:a","sessionId":"a","name":"n","provider":"claude",
         "workspace":"w","finishedAt":0,"seen":false}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let row = try? decoder.decode(PetCompletion.self, from: Data(legacy.utf8))
        precondition(row != nil, "a pre-0.5.171 completion must still decode")
        precondition(row?.summary == "", "a missing summary decodes empty, not nil")

        // Round trip: a summary that is written must come back.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let blob = try! encoder.encode(done[0])
        let back = try! decoder.decode(PetCompletion.self, from: blob)
        precondition(back.summary == "Rebuilt the matrix",
                     "the outcome must survive the restart that persists these rows")

        // Age, from a finish timestamp rather than an update one.
        let base = Date(timeIntervalSince1970: 1_000_000)
        precondition(PetCompletion.compactAge(base, now: base.addingTimeInterval(4)) == "4s")
        precondition(PetCompletion.compactAge(base, now: base.addingTimeInterval(720)) == "12m")
        precondition(PetCompletion.compactAge(base, now: base.addingTimeInterval(7_200)) == "2h")
        precondition(PetCompletion.compactAge(base, now: base.addingTimeInterval(172_800)) == "2d")
        precondition(PetCompletion.compactAge(base, now: base.addingTimeInterval(-50)) == "0s",
                     "a clock that moved backwards must not print a negative age")

        // The 0.6em fast path is a fact about JetBrains Mono ONLY. Asked about
        // a proportional face it would answer "it fits" for text that
        // overflows, and the window clips it with neither motion nor ellipsis.
        let line = "Published 6.41.0 and pushed the appcast to gotcos"
        let mono = PetTicker.width(line, fontSize: 12, face: .mono)
        let body = PetTicker.width(line, fontSize: 12, face: .body)
        precondition(mono == CGFloat(line.count) * 12 * PetTicker.advanceRatio,
                     "the mono fast path must stay exact")
        precondition(body != mono,
                     "the body face must be MEASURED, not assumed to be 0.6em")
        precondition(body > 0)
        // Same text, same window: the two faces must be able to disagree about
        // whether it scrolls, which is the whole reason face is a parameter.
        precondition(PetTicker.scrolls(line, fontSize: 12, container: body - 1, face: .body),
                     "text wider than its window must scroll")
        precondition(!PetTicker.scrolls(line, fontSize: 12, container: body + 1, face: .body),
                     "text that fits must stay still")
        precondition(PetTicker.loopDuration(line, fontSize: 12, face: .body)
                     >= Double((body + PetTicker.gap) / PetTicker.speed) - 0.001,
                     "the loop must travel the BODY width, not the mono estimate")

        print("COS Control: finished rows carry their outcome, measured in their own face")
    }


    /// Recent learning and Knowledge (0.5.190): every count decodes as an
    /// optional, the two Sync-card sentences exist verbatim, and the chip
    /// number is nil whenever its source is.
    private static func checkLearningModels() {
        // learningState present, learningToReview absent: no number, not zero.
        let partial = ServerStatus(["learningState": .string("ready"), "graphIndexState": .string("fresh")])
        precondition(partial.learningState == "ready" && partial.learningToReview == nil,
                     "a present state with an absent count must decode the count as nil")
        precondition(partial.graphEntities == nil && partial.graphQueuePending == nil, "absent graph counts are nil")
        let full = ServerStatus(["learningToReview": .number(121), "graphEntities": .number(40359), "graphIsOwner": .bool(true)])
        precondition(full.learningToReview == 121 && full.graphEntities == 40359 && full.graphIsOwner == true)
        precondition(ServerStatus([:]).learningState == nil && ServerStatus([:]).graphLockState == nil)

        let event = LearningEvent(.object([
            "event_id": .string("evt_0123456789abcdef"), "lesson_id": .string("siq_6bef5169aea2"), "event_type": .string("proposed"),
            "ts": .string("2026-08-17T05:00:00.000000+00:00"), "store": .string("self_improvement_queue"),
            "title": .string("daily-reflect: Repair the sync path"), "scope": .string("task"), "category": .string("daily-reflect"),
            "engine": .string("task"), "target": .object(["kind": .string("task-proposal"), "id": .string("siq_6bef5169aea2")]),
            "applies_to": .array([]), "source_refs": .array([.object(["kind": .string("self_improvement_queue"), "id": .string("line:7"), "excerpt": .string("Repair")])]),
            "provenance": .string("complete"), "ordinal": .number(1),
            "detail": .object(["task": .string("daily-reflect"), "future": .bool(false), "logged_times": .number(2), "bodies": .array([.string("b1")])]),
        ]))
        precondition(event?.id == "evt_0123456789abcdef" && event?.isTaskProposal == true && event?.needsReview == true)
        precondition(event?.kindLabel == "Task proposal" && event?.rowSubtitle == "task · 2026-08-17 05:00", "row subtitle is scope · engine · time, engine folded when equal")
        precondition(event?.sourceRefs.first?.excerpt == "Repair" && event?.detail?.loggedTimes == 2 && event?.detail?.bodies == ["b1"])
        precondition(LearningEvent(.object(["event_id": .string("")])) == nil && LearningEvent(.string("x")) == nil, "an event needs an id")
        let pattern = LearningEvent(.object(["event_id": .string("evt_fedcba9876543210"), "event_type": .string("promotable"), "scope": .string("claude-code"), "engine": .string("claude-code"), "ts": .string("2026-09-01T00:00:00+00:00")]))
        precondition(pattern?.isPattern == true && pattern?.needsReview == true && pattern?.kindLabel == "Promotable pattern")
        let plain = LearningEvent(.object(["event_id": .string("evt_fedcba9876543211"), "event_type": .string("captured"), "scope": .string("unknown"), "engine": .string("g2")]))
        precondition(plain?.needsReview == false && plain?.rowSubtitle == "unknown · g2", "a captured event is not To review")

        let coverage = LearningCoverage.list(.object(["bot_memory": .object(["state": .string("unavailable")]), "self_improvement_queue": .object(["state": .string("ok"), "count": .number(120)])]))
        precondition(coverage.map(\.store) == ["bot_memory", "self_improvement_queue"] && coverage[0].count == nil && coverage[1].count == 120)

        let graph = GraphStatus([
            "entities": .number(40359), "relationships": .number(88369), "index_state": .string("stale"),
            "source": .object(["owner_host": .string("m3"), "is_owner": .bool(true), "owner_state": .string("owner")]),
            "queue": .object(["pending": .number(56), "oldest_pending_at": .string("2026-08-31T16:58:00+00:00"), "missing_sources": .number(6)]),
            "budget": .object(["used": .number(0), "cap": .number(1500)]),
            "lock": .object(["state": .string("exclusive"), "owner_pid": .number(4242)]),
            "processor": .object(["state": .string("installed-idle")]),
            "build": .object(["state": .string("done"), "wall_s": .number(4.4)]),
        ])
        precondition(graph.entities == 40359 && graph.queuePending == 56 && graph.missingSources == 6 && graph.conflictCopies == nil)
        precondition(graph.lock.state == "exclusive" && graph.lock.ownerPID == 4242 && graph.build?.wallSeconds == 4.4)
        precondition(graph.invitesIndexBuild && graph.processorLine == "Processor installed, no run recorded yet")
        let bare = GraphStatus([:])
        precondition(bare.indexState == "missing" && bare.lock.state == "unknown" && bare.queuePending == nil && bare.entities == nil)
        precondition(bare.processorLine == "No processor configured on this Mac" && bare.invitesIndexBuild)
        precondition(GraphStatus(["index_state": .string("fresh")]).invitesIndexBuild == false)

        let entity = GraphEntity(.object([
            "id": .string("Miles Ukaoma"), "type": .string("person"), "degree": .number(5251), "description": .string("d"),
            "descriptions": .array([.string("a"), .string("b"), .string("c"), .string("d"), .string("e"), .string("f"), .string("g")]),
            "edges": .array([
                .object(["source": .string("Miles Ukaoma"), "target": .string("Ryan Hopkins"), "weight": .number(228), "description": .string("e1")]),
                .object(["source": .string("COS"), "target": .string("Miles Ukaoma"), "weight": .number(900), "description": .string("e2")]),
            ]),
            "neighbors": .array([.object(["id": .string("Ryan Hopkins"), "type": .string("person"), "degree": .number(300)])]),
            "total_relationships": .number(5251), "source_status": .string("partial"), "source_count": .number(200), "source_resolved": .number(80),
        ]))
        precondition(entity?.descriptions.count == 6, "descriptions cap at six")
        precondition(entity?.edges.first?.other(than: "Miles Ukaoma") == "COS", "edges rank by weight, heaviest first")
        precondition(entity?.neighbors.first?.id == "Ryan Hopkins" && entity?.sourceLine?.contains("80 of 200") == true)
        precondition(GraphEntity.placeholder("COS").id == "COS" && GraphEntity(.object(["type": .string("person")])) == nil)
        precondition(GraphPassage(.object(["chunk_id": .string("c1"), "excerpt": .string("x"), "source": .object(["status": .string("resolved"), "title": .string("t")])]))?.sourceTitle == "t")

        let signals = ActivitySignals([
            "memories": .object(["needsYou": .null, "newest": .string("2026-09-06"), "source": .string("context-status")]),
            "speakers": .object(["needsYou": .number(7), "source": .string("voice-ext-audio")]),
            "tasks": .object(["needsYou": .number(0), "inboxIDs": .array([.string("t1"), .string("t2")]), "source": .string("tasks")]),
            "meetings": .object(["needsYou": .number(0), "source": .string("meeting-orphans")]),
            "legend": .string("Number = needs you · Dot = new since you last opened it"),
        ])
        precondition(signals.number(for: "memories") == nil, "an absent count is no number, never zero")
        precondition(signals.number(for: "speakers") == 7 && signals.number(for: "meetings") == nil, "zero is no number")
        precondition(signals.number(for: "tasks", unseenInbox: 2) == 2 && signals.number(for: "tasks") == nil, "tasks add the unseen inbox")
        precondition(signals.number(for: "threads") == nil, "a section with no source shows no mark")
        precondition(signals.mark("memories")?.newest == "2026-09-06" && signals.legend.hasPrefix("Number"))
        precondition(ActivitySignals.hasNewer(newest: "2026-09-06", cursor: nil) && ActivitySignals.hasNewer(newest: "2026-09-06", cursor: "2026-09-05"))
        precondition(!ActivitySignals.hasNewer(newest: "2026-09-06", cursor: "2026-09-06") && !ActivitySignals.hasNewer(newest: nil, cursor: nil))

        // QA 2026-09-06 folds, each from a wire shape the server actually sends.
        let checked = LearningEvent(.object([
            "event_id": .string("evt_00000000000000aa"), "event_type": .string("checked"), "ts": .string("2026-09-01T00:00:00+00:00"),
            "outcome": .object(["name": .string("daily_plus_current_workweek grade A-"), "result": .string("inconclusive"), "evaluator": .string("daily-reflect"), "ts": .string("2026-09-01T00:00:00+00:00")]),
        ]))
        precondition(checked?.outcome == "inconclusive" && checked?.outcomeName?.hasPrefix("daily_plus") == true,
                     "the Checks row reads outcome.result and outcome.name, the keys the wire carries")
        let epochEntity = GraphEntity(.object(["id": .string("COS"), "type": .string("artifact"), "created_at": .number(1_788_000_000)]))
        precondition(epochEntity?.createdAt == "2026-08-29 10:40", "created_at arrives as epoch seconds and renders as a date")
        precondition(GraphEntity(.object(["id": .string("COS"), "created_at": .string("2026-09-06T22:45:20+00:00")]))?.createdAt == "2026-09-06 22:45")
        precondition(GraphEntity.placeholder("").id == "(unnamed)", "an empty placeholder id must never trap")
        precondition(GraphRelationship(.object(["source": .string("COS"), "target": .string(""), "weight": .number(1)])) == nil,
                     "an edge with an empty endpoint is refused, so other(than:) can never hand back an empty id")
        precondition(GraphStatus(["processor": .object(["state": .string("active")])]).processorLine == "Processor active")
        precondition(GraphStatus(["processor": .object(["state": .string("contended")])]).processorLine.contains("lock"))
        precondition(GraphStatus(["processor": .object(["state": .string("stalled")])]).processorLine.contains("never finished"))
        precondition(ActivitySignals.validCursor("2026-09-06T20:00:00Z") == "2026-09-06T20:00:00Z")
        precondition(ActivitySignals.validCursor("1757200000") == nil && ActivitySignals.validCursor("") == nil && ActivitySignals.validCursor(nil) == nil,
                     "an epoch or empty cursor reads as never opened")
        precondition(ActivitySignals.validCursor("2999-01-01") == nil, "a future cursor reads as never opened")
        precondition(JSONValue.number(1e30).int == nil && JSONValue.number(4.4).int == 4 && JSONValue.number(-2.7).int == -2,
                     "an absurd count is nil, never a trap; fractions truncate toward zero")
        print("COS Control: learning and knowledge models decode the wire shapes (outcome.result, epoch created_at, safe placeholder, processor states, cursor validity)")
    }

    /// The Activity hotkey (0.5.190): a pure combo with Carbon flags, a menu-style
    /// display, a modifier requirement, and a defaults round trip.
    private static func checkHotKeyCombo() {
        precondition(HotKeyCombo.defaultCombo.display == "⌃⌥⌘A", "default is Control-Option-Command-A")
        precondition(HotKeyCombo(keyCode: 0, modifiers: 0) == nil && HotKeyCombo(keyCode: 0, modifiers: HotKeyCombo.shift) == nil,
                     "a combo without Command, Control or Option would capture plain typing")
        precondition(HotKeyCombo(keyCode: 49, modifiers: HotKeyCombo.command | HotKeyCombo.shift)?.display == "⇧⌘Space")
        precondition(HotKeyCombo.keyName(96) == "F5" && HotKeyCombo.keyName(200) == "Key 200")
        precondition(HotKeyCombo.carbonModifiers(from: [.command, .option]) == HotKeyCombo.command | HotKeyCombo.option)
        precondition(HotKeyCombo.carbonModifiers(from: [.capsLock, .function]) == 0, "caps lock and fn are not shortcut modifiers")
        let suite = "cos-control-hotkey-contract-\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        precondition(HotKeyCombo.load(from: defaults) == HotKeyCombo.defaultCombo, "nothing set means the default")
        let custom = HotKeyCombo(keyCode: 96, modifiers: HotKeyCombo.control | HotKeyCombo.command)!
        HotKeyCombo.save(custom, to: defaults)
        precondition(HotKeyCombo.load(from: defaults) == custom, "a set combo round-trips")
        HotKeyCombo.save(nil, to: defaults)
        precondition(HotKeyCombo.load(from: defaults) == nil, "off stays off across launches")
        defaults.removePersistentDomain(forName: suite)
        print("COS Control: Activity hotkey combo (display, modifier rule, defaults round trip) passed")
    }

    /// A thread's detail body carries every section the server sends.
    ///
    /// Regression: through 0.5.230 the body was `manual_updates` alone, so Project
    /// Mainstreet (42 sources, 17 milestones, 6 meetings) opened and copied as one note.
    private static func checkThreadBody() {
        let raw: [String: JSONValue] = [
            "id": .string("mth_20260209_120517"),
            "name": .string("Project Mainstreet"),
            "meeting_count": .number(6),
            "topics": .array([.string("project mainstreet"), .string("recapitalization"), .string("deal team"), .string("data room")]),
            "target_date": .string("2026-05-31"),
            "first_seen": .string("2026-02-09"),
            "last_seen": .string("2026-09-01"),
            "manual_updates": .array([.object([
                "content": .string("Quilt recapitalization deal team."), "timestamp": .string(""), "source": .string("initial note"),
            ])]),
            "stakeholders": .array([.string("Andrew Stern"), .string("Jeremy Sokolic")]),
            "meetings": .array([
                .object(["name": .string("Payment Strategies and Marketing Updates Meeting"), "date": .string("2026-05-12")]),
                .object(["name": .string("0e7f16b4f4fa"), "date": .string("")]),
            ]),
            "milestones": .array([.string("Data room opened (2026-03-01)")]),
            "sources": .array([
                .string("WB agenda shared (William Blair preliminary agenda)"),
                .string("Andrew adds Miles to insider group (Slack DM)"),
            ]),
        ]
        let record = ContextRecord.thread(raw)
        let body = record.body
        for needle in [
            "Quilt recapitalization deal team.",
            "Target: 2026-05-31",
            "Seen: 2026-02-09 to 2026-09-01",
            "Topics: project mainstreet, recapitalization, deal team, data room",
            "Stakeholders (2)\n- Andrew Stern\n- Jeremy Sokolic",
            "Meetings (2 of 6)\n- 2026-05-12 Payment Strategies and Marketing Updates Meeting\n- 0e7f16b4f4fa",
            "Milestones (1)\n- Data room opened (2026-03-01)",
            "Sources (2)\n- WB agenda shared (William Blair preliminary agenda)\n- Andrew adds Miles to insider group (Slack DM)",
        ] {
            precondition(body.contains(needle), "thread body is missing: \(needle)")
        }
        // Same order as the lens: note, facts, stakeholders, meetings, milestones, sources.
        let order = ["Quilt recapitalization", "Target:", "Stakeholders (", "Meetings (", "Milestones (", "Sources ("]
            .map { body.range(of: $0)!.lowerBound }
        precondition(order == order.sorted(), "thread body sections are out of order")
        // The subtitle keeps three topics; the body carries all of them.
        precondition(record.subtitle == "6 meetings · project mainstreet, recapitalization, deal team",
                     "thread subtitle changed: \(record.subtitle)")
        // Nothing stored stays empty, so the pane still says "(no stored body)".
        precondition(ContextRecord.thread(["id": .string("t1"), "name": .string("Empty")]).body.isEmpty,
                     "thread body must be empty when the thread stores nothing")
        print("COS Control: thread detail body (every section, counts, order, empty) passed")
    }

    /// 0.5.259: Speakers' Open meeting finds the review's row, reads it by its day, and says "isn't there" only when every
    /// day it could be on answered in full (QA G-W1, U-N2).
    static func checkSpeakersMeetingLink() {
        func row(_ record: String, session: String, month: String = "2026-10") -> LibraryMeeting {
            LibraryMeeting(.object(["recordId": .string(record), "sessionId": .string(session), "month": .string(month),
                                    "filename": .string("x.md"), "domain": .string("quilt")]))!
        }
        let capture = row("ops:quilt:2026-10:capture.md", session: "meeting_1")
        let merged = row("blended:abc", session: "")
        let other = row("ops:quilt:2026-10:other.md", session: "meeting_2")
        let rows = [other, capture, merged]
        precondition(SpeakersMeetingLink.row(in: rows, recordIds: ["blended:abc", "ops:quilt:2026-10:capture.md"], sessionId: "meeting_1")?.recordId == "blended:abc",
                     "speakers open meeting: the merged record is the row Meetings lists")
        precondition(SpeakersMeetingLink.row(in: rows, recordIds: ["", "ops:quilt:2026-10:capture.md"], sessionId: "meeting_2")?.recordId == "ops:quilt:2026-10:capture.md",
                     "speakers open meeting: the capture's record wins over a session match")
        precondition(SpeakersMeetingLink.row(in: rows, recordIds: ["", "standalone:meeting_2"], sessionId: "meeting_2")?.recordId == "ops:quilt:2026-10:other.md",
                     "speakers open meeting: a row carrying the session is the fallback")
        precondition(SpeakersMeetingLink.row(in: rows, recordIds: ["", "ops:quilt:2026-09:old.md"], sessionId: "") == nil,
                     "speakers open meeting: an empty session matches no row")
        // The day a record's file names: ops, direct and a filed standalone record; never a merge, an import or a session id.
        precondition(SpeakersMeetingLink.fileDay(ofRecordID: "ops:quilt:2026-09:2026-09-03_G2 Recording, 07:00.md") == "2026-09-03",
                     "speakers day lookup: an ops record names its day, even with colons in the file name")
        precondition(SpeakersMeetingLink.fileDay(ofRecordID: "direct:2026-09:2026-09-04_Weekly.md") == "2026-09-04",
                     "speakers day lookup: a direct record names its day")
        precondition(SpeakersMeetingLink.fileDay(ofRecordID: "standalone:quilt:2026-09:2026-09-05_Capture.md") == "2026-09-05",
                     "speakers day lookup: a filed standalone record names its day")
        for id in ["standalone:meeting_1788436840031_oyppcf", "blended:abc", "imported:fireflies:0123456789abcdef", "ops:quilt:2026-09:Weekly_sync.md",
                   "ops:quilt:2026-09:2026-10-01_wrong_month.md", "ops:quilt:2026-13:2026-13-01_x.md", "direct:2026-09:", ""] {
            precondition(SpeakersMeetingLink.fileDay(ofRecordID: id) == nil, "speakers day lookup: \(id) names no day")
        }
        var chicago = Calendar(identifier: .gregorian); chicago.timeZone = TimeZone(identifier: "America/Chicago")!
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        precondition(SpeakersMeetingLink.sessionDay("meeting_1788483600000_ab12cd", calendar: chicago) == "2026-09-03"
                     && SpeakersMeetingLink.sessionDay("meeting_1788483600000", calendar: utc) == "2026-09-04",
                     "speakers day lookup: a session id's start is read as a local day")
        for id in ["meeting_17884836000_x", "meeting_178848360000x_y", "session_1788483600000", "meeting_", ""] {
            precondition(SpeakersMeetingLink.sessionDay(id, calendar: chicago) == nil, "speakers day lookup: \(id) carries no start")
        }
        // Order and fallbacks (U-N2): the file's day, then the review's own dates, then the session's start; no repeats.
        // A session id with no start in it, so only the review's own date can name the day.
        precondition(SpeakersMeetingLink.days(recordIds: ["", "standalone:capture_abc123"], reviewDates: [nil, "2026-09-03"],
                                              sessionId: "capture_abc123", calendar: chicago) == ["2026-09-03"],
                     "speakers day lookup: a standalone review falls back to its own date")
        precondition(SpeakersMeetingLink.days(recordIds: ["", "ops:quilt:2026-09:2026-09-03_x.md"], reviewDates: ["2026-09-03", "2026-09-02"],
                                              sessionId: "meeting_1788483600000_a", calendar: chicago) == ["2026-09-03", "2026-09-02"],
                     "speakers day lookup: the file's day first, then the review's dates, without repeats")
        precondition(SpeakersMeetingLink.days(recordIds: ["blended:abc", "direct:2026-09:nameless.md"], reviewDates: [nil, "not a day"],
                                              sessionId: "meeting_1788483600000_a", calendar: chicago) == ["2026-09-03"],
                     "speakers day lookup: with no other date, the session's start")
        // The miss line (G-W1): absence only when every day answered in full; anything else is a failure to load.
        precondition(SpeakersMeetingLink.missNote([.answered(rows: 9)]) == "This meeting isn't in the meetings list."
                     && SpeakersMeetingLink.missNote([.answered(rows: 0), .answered(rows: 25)]) == "This meeting isn't in the meetings list.",
                     "speakers miss note: absence is said when every day answered and none held it")
        precondition(SpeakersMeetingLink.missNote([.answered(rows: 9), .failed("Request failed (502)")]) == "Couldn't load this meeting: Request failed (502).",
                     "speakers miss note: a failed day read is a failure to load, with its reason")
        precondition(SpeakersMeetingLink.missNote([.failed("The helper timed out.")]) == "Couldn't load this meeting: The helper timed out."
                     && SpeakersMeetingLink.missNote([.failed("  ")]) == "Couldn't load this meeting.",
                     "speakers miss note: the reason is said once, and left out when there is none")
        precondition(SpeakersMeetingLink.missNote([.answered(rows: SpeakersMeetingLink.dayLimit)]).hasPrefix("Couldn't load this meeting"),
                     "speakers miss note: a day read that filled its cap proves nothing")
        precondition(SpeakersMeetingLink.missNote([]) == "Couldn't load this meeting: its date isn't known.",
                     "speakers miss note: with no day to read, nothing is claimed")
    }

    /// 0.5.340 (server 6.90.0): a saved Mac recording's `Voice N` turns. Unnamed, told apart, never a profile, and the
    /// Ext remainder beside them never counts as one more voice to name. Fictional names only.
    private static func checkMacVoiceLabels() {
        for label in ["Voice 1", "Voice 2", "Voice 10", "Voice 99"] { precondition(MacVoiceLabel.isVoice(label), "\(label) is a Mac voice label") }
        for label in ["Voice 0", "Voice 01", "Voice 100", "voice 1", "Voice  1", "Voice 1 ", "Voiceover 1", "Voice", "Dana Reyes", "Ext", ""] {
            precondition(!MacVoiceLabel.isVoice(label), "\(label) is not a Mac voice label")
        }
        let transcript = "[Voice 2]: First.\n[Ext]: Hm.\n[Voice 1]: Second.\n[Voice 2]: Third.\nVoice 3: not a turn\n[Voice 4] no colon\n[Dana Reyes]: Named."
        precondition(MacVoiceLabel.voices(inTranscript: transcript) == ["Voice 2", "Voice 1"], "Rename voice lists each turn label once, in first-turn order")
        precondition(MacVoiceLabel.voices(inTranscript: "[Ext]: only\n[Unknown]: x") == [], "an all-Ext Mac meeting offers no Rename voice")

        // Counting: each Voice is one voice to name; Ext beside them is never one more; without Voices, as before.
        precondition(MacVoiceLabel.unnamedCount(["Voice 1", "Voice 2", "Ext"]) == 2, "Voice N must never inflate voices to name for Ext")
        precondition(MacVoiceLabel.unnamedCount(["Voice 1", "Ext", "Unknown"]) == 1)
        precondition(MacVoiceLabel.unnamedCount(["Ext"]) == 1 && MacVoiceLabel.unnamedCount(["Ext", "Unidentified 2"]) == 2 && MacVoiceLabel.unnamedCount([]) == 0,
                     "a meeting with no Voice label counts its placeholders exactly as before")

        // The row: shown as itself while unnamed, nameable, an assignment, nothing to take back.
        guard let row = voice(label: "Voice 2", reliability: "unattributed") else { preconditionFailure("voice row") }
        precondition(row.displayName == "Voice 2", "a Mac Voice shows as itself, not as Unidentified voice")
        precondition(row.canRename && row.isNameAssignment && !row.canDeattribute && !row.canConfirmCandidate)
        precondition(voice(label: "Ext", reliability: "unattributed")?.displayName == "Unidentified voice", "Ext still reads as Unidentified voice")

        // The review: a Mac session; its count follows the rule above.
        func review(_ sessionId: String, _ labels: [String]) -> SpeakerReview? {
            SpeakerReview(.object([
                "sessionId": .string(sessionId), "title": .string("Vendor call"), "segments": .number(30), "attributed": .bool(false),
                "durationMs": .number(1),
                "voices": .array(labels.map { label in .object([
                    "label": .string(label), "segments": .number(10), "reliability": .string("unattributed"),
                    "nameAsserted": .bool(false), "isOwner": .bool(false), "phrases": .array([]),
                ]) }),
            ]))
        }
        guard let mac = review("mac_0a1b2c3d-0000-4000-8000-000000000001", ["Voice 1", "Voice 2", "Ext"]),
              let glasses = review("meeting_glasses", ["Ext", "Unidentified 2"]) else { preconditionFailure("review parse") }
        precondition(mac.isMacRecording && !glasses.isMacRecording)
        precondition(mac.unnamedVoiceCount == 2, "a Mac review with two Voices and Ext needs two names")
        precondition(glasses.unnamedVoiceCount == 2, "a glasses review counts as before")

        // Needs names, from the visit the review records.
        var memory = SpeakerListMemory()
        memory.recordVisit(mac.sessionId, voices: mac.voices.count, unattributedVoices: mac.unnamedVoiceCount)
        precondition(memory.voiceTag(sessionId: mac.sessionId) == .needsNames(2), "the meeting needs two names, not three")

        // WorkMeetingPeople: a Voice label is a transcript label, never a person.
        precondition(WorkMeetingPeople.isPlaceholder("voice 2") && WorkMeetingPeople.isPlaceholder("voice 12"), "a Voice label is not a person to link work to")
        precondition(!WorkMeetingPeople.isPlaceholder("voiceover studio"))
        // Copy: no em dash, no arrow.
        for copy in [MacVoiceCopy.renameNote, MacVoiceCopy.renameNoteNotVoice, MacVoiceCopy.menuTitle, MacVoiceCopy.menuItem("Voice 2"), MacVoiceCopy.unattributedNote,
                     MacVoiceCopy.renameOnlyTitle, MacVoiceCopy.addAnywayTitle, MacVoiceCopy.addAnywayConfirmTitle, MacVoiceCopy.backTitle,
                     MacVoiceCopy.holdNote(person: "Dana Reyes"), MacVoiceCopy.addAnywayConfirmNote(person: "Dana Reyes", samples: 3),
                     MacVoiceCopy.earlierCorrectionNote] {
            precondition(!copy.contains("\u{2014}") && !copy.contains("\u{2192}"), "Mac voice copy has no em dash or arrow")
        }
        // 0.5.351 polish: a server sentence that tells the caller to force is API wording. Control drops it; its own buttons say "Add anyway".
        let serverForce = "Its files may be partly rewritten. Re-check the meeting, then pass { force: true } to proceed."
        let serverForceAssign = "Its files may be partly rewritten. Re-check the meeting, or do a text-only rename with { force: true } first."
        let serverMerge = "These centroids are further apart than the threshold. Pass { force: true } only if you know they are the same person."
        for text in [serverForce, serverForceAssign, serverMerge, "Use --force", "FORCE it", "{force:true}"] {
            precondition(MacVoiceCopy.withoutForceJargon(text, fallback: "") == "", "force wording is dropped: \(text)")
            precondition(MacVoiceCopy.withoutForceJargon(text, fallback: "X") == "X", "the fallback replaces it")
        }
        precondition(MacVoiceCopy.withoutForceJargon("Nothing was changed. The voice sounds unlike Dana Reyes. Add it anyway only if you are sure", fallback: "") != "", "the gate wording names a button that exists, so it stays")
        precondition(MacVoiceCopy.withoutForceJargon("The reinforcement and the enforcer are fine", fallback: "") != "", "a word that merely contains force is not force wording")
        precondition(MacVoiceCopy.withoutForceJargon(nil, fallback: "Y") == "Y" && MacVoiceCopy.withoutForceJargon("", fallback: "Y") == "Y")
        precondition(!MacVoiceCopy.earlierCorrectionNote.lowercased().contains("force") && MacVoiceCopy.earlierCorrectionNote.contains("Nothing was changed"),
                     "the stalled-correction line says what happened and offers nothing Control cannot do")
        precondition(MacVoiceCopy.earlierCorrectionNote.contains("Restart the COS server, then try again.") && !MacVoiceCopy.earlierCorrectionNote.contains("Re-open"),
                     "only a server restart clears a stalled correction, so that is the one step the line names")
        precondition(MacVoiceCopy.renameNote.contains("text only") && MacVoiceCopy.renameNote.contains("pick the person"),
                     "the picker note says a typed name is text only and a picked person is how a profile is taught")
        precondition(MacVoiceCopy.typedNote.contains("text only") && MacVoiceCopy.typedNote.contains("No voice sample"))
        // W4: only an unnamed Voice N can add samples, so any other row's note must not promise it.
        precondition(MacVoiceCopy.renameNote(forLabel: "Voice 2") == MacVoiceCopy.renameNote)
        for other in ["Ext", "Unidentified 2", "Dana Reyes", "Voice 100", "voice 2"] {
            precondition(MacVoiceCopy.renameNote(forLabel: other) == MacVoiceCopy.renameNoteNotVoice && !MacVoiceCopy.renameNote(forLabel: other).contains("pick the person"), other)
        }

        // 0.5.351 (server 6.93.0): a Mac voice assigned to an existing voice profile, read from the relabel preview.
        func enrolment(_ over: [String: JSONValue] = [:]) -> JSONValue {
            var o: [String: JSONValue] = ["person": .string("Dana Reyes"), "enrolled": .number(3), "attempted": .number(5), "clusterSkipped": .number(0),
                                          "groupSize": .number(5), "groupSec": .number(20), "gates": .array([]),
                                          "similarity": .number(0.81), "belowFloor": .bool(false), "floor": .number(0.55), "skipped": .null]
            for (k, v) in over { o[k] = v }
            return .object(o)
        }
        guard let ready = MacVoiceAssignment(enrolment()) else { preconditionFailure("an enrolment preview parses") }
        precondition(ready.canAdd && ready.samples == 3 && ready.attempted == 5 && ready.person == "Dana Reyes" && ready.skipped == nil)
        precondition(ready.clusterSkipped == 0 && ready.groupSize == 5 && ready.groupSec == 20 && ready.gates.isEmpty && !ready.needsForce, "nothing flagged")
        let readyLines = ready.lines(from: "Voice 2")
        precondition(readyLines.count == 3, "the card shows the samples, the counts and the similarity: \(readyLines)")
        precondition(readyLines[0] == "Adds up to 3 voice samples of Voice 2 to Dana Reyes's profile. Nothing is added until you save.", readyLines[0])
        precondition(readyLines[1] == "5 stretches of audio read, none left out as a different voice.", readyLines[1])
        precondition(readyLines[2] == "Similarity to Dana Reyes's stored profile: 0.81.", readyLines[2])
        precondition(MacVoiceAssignment(enrolment(["enrolled": .number(1)]))!.lines(from: "Voice 2")[0].contains("1 voice sample of"), "one sample is singular")
        precondition(MacVoiceAssignment(enrolment(["attempted": .number(1), "groupSize": .number(1)]))!.lines(from: "Voice 2")[1] == "1 stretch of audio read, none left out as a different voice.")
        precondition(MacVoiceAssignment(enrolment(["attempted": .number(0)]))!.lines(from: "Voice 2").count == 2, "no count line when nothing was read")
        // B1: a voice that sounds unlike the profile is held back; the card shows the numbers, never a claim about call audio.
        guard let low = MacVoiceAssignment(enrolment(["similarity": .number(0.31), "belowFloor": .bool(true), "gates": .array([.string("below_floor")])])) else { preconditionFailure("below floor parses") }
        precondition(low.canAdd && low.needsForce, "a low similarity is held back until the person adds it anyway")
        let lowLines = low.lines(from: "Voice 2")
        precondition(lowLines[2].contains("sounds unlike") && lowLines[2].contains("0.31") && lowLines[2].contains("0.55"), lowLines[2])
        precondition(!lowLines.joined().contains("Call audio") && !lowLines.joined().contains("Save only if"), "the unmeasured call-audio claim is gone")
        // A server that reports belowFloor but no gates list (the first 6.93.0 build) is held back the same way.
        precondition(MacVoiceAssignment(enrolment(["similarity": .number(0.31), "belowFloor": .bool(true), "gates": .null]))!.gates == ["below_floor"])
        precondition(MacVoiceAssignment(enrolment(["similarity": .number(0.31), "belowFloor": .bool(true), "gates": .array([.string("mixed_voice")])]))!.gates == ["below_floor", "mixed_voice"])
        // clusterSkipped is shown, never hidden, and a mixed Voice N says so.
        guard let mixed = MacVoiceAssignment(enrolment(["attempted": .number(5), "clusterSkipped": .number(2), "groupSize": .number(3), "gates": .array([.string("mixed_voice")])])) else { preconditionFailure("mixed parses") }
        precondition(mixed.needsForce && mixed.clusterSkipped == 2 && mixed.groupSize == 3)
        let mixedLines = mixed.lines(from: "Voice 2")
        precondition(mixedLines[1] == "2 of 5 stretches of audio sounded like a different voice and were left out.", mixedLines[1])
        precondition(mixedLines.contains("This Voice 2 holds more than one voice, so the main one may not be Dana Reyes."), "\(mixedLines)")
        guard let thin = MacVoiceAssignment(enrolment(["attempted": .number(1), "groupSize": .number(1), "groupSec": .number(2.5), "gates": .array([.string("too_little_audio")])])) else { preconditionFailure("thin parses") }
        precondition(thin.needsForce && thin.lines(from: "Voice 2").contains("Only 2.5 seconds of clean audio from this voice."), "\(thin.lines(from: "Voice 2"))")
        // No similarity reported: no similarity line.
        precondition(MacVoiceAssignment(enrolment(["similarity": .null]))!.lines(from: "Voice 2").count == 2)
        // Nothing to add: the reason is plain and the text rename is still said to apply when the person saves.
        guard let none = MacVoiceAssignment(enrolment(["enrolled": .number(0), "skipped": .string("audio_not_retained")])) else { preconditionFailure("refusal parses") }
        precondition(!none.canAdd && !none.needsForce)
        let noneLines = none.lines(from: "Voice 2")
        precondition(noneLines.count == 1 && noneLines[0].contains("No voice samples will be added to Dana Reyes") && noneLines[0].contains("no longer kept") && noneLines[0].contains("applied to this meeting as text when you save"), noneLines[0])
        precondition(!MacVoiceAssignment(enrolment(["enrolled": .number(0)]))!.canAdd, "no samples is nothing to add even with no reason")
        precondition(!MacVoiceAssignment(enrolment(["skipped": .string("no_usable_audio")]))!.canAdd, "a reason wins over a count")
        precondition(MacVoiceAssignment(enrolment(["skipped": .string("")]))!.canAdd, "an empty reason is no reason")
        precondition(MacVoiceAssignment(nil) == nil && MacVoiceAssignment(.null) == nil && MacVoiceAssignment(.object([:])) == nil
                     && MacVoiceAssignment(enrolment(["person": .string("")])) == nil, "no enrolment block means the server did not preview an assignment")
        let codes = ["audio_not_retained", "no_usable_audio", "store_unavailable", "disabled", "no_index_mapping", "owner_profile", "profile_full", "no_stored_voice", "deadline", "something_new", ""]
        for code in codes { precondition(!MacVoiceAssignment.reason(code).isEmpty) }
        precondition(MacVoiceAssignment.reason("something_new").contains("something_new"), "an unknown code is shown, not hidden")
        precondition(MacVoiceAssignment.reason("owner_profile").contains("wearer") && MacVoiceAssignment.reason("deadline").contains("Try again"))
        // The pending correction: the assignment is confirmed only when the server said samples would be added.
        func pending(_ assignment: MacVoiceAssignment?, unsupported: Bool = false) -> PendingCorrection {
            PendingCorrection(from: "Voice 2", to: "Dana Reyes", scope: .thisMeeting, message: "", surfaces: CorrectionSurfaces(nil), similarity: nil,
                              refused: false, forceable: false, proseStale: false, isNameAssignment: true, createsProfile: false,
                              wouldRetract: 0, untraceable: 0, macAssignment: assignment, macAssignUnsupported: unsupported)
        }
        precondition(pending(ready).addsVoiceSamples && pending(ready).assignLines == readyLines && pending(ready).savesWithSamples && !pending(ready).needsForceToAddSamples)
        precondition(!pending(none).addsVoiceSamples && pending(none).assignLines == noneLines, "a refused preview confirms as text only")
        precondition(!pending(nil).addsVoiceSamples && pending(nil).assignLines.isEmpty, "a typed name has no voice lines")
        precondition(!pending(nil, unsupported: true).addsVoiceSamples && pending(nil, unsupported: true).assignLines == [MacVoiceAssignment.unsupported],
                     "an older server is told so, and confirms as text only")
        precondition(MacVoiceAssignment.unsupported.contains("6.93.0") && MacVoiceAssignment.unsupported.contains("COS server") && !MacVoiceAssignment.unsupported.contains("glasses-server")
                     && MacVoiceAssignment.unsupported.contains("when you save") && !MacVoiceAssignment.unsupported.contains("The name is applied"))

        // B1 and W3: which flags a confirm sends. A flagged plan is never saved by a plain Save, and "Add anyway" needs the second step.
        let flagged = pending(low)
        precondition(flagged.addsVoiceSamples && flagged.needsForceToAddSamples && !flagged.savesWithSamples)
        precondition(MacAssignRequest.flags(for: pending(ready), renameOnly: false, addAnyway: false, armed: false) == ["--assign-voice-profile"], "an unflagged plan saves with samples")
        precondition(MacAssignRequest.flags(for: pending(ready), renameOnly: true, addAnyway: false, armed: false) == [], "Rename only adds no sample")
        precondition(MacAssignRequest.flags(for: pending(ready), renameOnly: false, addAnyway: true, armed: true) == ["--assign-voice-profile"], "Add anyway on an unflagged plan forces nothing")
        precondition(MacAssignRequest.flags(for: flagged, renameOnly: false, addAnyway: false, armed: false) == nil, "a plain Save never sends a flagged plan")
        precondition(MacAssignRequest.flags(for: flagged, renameOnly: false, addAnyway: false, armed: true) == nil, "armed alone is not enough: the second press is the one that sends")
        precondition(MacAssignRequest.flags(for: flagged, renameOnly: false, addAnyway: true, armed: false) == nil, "Add anyway without arming first is refused")
        precondition(MacAssignRequest.flags(for: flagged, renameOnly: false, addAnyway: true, armed: true) == ["--assign-voice-profile", "--force"], "a confirmed Add anyway forces it")
        precondition(MacAssignRequest.flags(for: flagged, renameOnly: true, addAnyway: true, armed: true) == [], "Rename only wins over Add anyway")
        precondition(MacAssignRequest.flags(for: pending(none), renameOnly: false, addAnyway: true, armed: true) == [], "a plan that adds nothing is a text rename")
        precondition(MacAssignRequest.flags(for: pending(nil), renameOnly: false, addAnyway: false, armed: false) == [], "a typed name is a text rename")
        precondition(MacAssignRequest.gateReasons == ["below_floor", "mixed_voice", "too_little_audio"])
        // A 409 at confirm swaps in the numbers the server measured then.
        let swapped = pending(ready).replacingAssignment(low)
        precondition(swapped.needsForceToAddSamples && swapped.macAssignment == low && !swapped.macAssignUnsupported && swapped.from == "Voice 2")
        precondition(pending(nil, unsupported: true).replacingAssignment(low).macAssignUnsupported == false)

        // B3: the wearer's own profile is read from the profile list and never offered for a Mac voice.
        let owner = VoiceProfileOption(.object(["name": .string("MU"), "embeddings": .number(40), "isOwner": .bool(true)]))
        let other = VoiceProfileOption(.object(["name": .string("Dana Reyes"), "embeddings": .number(12)]))
        precondition(owner?.isOwner == true && other?.isOwner == false && VoiceProfileOption(name: "X", embeddings: 1).isOwner == false)

        // The notice after a rename never claims more than the server reported.
        precondition(MacVoiceCopy.appliedNoteForSkip("mac_capture") == " · text only, no voice sample added")
        precondition(MacVoiceCopy.appliedNoteForSkip("store_unavailable").contains("could not be saved") && MacVoiceCopy.appliedNoteForSkip("store_unavailable").contains("name is applied"))
        precondition(MacVoiceCopy.appliedNoteForSkip("x") == " · profile not updated (x)" && MacVoiceCopy.appliedNoteForSkip(nil) == "" && MacVoiceCopy.appliedNoteForSkip("") == "")
        precondition(!MacVoiceCopy.appliedNoteForSkip("mac_capture").contains("never train"), "Mac recordings can now teach a profile, so that line is gone")
        for line in readyLines + lowLines + mixedLines + thin.lines(from: "Voice 2") + noneLines + [MacVoiceAssignment.unsupported, MacVoiceCopy.appliedNoteForSkip("store_unavailable"), MacVoiceCopy.appliedNoteForSkip("mac_capture")] + codes.map(MacVoiceAssignment.reason) {
            precondition(!line.contains("\u{2014}") && !line.contains("\u{2192}"), "Mac assignment copy has no em dash or arrow: \(line)")
        }
        precondition(!MacVoiceCopy.typedNote.contains("\u{2014}") && !MacVoiceCopy.typedNote.contains("\u{2192}"))
    }

    static func main() throws {
        checkMacVoiceLabels()
        checkSpeakersMeetingLink()
        checkThreadBody()
        checkHotKeyCombo()
        checkLearningModels()
        checkPetRowOutcome()
        checkRenameEligibility()
        checkAmbiguousTitles()
        checkConfirmEligibility()
        checkMeetingRowFields()
        checkMeetingReviewSort()
        checkCountsSummary()
        checkClockStyle()
        checkPetMotion()
        checkQueuedSessionTurn()
        checkSpeakerListMemory()
        checkReviewVoiceQueue()
        checkLibraryMeeting()
        checkContextSearchHit()
        checkSessionSearchHit()
        checkOrphanCapture()
        checkClaudeSession()
        checkTaskRow()
        checkPetSpriteStore()
        checkPetDismissals()
        checkPetCompletionDetector()
        checkScheduledJobs()
        checkPetCompletionsPersist()
        checkPetJumpRoute()
        checkPetLedger()
        checkPetPanelAnchor()
        checkPetTicker()
        checkPetProviderMarks()
        checkSearchMark()
        checkPetSpritePoses()
        checkPetSize()
        checkCursorAgentTabMatch()
        checkPetSpritePipeline()
        checkAppUpdateMerging()
        checkMenuBarIcon()
        checkOpenPetsCatalogRow()
        checkAssertedSegmentsBackCompat()
        checkSpeakingTime()
        checkMeetingContent()

        precondition(GlassesAttachmentRef(object: attachment("a", timestamp: "2026-08-03T12:00:00.000Z")) != nil)
        precondition(GlassesAttachmentRef(object: attachment("b", timestamp: "2026-08-03T12:00:00.123Z")) != nil)
        precondition(GlassesAttachmentRef(object: attachment("c", timestamp: "2026-08-03T12:00:00Z")) != nil)
        precondition(GlassesAttachmentRef(object: attachment("d", timestamp: "not-a-date")) == nil)
        precondition(GlassesAttachmentRef(object: attachment("e", timestamp: "2026-08-03T12:00:00Z", width: .infinity)) == nil)
        precondition(GlassesAttachmentRef(object: attachment("f", timestamp: "2026-08-03T12:00:00Z", width: 1e100)) == nil)

        let refs = (0..<6).map { index -> JSONValue in
            let digit = Character(String(index))
            return .object(attachment(digit, timestamp: "2026-08-03T12:00:00.000Z"))
        }
        let turn = GlassesTurn([
            "query": .string("photo"),
            "text": .string("answer"),
            "sessionId": .string("session"),
            "source": .string("live"),
            "attachments": .array(refs),
        ])
        precondition(turn?.attachments.count == 5)

        // 0.5.185 — origin/model/era ride through the failable init with the
        // same allowlist the helper applies; absent keys stay nil, so a legacy
        // server's rows render exactly as before and carry no label.
        precondition(turn?.originLabel == nil && turn?.modelLabel == nil && turn?.origin == nil)
        let stamped = GlassesTurn([
            "query": .string("brief"), "text": .string("the brief"),
            "sessionId": .string("session"), "source": .string("live"),
            "modelPreference": .string("opus"), "origin": .string("routine"),
            "originId": .string("morning-brief"), "messageEra": .string("era-2026-09"),
        ])
        precondition(stamped?.originLabel == "ROUTINE" && stamped?.originId == "morning-brief")
        precondition(stamped?.modelLabel == "opus" && stamped?.messageEra == "era-2026-09")
        precondition(stamped?.detailMetaLine.hasSuffix("live · opus · ROUTINE") == true)
        let taskTurn = GlassesTurn(["query": .string("q"), "text": .string("a"), "origin": .string("task")])
        precondition(taskTurn?.originLabel == "TASK" && taskTurn?.originId == nil)
        precondition(taskTurn?.detailMetaLine.hasSuffix("COS Glasses · TASK") == true)
        let rejected = GlassesTurn([
            "query": .string("q"), "text": .string("a"),
            "modelPreference": .string(String(repeating: "m", count: 65)), "origin": .string("g2"),
            "originId": .string("Morning Brief"), "messageEra": .string(String(repeating: "e", count: 81)),
        ])
        precondition(rejected?.origin == nil && rejected?.originLabel == nil && rejected?.originId == nil)
        precondition(rejected?.modelLabel == nil && rejected?.messageEra == nil)
        // originId never crosses without its origin, and never outside the id alphabet.
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "originId": .string("morning-brief")])?.originId == nil)
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "origin": .string("task"), "originId": .string("Bad Id")])?.originId == nil)
        // The bounds themselves, both sides: 64 in / 65 out, 80 in / 81 out.
        let atBound = GlassesTurn([
            "query": .string("q"), "text": .string("a"), "origin": .string("task"),
            "originId": .string(String(repeating: "a", count: 64)),
            "modelPreference": .string(String(repeating: "m", count: 64)),
            "messageEra": .string(String(repeating: "e", count: 80)),
        ])
        precondition(atBound?.originId?.count == 64 && atBound?.modelLabel?.count == 64 && atBound?.messageEra?.count == 80)
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "origin": .string("task"), "originId": .string(String(repeating: "a", count: 65))])?.originId == nil)
        // A rendered identifier never carries whitespace or a control character.
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "modelPreference": .string("opus\nsonnet")])?.modelLabel == nil)
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "modelPreference": .string("codex-frontier")])?.modelLabel == "codex-frontier")
        // 0.5.374 Messages row: sentence-case label and model name, the contract values unchanged under them.
        precondition(stamped?.originName == "Routine" && taskTurn?.originName == "Task" && turn?.originName == nil)
        precondition(stamped?.modelName == "Opus", "opus reads as Opus on the row")
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "modelPreference": .string("codex-frontier")])?.modelName == "codex-frontier")
        let longAsk = String(repeating: "word ", count: 80)
        precondition(GlassesTurn(["query": .string("line one\nline two"), "text": .string("a")])?.rowTitle == "line one line two")
        precondition(GlassesTurn(["query": .string(longAsk), "text": .string("a")])?.rowTitle.count == 240, "the title is cut by width, not at 57")
        precondition(GlassesTurn(["query": .string("  "), "text": .string("a")])?.rowTitle == "(empty query)")
        precondition(GlassesTurn.previewSpacing("Pulling now.Reading the tax.SKILL done") == "Pulling now. Reading the tax.SKILL done")
        precondition(GlassesTurn.previewSpacing("claude-bridge.ts and U.S. Bank") == "claude-bridge.ts and U.S. Bank")
        // Single-fault id fixtures: each breaks exactly ONE rule of the alphabet,
        // so a widened head, a widened body, or a dropped first-char rule each
        // turns one of these green on its own.
        for bad in ["Morningbrief", "-morning-brief", "morning_brief"] {
            precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "origin": .string("task"), "originId": .string(bad)])?.originId == nil, bad)
        }
        precondition(GlassesTurn(["query": .string("q"), "text": .string("a"), "origin": .string("task"), "originId": .string("morning-brief-2")])?.originId == "morning-brief-2")
        precondition(GlassesTurn.boundedString("", max: 8) == nil && GlassesTurn.boundedString("x", max: 1) == "x")
        // The hover title names the routine or task behind the label.
        precondition(stamped?.originTitle == "Produced by a scheduled routine on your Mac (morning-brief)")
        precondition(taskTurn?.originTitle == "Produced by an agent working a task on your Mac")
        print("COS Control: origin label contract (helper allowlist twin, bounds, titles) passed")

        let status = ServerStatus([
            "meetingPreviewSupported": .bool(true),
            "meetingPreviewEnabled": .bool(true),
            "idleMetalHqSupported": .bool(true),
            "idleMetalHqEnabled": .bool(true),
            "idleMetalHqForceCpu": .bool(false),
            "adaptiveAudioCleanupSupported": .bool(true),
            "adaptiveAudioCleanupEnabled": .bool(false),
            "threadAttachSupported": .bool(true),
            "threadAttachEnabled": .bool(true),
            "threadAttachProviders": .array([.string("claude"), .string("codex")]),
            "tasksGate": .string("ready"),
        ])
        precondition(status.meetingPreviewSupported && status.meetingPreviewEnabled == true)
        precondition(status.idleMetalHqSupported && status.idleMetalHqEnabled == true && status.idleMetalHqForceCpu == false)
        precondition(status.adaptiveAudioCleanupSupported && status.adaptiveAudioCleanupEnabled == false)
        precondition(status.threadAttachSupported && status.threadAttachEnabled == true)
        precondition(status.threadAttachProviders == ["claude", "codex"])
        precondition(status.tasksGate == "ready")

        let idleHandoff = ServerStatus([
            "meetingSyncActive": .bool(false),
            "meetingSyncLabel": .string("Idle"),
            "meetingSyncBlocksRestart": .bool(false),
            "meetingFinalizationPending": .number(1),
            "activeTranscriptionSessions": .number(0),
        ])
        precondition(idleHandoff.displayedMeetingSync.label == "Saving to meeting library")
        precondition(idleHandoff.displayedMeetingSync.blocksRestart)
        precondition(idleHandoff.meetingWorkBlockingRestart)
        let liveRecording = ServerStatus([
            "meetingSyncActive": .bool(false),
            "meetingSyncLabel": .string("Idle"),
            "meetingSyncBlocksRestart": .bool(false),
            "meetingFinalizationPending": .number(0),
            "activeTranscriptionSessions": .number(1),
        ])
        precondition(liveRecording.displayedMeetingSync.label == "Recording in progress")
        precondition(liveRecording.meetingWorkBlockingRestart)
        let hqPolish = ServerStatus([
            "meetingSyncActive": .bool(true),
            "meetingSyncLabel": .string("HQ polish 40% (2/5)"),
            "meetingSyncBlocksRestart": .bool(true),
            "meetingFinalizationPending": .number(1),
        ])
        precondition(hqPolish.displayedMeetingSync.label.contains("HQ polish"))

        // 0.5.237: each meeting behind "N meetings syncing", working first, then oldest.
        let syncing = ServerStatus([
            "meetingSyncActive": .bool(true),
            "meetingSyncLabel": .string("2 meetings syncing"),
            "meetingSyncMeetings": .array([
                .object(["meetingId": .string("meeting_1789762860374_6ce9vi"), "phase": .string("pending"),
                         "percent": .null, "chunkFiles": .number(4), "label": .string("HQ polish · 4 chunks")]),
                .object(["meetingId": .string("meeting_1789761552246_qfcpyr"), "phase": .string("pending"),
                         "percent": .null, "chunkFiles": .number(216), "label": .string("HQ polish · 216 chunks")]),
                .object(["meetingId": .string("meeting_1789754707558_277naf"), "phase": .string("hq_polish"),
                         "percent": .number(62), "chunkFiles": .number(1135), "label": .string("HQ polish 62% (70/113)")]),
                .object(["phase": .string("queued")]),
                .object(["meetingId": .string("recovery-abc123"), "phase": .string("persisting"), "percent": .null,
                         "chunkFiles": .number(0), "label": .string("Saving to meeting library · do not update/restart")]),
            ]),
        ])
        let rows = syncing.meetingSyncMeetings
        precondition(rows.count == 4, "an id-less row is dropped")
        precondition(rows.map(\.meetingId) == ["meeting_1789754707558_277naf", "recovery-abc123",
                                             "meeting_1789761552246_qfcpyr", "meeting_1789762860374_6ce9vi"],
                     "working rows first (dated before undated), then waiting rows oldest first")
        precondition(rows[0].stage == "HQ polish 62% (70/113)" && !rows[0].isWaiting)
        precondition(rows[1].stage == "Saving to meeting library", "the restart warning is shown once, not per row")
        precondition(rows[2].isWaiting && rows[2].stage == "Waiting · 21 min of audio")
        precondition(rows[3].stage == "Waiting · 1 min of audio", "a short clip still says a minute, never zero")
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = TimeZone(identifier: "America/Chicago")!
        let us = Locale(identifier: "en_US")
        let sameDay = Date(timeIntervalSince1970: 1_789_765_000)
        // Formatter spacing and joiners vary by macOS release (U+202F before PM; "Sep 18 at"):
        // pin what the reader needs, not the exact glyphs.
        let today = rows[0].title(now: sameDay, calendar: chicago, locale: us)
        precondition(today.hasPrefix("1:05") && today.contains("PM") && today.hasSuffix(" meeting") && !today.contains("Sep"),
                     "today's meeting shows its start time only: \(today)")
        let earlier = rows[0].title(now: sameDay.addingTimeInterval(86_400), calendar: chicago, locale: us)
        precondition(earlier.contains("Sep 18") && earlier.contains("1:05") && earlier.hasSuffix(" meeting"),
                     "another day's meeting shows its date too: \(earlier)")
        precondition(rows[1].startedAt == nil && rows[1].title(now: sameDay, calendar: chicago, locale: us) == "Meeting …abc123")
        precondition(ServerStatus(["meetingSyncActive": .bool(false)]).meetingSyncMeetings.isEmpty, "an older server sends no rows")

        // 0.5.237: prefill between recordings is Ready, never "0/0 sealed".
        let prefillIdle = ServerStatus(["progressiveHqEnabled": .bool(true), "progressiveHqTier": .string("max"),
                                        "progressiveHqThreads": .number(6), "progressiveHqSealedDone": .number(0),
                                        "progressiveHqSealedTotal": .number(0), "activeTranscriptionSessions": .number(0)])
        precondition(prefillIdle.progressiveHqValue == "Ready · Max · 6t")
        let prefillLive = ServerStatus(["progressiveHqEnabled": .bool(true), "progressiveHqTier": .string("max"),
                                        "progressiveHqThreads": .number(6), "progressiveHqSealedDone": .number(0),
                                        "progressiveHqSealedTotal": .number(0), "activeTranscriptionSessions": .number(1)])
        precondition(prefillLive.progressiveHqValue == "0/0 sealed · Max · 6t", "a live recording shows its count from zero")
        let prefillSealed = ServerStatus(["progressiveHqEnabled": .bool(true), "progressiveHqSealedDone": .number(1),
                                          "progressiveHqSealedTotal": .number(5)])
        precondition(prefillSealed.progressiveHqValue == "1/5 sealed · Balanced")
        precondition(ServerStatus(["progressiveHqEnabled": .bool(false), "progressiveHqRequested": .bool(true)]).progressiveHqValue == "Unavailable")
        precondition(ServerStatus(["progressiveHqEnabled": .bool(false)]).progressiveHqValue == "Off")
        precondition(ServerStatus([:]).progressiveHqValue == nil)

        // A server that predates the capability contract sends none of these
        // fields. Absent MUST resolve to off, never to "probably on" — the same
        // fail-closed posture the server's own contract mandates for clients.
        let legacy = ServerStatus(["meetingPreviewSupported": .bool(true)])
        precondition(!legacy.threadAttachSupported)
        precondition(legacy.threadAttachEnabled == nil)
        precondition(legacy.threadAttachProviders.isEmpty)
        precondition(legacy.tasksGate == nil)

        // Decode into an owned in-memory image before deleting the source.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png.write(to: source, options: .atomic)
        let decoded = RecentMediaImageDecoder.decode(url: source, expectedBytes: png.count)
        try FileManager.default.removeItem(at: source)
        precondition(decoded?.tiffRepresentation != nil)

        // ── Day-anchored timestamps (0.5.80) ──────────────────────────
        //
        // Every row used to render a bare `HH:mm`, so a list spanning days gave
        // no way to tell today from Monday and no AM/PM on a locale that uses
        // it. `now` and `calendar` are injected so these assertions do not
        // drift with the wall clock.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "America/Chicago")!
        gregorian.locale = Locale(identifier: "en_US")
        var when = DateComponents()
        when.year = 2026; when.month = 8; when.day = 26
        when.hour = 19; when.minute = 15
        let now = gregorian.date(from: when)!

        func label(_ date: Date) -> String {
            GlassesTurn.dayAnchoredTime(date.timeIntervalSince1970, now: now, calendar: gregorian)
        }
        let todayLabel = label(now)
        precondition(todayLabel.hasPrefix("Today "), "today must carry a day anchor, got \(todayLabel)")
        // The 24-hour "19:15" is exactly what Miles could not skim.
        precondition(!todayLabel.contains("19:15"), "en_US must not render 24-hour, got \(todayLabel)")
        precondition(todayLabel.contains("7:15"), "en_US must render 12-hour, got \(todayLabel)")

        let yesterdayLabel = label(gregorian.date(byAdding: .day, value: -1, to: now)!)
        precondition(yesterdayLabel.hasPrefix("Yesterday "), "got \(yesterdayLabel)")

        let olderLabel = label(gregorian.date(byAdding: .day, value: -3, to: now)!)
        precondition(olderLabel.contains("Aug 23"), "an older row must name its date, got \(olderLabel)")
        precondition(olderLabel.contains("7:15"), "an older row keeps its time, got \(olderLabel)")

        let lastYearLabel = label(gregorian.date(byAdding: .year, value: -1, to: now)!)
        precondition(lastYearLabel.contains("2025"), "a prior-year row must carry the year, got \(lastYearLabel)")
        precondition(GlassesTurn.dayAnchoredTime(nil, now: now, calendar: gregorian) == "—")

        // Row badge glyphs (0.5.84). Every attachment rendered `photo`, so a
        // 75-second video wore an image icon.
        func badgeTurn(_ refs: [GlassesAttachmentRef]) -> GlassesTurn {
            GlassesTurn(id: "t", no: 1, timestamp: 1, query: "q", text: "a",
                        sessionId: "s", source: "live", attachments: refs)
        }
        func badgeRef(_ kind: String, _ mime: String, _ category: String) -> GlassesAttachmentRef {
            GlassesAttachmentRef(object: [
                "id": .string("m_4b754cfbf2164a2722ae1b48"),
                "kind": .string(kind), "mime": .string(mime),
                "width": .number(10), "height": .number(10),
                "createdAt": .string("2026-08-26T22:30:20.926Z"),
                "category": .string(category),
            ])!
        }
        let videoRow = badgeTurn([badgeRef("user_video", "video/quicktime", "video")])
        precondition(videoRow.attachmentGlyph == "video",
                     "a video must not wear an image icon, got \(videoRow.attachmentGlyph ?? "nil")")
        precondition(videoRow.attachmentSummary == "1 video")
        let imageRow = badgeTurn([badgeRef("user_photo", "image/jpeg", "image")])
        precondition(imageRow.attachmentGlyph == "photo")
        precondition(imageRow.attachmentSummary == "1 image")
        let fileRow = badgeTurn([badgeRef("user_document", "application/pdf", "document")])
        precondition(fileRow.attachmentGlyph == "doc.text")
        precondition(fileRow.attachmentSummary == "1 file")
        let mixedRow = badgeTurn([
            badgeRef("user_video", "video/quicktime", "video"),
            badgeRef("user_photo", "image/jpeg", "image"),
        ])
        precondition(mixedRow.attachmentGlyph == "paperclip",
                     "a mixed turn must not claim to be one type")
        precondition(mixedRow.attachmentSummary == "2 attachments")
        precondition(badgeTurn([]).attachmentGlyph == nil, "no attachments means no badge")
        let twoVideos = badgeTurn([
            badgeRef("user_video", "video/quicktime", "video"),
            badgeRef("user_video", "video/mp4", "video"),
        ])
        precondition(twoVideos.attachmentSummary == "2 videos", "the noun must pluralize")

        // Corner-badge category (0.5.85). The badge is drawn from this.
        precondition(videoRow.attachmentCategory == "video")
        precondition(imageRow.attachmentCategory == "image")
        precondition(fileRow.attachmentCategory == "document")
        precondition(mixedRow.attachmentCategory == "mixed",
                     "a turn holding two kinds must not claim to be one of them")
        precondition(badgeTurn([]).attachmentCategory == nil, "no attachments means no badge")

        // The FOURTH image-only filter (0.5.83). The helper answered
        // `state: ready, mime: video/quicktime` and the app threw it away
        // here, so the poster rendered and the click still failed.
        precondition(GlassesAttachmentRef.acceptsFetchedMime("video/quicktime"),
                     "a fetched video payload must be accepted or the click cannot open it")
        precondition(GlassesAttachmentRef.acceptsFetchedMime("video/mp4"))
        precondition(GlassesAttachmentRef.acceptsFetchedMime("application/pdf"))
        precondition(GlassesAttachmentRef.acceptsFetchedMime("image/jpeg"),
                     "images must still be accepted exactly as before")
        precondition(!GlassesAttachmentRef.acceptsFetchedMime("application/x-mach-binary"),
                     "widening must not accept an arbitrary payload type")

        // ── Video and document attachments (0.5.80) ───────────────────
        //
        // Control accepted images ONLY, so the video ref the server sent for
        // Message #29 failed the parser and vanished: no badge, no poster, no
        // asset anywhere in the Mac UI. This is that exact payload.
        let videoRef = GlassesAttachmentRef(object: [
            "id": .string("m_93c30da025af44a2f617a926"),
            "kind": .string("user_video"),
            "mime": .string("video/quicktime"),
            "width": .number(480), "height": .number(360),
            "createdAt": .string("2026-08-26T22:30:20.926Z"),
            "category": .string("video"),
            "bytes": .number(2_196_720),
            "durationMs": .number(75_755),
            "label": .string("80947613953__F2726445.MOV"),
        ])
        precondition(videoRef != nil, "the server's real video ref must parse")
        precondition(videoRef?.isVideo == true)
        precondition(videoRef?.opensInline == false, "a .mov must never take the inline image path")
        precondition(videoRef?.durationLabel == "1:16", "got \(videoRef?.durationLabel ?? "nil")")
        precondition(videoRef?.sizeLabel == "2.1 MB", "got \(videoRef?.sizeLabel ?? "nil")")
        precondition(videoRef?.fileExtension == "mov", "LaunchServices routes on the extension")
        precondition(videoRef?.displayLabel == "Your video")

        let docRef = GlassesAttachmentRef(object: [
            "id": .string("m_4b754cfbf2164a2722ae1b48"),
            "kind": .string("user_document"),
            "mime": .string("application/pdf"),
            "width": .number(612), "height": .number(792),
            "createdAt": .string("2026-08-26T22:30:20.926Z"),
            "category": .string("document"),
            "bytes": .number(48_000),
        ])
        precondition(docRef?.isDocument == true)
        precondition(docRef?.opensInline == false)
        precondition(docRef?.fileExtension == "pdf")
        precondition(docRef?.displayLabel == "Your file")

        // A legacy image ref omits `category` on purpose, so classification
        // must still fall back to the mime rather than defaulting to document.
        let legacyImage = GlassesAttachmentRef(object: [
            "id": .string("m_4b754cfbf2164a2722ae1b48"),
            "kind": .string("user_photo"),
            "mime": .string("image/jpeg"),
            "width": .number(472), "height": .number(1024),
            "createdAt": .string("2026-08-24T13:01:38.348Z"),
        ])
        precondition(legacyImage?.category == "image", "a ref without category must classify by mime")
        precondition(legacyImage?.opensInline == true, "an image still opens inline")
        precondition(legacyImage?.displayLabel == "Your image")

        // Widening the vocabulary must not have opened the door to anything.
        precondition(GlassesAttachmentRef(object: [
            "id": .string("m_4b754cfbf2164a2722ae1b48"),
            "kind": .string("executable"), "mime": .string("application/x-mach-binary"),
            "width": .number(1), "height": .number(1),
            "createdAt": .string("2026-08-24T13:01:38.348Z"),
        ]) == nil, "an unknown kind/mime must still be refused")

        // Slice 1: 239 independently addressed loose rows, including unicode names.
        let looseFixture: [HeldSampleRef] = (0..<239).compactMap { index in
            HeldSampleRef(.object(["sessionId": .string("meeting_1"), "chunkIndex": .number(Double(index)),
                "suggestion": .object(["name": .string("Brigitta Pólya"), "similarity": .number(0.68), "ownerCaution": .bool(index == 7)])]))
        }
        precondition(looseFixture.count == 239 && Set(looseFixture.map(\.id)).count == 239)
        precondition(looseFixture[7].suggestion?.name == "Brigitta Pólya" && looseFixture[7].suggestion?.ownerCaution == true)
        precondition(looseFixture[7] == HeldSampleRef(sessionId: "meeting_1", chunkIndex: 7), "a score refresh preserves sample identity")
        let triple: JSONValue = .object(["sessionId": .string("meeting_1"), "chunkIndex": .number(7), "position": .number(3)])
        precondition(HeldNamingPlayback(triple)?.chunkIndex == 7 && HeldNamingPlayback(triple)?.position == 3)
        precondition(HeldNamingPlayback(.object(["sessionId": .string("meeting_1"), "chunkIndex": .number(7), "position": .null])) == nil,
                     "null raw mapping must suppress Play")
        var previewFixture: [String: JSONValue] = ["kind": .string("preview"), "speaker": .string("Brigitta Pólya"),
            "previewHash": .string(String(repeating: "a", count: 64)), "expiresAt": .number(Date().addingTimeInterval(900).timeIntervalSince1970 * 1000),
            "owner": .bool(true), "requiresListening": .bool(true), "members": .array([.object(["sessionId": .string("meeting_1"), "chunkIndex": .number(7), "status": .string("no_transcript_position")])]),
            "meetings": .array([.object(["sessionId": .string("meeting_1"), "status": .string("ready"), "playback": .array([triple]), "namedChunks": .array([.number(3)]), "widerChunks": .array([.number(5), .number(6)]), "copies": .array([.object(["copy": .string("operations"), "status": .string("blocked"), "error": .string("read-only")])])])])]
        let naming = HeldNamingReceipt(previewFixture)
        precondition(naming.canApply && naming.owner && naming.requiresListening && naming.noTranscriptCount == 1)
        precondition(!naming.canApply(ownerAcknowledged: false, listened: true), "owner acknowledgment is mandatory")
        precondition(!naming.canApply(ownerAcknowledged: true, listened: false), "high-count listening is mandatory")
        precondition(naming.canApply(ownerAcknowledged: true, listened: true))
        precondition(naming.labelled == 3 && naming.members[0].chunkIndex == 7)
        precondition(naming.meetings[0].playback[0].position == 3 && naming.meetings[0].copySummaries[0].contains("read-only"))
        previewFixture["expiresAt"] = .number(1)
        precondition(!HeldNamingReceipt(previewFixture).canApply, "expired preview cannot arm Apply")
        previewFixture["expiresAt"] = .number(Date().addingTimeInterval(900).timeIntervalSince1970 * 1000)
        previewFixture["httpStatus"] = .number(409)
        precondition(!HeldNamingReceipt(previewFixture).canApply, "refused response cannot arm Apply")
        let failedCopy = HeldNamingMeeting(.object(["sessionId": .string("meeting_1"), "status": .string("failed"),
            "copies": .array([.object(["copy": .string("local"), "correctionRevision": .number(1)])]),
            "receipts": .array([.object(["copy": .string("local"), "status": .string("applied")]), .object(["copy": .string("operations"), "status": .string("failed"), "error": .string("read-only")])])]))
        precondition(failedCopy?.copySummaries == ["local: applied", "operations: failed — read-only"], "receipt outcomes must win over preview copy snapshots")
        var blockedFixture = previewFixture
        blockedFixture["httpStatus"] = .number(200)
        blockedFixture["members"] = .array([.object(["sessionId": .string("meeting_1"), "chunkIndex": .number(7), "status": .string("blocked")])])
        precondition(!HeldNamingReceipt(blockedFixture).canApply, "zero eligible samples must disable Apply")
        let undoReceipt = HeldNamingReceipt(["kind": .string("applied"), "batchId": .string("batch-1"), "undoHandle": .string("batch-1"), "deleted": .number(239)])
        precondition(undoReceipt.deleted == 239 && undoReceipt.undoHandle == "batch-1", "undo survives deletion of every held sample")
        let interrupted = HeldNamingBatch(.object(["batchId": .string("batch-2"), "speaker": .string("Brigitta Pólya"), "status": .string("interrupted")]))
        precondition(interrupted?.needsReview == true)
        let outcomeMembers: [JSONValue] = [
            .object(["sessionId": .string("meeting_1"), "chunkIndex": .number(7), "status": .string("no_transcript_position"), "enrollmentStatus": .string("enrolled"), "labelStatus": .string("no_transcript_position"), "audioStatus": .string("deleted"), "position": .null]),
            .object(["sessionId": .string("meeting_1"), "chunkIndex": .number(8), "status": .string("applied"), "enrollmentStatus": .string("represented"), "labelStatus": .string("labelled"), "audioStatus": .string("deleted"), "position": .number(3)]),
            .object(["sessionId": .string("meeting_2"), "chunkIndex": .number(4), "status": .string("failed"), "enrollmentStatus": .string("not_enrolled"), "labelStatus": .string("failed"), "audioStatus": .string("retained"), "position": .number(1), "reason": .string("Operations copy missing")])]
        let durableWire: [String: JSONValue] = ["kind": .string("applied"), "batchId": .string("batch-3"), "status": .string("partial"), "enrolled": .number(5), "profileEmbeddings": .number(40), "deleted": .number(2), "members": .array(outcomeMembers)]
        let durableNaming = HeldNamingReceipt(durableWire)
        precondition(durableNaming.profileEmbeddings == 40 && durableNaming.enrolled == 5, "retained profile count never adds enrollment at the cap")
        precondition(durableNaming.noTranscriptCount == 1 && durableNaming.memberOutcomes[0].enrollmentStatus == "enrolled")
        precondition(durableNaming.memberOutcomes[1].enrollmentStatus == "represented" && durableNaming.memberOutcomes[1].sample.chunkIndex == 8 && durableNaming.memberOutcomes[1].position == 3)
        precondition(durableNaming.memberOutcomes[2].audioStatus == "retained" && durableNaming.memberOutcomes[2].reason == "Operations copy missing")
        let durableHistory = HeldNamingBatch(.object(durableWire))
        precondition(durableHistory?.memberOutcomes.count == 3 && durableHistory?.profileEmbeddings == 40 && durableHistory?.needsReview == true)
        precondition(HeldNamingReceipt([:]).profileEmbeddings == nil, "missing retained count remains unknown")
        let legacyOutcome = HeldNamingMemberOutcome(.object(["sessionId": .string("m"), "chunkIndex": .number(1)]))
        precondition(legacyOutcome?.enrollmentStatus == "unknown" && legacyOutcome?.audioStatus == "unknown", "legacy receipts cannot claim enrollment or deletion")
        let undoWire = HeldNamingReceipt(["kind": .string("undone"), "partial": .bool(true), "meetings": .array([
            .object(["sessionId": .string("m"), "status": .string("reverted"), "labelled": .number(8)]),
            .object(["sessionId": .string("n"), "status": .string("applied"), "labelled": .number(4), "error": .string("Later batch touched positions")])])])
        precondition(undoWire.restoredSegments == 8 && undoWire.labelled == 4 && undoWire.partial, "partial Undo separates restored and remaining labels")
        print("COS Control: held naming 239-row, playback, preview, partial-copy and undo contracts passed")

        // 0.5.227: meeting audio watch rows, and one notification per drop. 0.5.228: delayed, pause reasons, start times, resolved.
        let audioStopped = MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("stopped"), "alert": .bool(true),
            "silenceSeconds": .number(125), "heartbeatAgeSeconds": .number(4), "lastChunkAt": .string("2026-09-14T15:24:06Z")]))
        precondition(audioStopped?.alert == true && audioStopped?.rowValue == "Stopped 2 min ago" && audioStopped?.heartbeatAgeSeconds == 4
            && audioStopped?.lastChunkAt != nil, "a stopped row decodes and reads in minutes")
        precondition(audioStopped?.notificationTitle == "Meeting audio stopped reaching your Mac"
            && audioStopped?.notificationBody == "No audio from your phone for 2 min. Unlock your phone and open COS to reconnect.")
        precondition(audioStopped?.notificationSubtitle == nil && audioStopped?.rowLabel(amongLive: 2) == "Meeting audio",
            "a row without a start time has no subtitle and a plain label")
        precondition(audioStopped?.panelCaption.hasPrefix("No audio has reached this Mac since ") == true && audioStopped?.panelCaption.contains("the last chunk") == false,
            "a stopped caption names the last chunk's time")
        let audioStarted = MeetingAudioWatch(.object(["sessionId": .string("m3"), "state": .string("stopped"), "alert": .bool(true), "silenceSeconds": .number(70),
            "startedAt": .string("2026-09-14T15:02:00Z")]))
        precondition(audioStarted?.notificationSubtitle?.hasPrefix("Meeting started ") == true
            && audioStarted?.rowLabel(amongLive: 1) == "Meeting audio" && audioStarted?.rowLabel(amongLive: 2).hasPrefix("Meeting audio, ") == true,
            "a start time tells two live meetings apart, in the notification and in the panel")
        let audioPaused = MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("paused"), "alert": .bool(true), "silenceSeconds": .number(61)]))
        precondition(audioPaused?.rowValue == "Paused on phone 1 min" && audioPaused?.notificationTitle == "Meeting audio paused on your phone")
        precondition(audioPaused?.notificationBody == "Your phone paused the recording 1 min ago. Open COS on your phone."
            && audioPaused?.panelCaption == "The phone paused recording. Open COS on the phone.", "a pause with no reason does not blame storage")
        func pausedFor(_ reason: String) -> MeetingAudioWatch? {
            MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("paused"), "alert": .bool(true), "silenceSeconds": .number(61), "pauseReason": .string(reason)]))
        }
        for reason in ["budget", "overflow", "quota"] {
            precondition(pausedFor(reason)?.notificationBody == "Phone storage paused the recording 1 min ago. Open COS on your phone."
                && pausedFor(reason)?.panelCaption == "The phone paused recording to protect its storage. Open COS on the phone.", "a \(reason) pause reads as storage")
        }
        for reason in ["failed", "permanent"] {
            precondition(pausedFor(reason)?.notificationBody == "A storage error on your phone paused the recording 1 min ago. Open COS on your phone."
                && pausedFor(reason)?.panelCaption == "A storage error on the phone paused recording. Open COS on the phone.", "a \(reason) pause reads as a storage error")
        }
        precondition(pausedFor("sealing")?.notificationBody == "Your phone paused the recording 1 min ago. Open COS on your phone.", "any other pause reads as a plain pause")
        let audioDelayed = MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("delayed"), "alert": .bool(false), "silenceSeconds": .number(90)]))
        precondition(audioDelayed?.rowValue == "Phone catching up" && audioDelayed?.alert == false, "a growing upload queue reads as catching up, not an alert")
        precondition(MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("delayed")]))?.alert == false
            && MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("stopped")]))?.alert == true,
            "a row without the alert key alerts only for stopped and paused")
        let audioReaching = MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("reaching"), "alert": .bool(false), "silenceSeconds": .number(3)]))
        precondition(audioReaching?.rowValue == "Reaching this Mac" && audioReaching?.alert == false)
        precondition(MeetingAudioWatch(.object(["state": .string("stopped")])) == nil, "a row without a session id is dropped")
        var audioLedger = MeetingAudioAlertLedger()
        precondition(audioLedger.update([audioStopped!]).post.count == 1, "the first stopped check notifies")
        precondition(audioLedger.update([audioStopped!]).post.isEmpty, "the same drop notifies once")
        precondition(audioLedger.update([audioPaused!]).post.count == 1, "a change to paused notifies")
        let audioBack = audioLedger.update([audioReaching!])
        precondition(audioBack.post.isEmpty && audioBack.resolved == ["m1"], "audio reaching the Mac again posts nothing and takes the notification down")
        precondition(audioLedger.update([audioReaching!]).resolved.isEmpty, "a meeting with nothing delivered has nothing to take down")
        precondition(audioLedger.update([audioStopped!]).post.count == 1, "a later drop in the same meeting notifies again")
        precondition(audioLedger.update([]).post.isEmpty && audioLedger.notified.isEmpty, "a meeting that is no longer live is forgotten")
        var audioRearm = MeetingAudioAlertLedger()
        precondition(audioRearm.update([audioStopped!]).post.count == 1
            && audioRearm.update([audioReaching!]).post.isEmpty
            && audioRearm.update([audioStopped!]).post.count == 1,
            "a drop, audio reaching the Mac again, then the same kind of drop notifies twice")
        let audioQuiet = MeetingAudioWatch(.object(["sessionId": .string("m1"), "state": .string("phone_quiet"), "alert": .bool(false), "silenceSeconds": .number(200)]))
        var audioGap = MeetingAudioAlertLedger()
        precondition(audioGap.update([audioStopped!]).post.count == 1
            && audioGap.update([audioQuiet!]) == MeetingAudioAlertUpdate()
            && audioGap.update([audioDelayed!]) == MeetingAudioAlertUpdate()
            && audioGap.update([audioStopped!]).post.isEmpty,
            "a locked phone's heartbeat gap or a catch-up in the middle of one drop never notifies twice")
        precondition(audioLedger.update([audioQuiet!]).post.isEmpty && audioQuiet?.rowValue == "No word from phone 3 min", "a quiet phone never notifies")
        precondition(MeetingAudioWatch.minutes(90) == "2 min" && MeetingAudioWatch.minutes(89) == "1 min" && MeetingAudioWatch.minutes(10) == "1 min",
            "minutes round to the nearest minute and never read 0")
        print("COS Control: meeting audio watch rows and one notification per drop passed")

        checkImportAndMergeDecoders()
        print("COS Control: Swift attachment parsing and owned-image decoding passed")
    }

    // MARK: - Import and merge meetings (0.5.230, server 6.47.0)

    /// The five `librarySource` values, decoded by every decoder that carries one.
    ///
    /// EXECUTED, not grepped. Each of these decoders defaults its fields, so a
    /// dropped or mistyped one surfaces as an empty string or a silent `true`
    /// rather than as an error — exactly the failure `meetingRowFields` had before
    /// it was extracted and tested.
    private static let librarySources = ["cos_operations", "direct_library", "standalone_recordings", "imported", "blended"]

    private static func libraryRow(
        _ source: String, derivedKind: String? = nil, sessionId: String = "meeting_1789_abc",
        pieceIndex: Int? = nil, extra: [String: JSONValue] = [:]
    ) -> [String: JSONValue] {
        var row: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "title": .string("Quilt weekly"),
            "date": .string("2026-09-10"),
            "time": .string("14:30"),
            "domain": .string(source == "imported" || source == "blended" ? "imported" : "quilt"),
            "month": .string("2026-09"),
            "filename": .string("2026-09-10_merged_0123456789abcdef.md"),
            "recordId": .string("blended:0123456789abcdef"),
            "librarySource": .string(source),
            // EVERY ROW HERE IS IMMUTABLE. `mutable` defaults to true, so a decoder
            // that dropped it would read as correctable and the panel would offer
            // an action the server refuses.
            "mutable": .bool(false),
            "source": .string("G2 Glasses + Fireflies"),
            "originDomain": .string("quilt"),
        ]
        if let derivedKind {
            row["derivedKind"] = .string(derivedKind)
            row["actionId"] = .string("a_0123456789abcdef")
        }
        if let pieceIndex {
            row["pieceIndex"] = .number(Double(pieceIndex))
            row["sourceSessionId"] = .string("meeting_1789_abc")
        }
        row["g2SessionIds"] = .array([.string("meeting_1789_abc"), .string("meeting_1790_def")])
        for (key, value) in extra { row[key] = value }
        return row
    }

    private static func checkImportAndMergeDecoders() {
        for source in librarySources {
            let object = JSONValue.object(libraryRow(source, derivedKind: source == "blended" ? "merge" : nil))
            guard let reviewable = ReviewableMeeting(object) else { preconditionFailure("ReviewableMeeting refused \(source)") }
            precondition(reviewable.librarySource == source, "ReviewableMeeting lost librarySource \(source)")
            precondition(reviewable.mutable == false, "ReviewableMeeting must not default an immutable row to correctable (\(source))")
            precondition(reviewable.originDomain == "quilt", "ReviewableMeeting lost originDomain (\(source))")

            guard let library = LibraryMeeting(object) else { preconditionFailure("LibraryMeeting refused \(source)") }
            precondition(library.librarySource == source, "LibraryMeeting lost librarySource \(source)")
            precondition(library.mutable == false, "LibraryMeeting must not default an immutable row to correctable (\(source))")
            precondition(library.g2SessionIds.count == 2, "LibraryMeeting lost the captures a merged record holds (\(source))")

            var hitRow = libraryRow(source, derivedKind: source == "blended" ? "merge" : nil)
            hitRow["snippet"] = .string("budget")
            hitRow["match"] = .string("both")
            guard let hit = LibrarySearchHit(.object(hitRow)) else { preconditionFailure("LibrarySearchHit refused \(source)") }
            precondition(hit.meeting.librarySource == source, "LibrarySearchHit lost librarySource \(source)")
            precondition(hit.meeting.mutable == false, "LibrarySearchHit lost mutable (\(source))")

            var detailRow = libraryRow(source, derivedKind: source == "blended" ? "merge" : nil)
            detailRow["summary"] = .string("We agreed the plan.")
            detailRow["sources"] = .array([
                .object(["kind": .string("g2"), "id": .string("meeting_1789_abc"), "recordId": .string("standalone:meeting_1789_abc")]),
                .object(["kind": .string("fireflies"), "id": .string("01K4EXAMPLE"), "recordId": .string("imported:fireflies:0123456789abcdef")]),
            ])
            guard let detail = LibraryMeetingDetail(.object(detailRow)) else { preconditionFailure("LibraryMeetingDetail refused \(source)") }
            precondition(detail.librarySource == source, "LibraryMeetingDetail lost librarySource \(source)")
            precondition(detail.mutable == false, "LibraryMeetingDetail lost mutable (\(source))")
            precondition(detail.sources.count == 2, "a merged detail must keep every source reachable (\(source))")

            guard let review = SpeakerReview(.object([
                "sessionId": .string("meeting_1789_abc"),
                "source": .string(source),
                "mutable": .bool(false),
                "recordId": .string("standalone:meeting_1789_abc"),
                "blendedRecordId": .string("blended:0123456789abcdef"),
                "voices": .array([]),
                "timeline": .array([]),
            ])) else { preconditionFailure("SpeakerReview refused \(source)") }
            precondition(review.librarySource == source, "SpeakerReview lost librarySource \(source)")
            precondition(review.mutable == false, "SpeakerReview lost mutable (\(source))")
            precondition(review.blendedRecordId == "blended:0123456789abcdef", "SpeakerReview lost blendedRecordId (\(source))")
        }

        // A row that says nothing about being derived IS NOT DERIVED. An optional
        // is the difference between "the server did not claim this" and a claim.
        let plain = LibraryMeeting(.object([
            "sessionId": .string("meeting_1"), "title": .string("T"), "month": .string("2026-09"),
            "filename": .string("a.md"), "domain": .string("quilt"),
        ]))
        precondition(plain?.derivedKind == nil && plain?.isDerived == false, "a plain row must not read as derived")
        precondition(plain?.mutable == true, "a row from an older server stays correctable")
        precondition(plain?.canReviewVoices == true, "a plain capture keeps Review voices")

        // THE MUTABLE GUARD, as behaviour.
        //
        // EACH TERM IS TESTED WHERE IT DECIDES. An import and a split piece both
        // arrive with no sessionId today, so a fixture built that way is answered
        // by `!sessionId.isEmpty` alone and the other two terms are never reached
        // — which is exactly what the mutation gate found. These fixtures carry a
        // sessionId, which is the case the kind terms exist for: a server that
        // sends one anyway must not make a read-only record correctable.
        let imported = LibraryMeeting(.object(libraryRow("imported", sessionId: "")))
        precondition(imported?.canReviewVoices == false, "an imported meeting has no audio, so it never offers Review voices")
        let importedWithSession = LibraryMeeting(.object(libraryRow("imported", sessionId: "meeting_1789_abc")))
        precondition(importedWithSession?.isImported == true, "an imported row knows which library it came from")
        precondition(importedWithSession?.canReviewVoices == false,
                     "an imported meeting stays read-only even if a session id arrives on its row")
        let piece = LibraryMeeting(.object(libraryRow("blended", derivedKind: "split", sessionId: "", pieceIndex: 2)))
        precondition(piece?.isSplitPiece == true && piece?.pieceIndex == 2, "a split piece knows which piece it is")
        precondition(piece?.canReviewVoices == false, "a split piece is a span, not a capture")
        let pieceWithSession = LibraryMeeting(.object(libraryRow("blended", derivedKind: "split",
                                                                sessionId: "meeting_1789_abc", pieceIndex: 2)))
        precondition(pieceWithSession?.canReviewVoices == false,
                     "a split piece is a span even if a session id arrives on its row; two pieces would share one capture")
        let merged = LibraryMeeting(.object(libraryRow("blended", derivedKind: "merge")))
        precondition(merged?.isMerged == true, "a merged row knows it is merged")
        precondition(merged?.canReviewVoices == true,
                     "a merged row's session is a real capture with real audio, and relabelling it is how its profile gets better")
        precondition(merged?.domainLabel == "Quilt",
                     "an imported row shows where the meeting came from, not the routing word")

        // IDENTITY IS recordId. Two pieces of one recording share a source session
        // and would collapse onto each other under a session key.
        var secondRow = libraryRow("blended", derivedKind: "split", sessionId: "", pieceIndex: 3)
        secondRow["recordId"] = .string("blended:fedcba9876543210")
        let second = LibraryMeeting(.object(secondRow))
        precondition(piece?.id != second?.id, "two pieces of one recording must not share an identity")

        // Route absence is a state with copy, not a failure.
        let absentImport = MeetingImportState(["routeState": .string("route_absent")])
        precondition(absentImport.routeAbsent, "a 404 answer is route_absent")
        precondition(absentImport.headline == "Update the COS server to 6.47.0", "route_absent names the version to update to")
        precondition(!absentImport.guidance.isEmpty, "every state has a second line saying what to do")
        let absentEngine = MeetingEngineStatus(["routeState": .string("route_absent")])
        precondition(absentEngine.routeAbsent && absentEngine.modeLine.contains("6.47.0"), "the engine row says the same thing")
        let absentKey = FirefliesKeyState(["routeState": .string("route_absent")])
        precondition(absentKey.routeAbsent && absentKey.summary.contains("6.47.0"), "so does the key row")

        // TWO STATES, TWO KEYS. `routeState` is the helper's verdict about the
        // route; `state` is the importer's own run state. One key for both is how
        // a 6.46.x server would have read as an importer that is merely idle.
        let running = MeetingImportState([
            "routeState": .string("ready"), "state": .string("running"), "mode": .string("imports"),
            "running": .bool(true), "keyConfigured": .bool(true), "planCap": .string("pro"),
            "windowDays": .number(90),
            "counts": .object(["imported": .number(12), "vendorSeen": .number(40), "retryable": .number(2)]),
            "budget": .object(["calls": .number(30), "cap": .number(500), "remaining": .number(470)]),
        ])
        precondition(running.state == "running" && !running.routeAbsent, "the importer's own state survives the route state")
        precondition(running.headline.contains("Bringing in"), "a running import says so")
        precondition(running.budgetLine == "30 of 500 Fireflies calls used today. 470 left.", "the budget line counts calls against the plan cap")
        precondition(running.windowDays == 90 && running.planCap == "pro", "the window and the plan survive")

        let business = MeetingImportState(["routeState": .string("ready"), "budget": .object(["calls": .number(9)])])
        precondition(business.budgetCap == nil && business.budgetLine.contains("no daily call limit"),
                     "a Business plan has no cap, and nil must not read as a cap of zero")

        // THE WINDOWS AND THE PLAN CAPS ARE THE SERVER'S. Control restates them
        // only as the fallback for a server that does not send them, and builds
        // its sentence from whichever list is in force. A cap typed into the copy
        // is the thing that goes stale without a word.
        // THE CONSTANT ITSELF. `running` is bound to windowDays 90, and the
        // "a picker must hold its bound value" repair puts 90 back into any list
        // missing it — so shortening the fallback to [7, 30] left this assertion
        // passing on a repaired list (QA round 1). Pin the list, then the use.
        precondition(MeetingImportState.fallbackWindowOptions == [7, 30, 90],
                     "the fallback window list must match IMPORT_WINDOW_DAYS in server/lib/meeting-import.ts")
        precondition(MeetingImportState(["routeState": .string("ready")]).windowOptions == [7, 30, 90],
                     "a status with no window list and no unusual binding falls back to exactly those three")
        precondition(running.windowOptions == [7, 30, 90],
                     "no window list from the server falls back to the three IMPORT_WINDOW_DAYS holds")
        precondition(running.planCapLine == "Your plan sets how many calls a day COS may make. "
                     + "Free is 50, Pro is 500, Business has no limit.",
                     "the fallback caps render the sentence FIREFLIES_PLAN_CAPS describes")
        let served = MeetingImportState([
            "routeState": .string("ready"), "planCap": .string("team"), "windowDays": .number(14),
            "windowOptions": .array([.number(14), .number(60)]),
            "planCaps": .array([
                .object(["id": .string("team"), "label": .string("Team"), "calls": .number(1_000)]),
                .object(["id": .string("enterprise"), "label": .string("Enterprise")]),
            ]),
        ])
        precondition(served.windowOptions == [14, 60], "a server that names its windows wins over the fallback")
        precondition(served.planCapLine.contains("Team is 1000") && served.planCapLine.contains("Enterprise has no limit"),
                     "a server that names its plans wins over the fallback, uncapped plans included")
        precondition(served.planCaps.contains { $0.id == "team" }, "the bound plan is always in its own picker")
        // A picker that does not hold its bound value renders empty, and a person
        // cannot get back to what they had.
        let strayBindings = MeetingImportState([
            "routeState": .string("ready"), "planCap": .string("legacy"), "windowDays": .number(45),
            "windowOptions": .array([.number(7), .number(30)]),
            "planCaps": .array([.object(["id": .string("free"), "label": .string("Free"), "calls": .number(50)])]),
        ])
        precondition(strayBindings.windowOptions == [7, 30, 45], "an unlisted window joins its own picker, in order")
        precondition(strayBindings.planCaps.contains { $0.id == "legacy" }, "an unlisted plan joins its own picker")

        let refusedPipeline = MeetingImportState([
            "routeState": .string("ready"), "state": .string("refused_pipeline"), "mode": .string("advise"),
        ])
        precondition(refusedPipeline.headline == "Your COS pipeline already brings in Fireflies meetings.",
                     "a pipeline Mac reads the exact sentence the plan specifies")
        precondition(!refusedPipeline.importsHere, "advise mode does not import here")
        for state in ["invalid_key", "rate_limited", "vendor_down", "unreachable", "write_unlisted", "partial", "ok", "idle"] {
            let row = MeetingImportState(["routeState": .string("ready"), "state": .string(state)])
            precondition(!row.headline.isEmpty && !row.guidance.isEmpty, "importer state \(state) has copy on both lines")
        }

        // Suggestions: the evidence, the sides, and the labels that differ by mode.
        let suggestion = MeetingSuggestion(.object([
            "id": .string("s_0123456789abcdef"), "kind": .string("would_merge"),
            "suggestionState": .string("open"), "k1": .number(41), "k2": .number(3),
            "at": .string("2026-09-14T10:00:00.000Z"),
            "sides": .array([
                .object(["kind": .string("fireflies"), "id": .string("01K4EXAMPLE"), "resolved": .bool(false)]),
                .object(["kind": .string("g2"), "id": .string("meeting_1789_abc"), "resolved": .bool(true),
                         "title": .string("Quilt weekly"), "date": .string("2026-09-10"), "time": .string("14:30"),
                         "duration": .string("47 minutes"), "source": .string("G2 Glasses")]),
            ]),
        ]))
        precondition(suggestion?.evidenceLine == "Shares 41 phrases", "the evidence is stated in the unit the engine counted")
        precondition(suggestion?.isWouldMerge == true && suggestion?.headline == "Would merge automatically",
                     "an advise-mode row says COS would have done this on its own")
        precondition(suggestion?.sides.last?.line == "2026-09-10 · 14:30 · 47 minutes · G2 Glasses",
                     "a resolved side shows start, length and source")
        // THE SERVER SENDS A STORE NAME, not a word. `imported`, `cos_operations`
        // and `standalone_recordings` are what SuggestionSide carries, and putting
        // one of those in front of a person is the machine talking to itself.
        for (token, word) in [("imported", "Brought in from Fireflies"),
                              ("cos_operations", "In your meetings tree"),
                              ("standalone_recordings", "Recorded on this Mac")] {
            let side = MeetingSuggestion(.object([
                "id": .string("s_3"), "sides": .array([
                    .object(["kind": .string("g2"), "id": .string("x"), "resolved": .bool(true),
                             "date": .string("2026-09-10"), "source": .string(token)]),
                ]),
            ]))?.sides.first
            precondition(side?.sourceLabel == word, "the \(token) store reads as \(word)")
            precondition(side?.line == "2026-09-10 · \(word)", "and the row shows the word, not the token")
        }
        precondition(MeetingSuggestion(.object([
            "id": .string("s_4"), "sides": .array([
                .object(["kind": .string("g2"), "id": .string("x"), "resolved": .bool(true),
                         "source": .string("some_new_store")]),
            ]),
        ]))?.sides.first?.sourceLabel == "some_new_store",
        "a store COS has no word for reads as itself rather than vanishing")
        precondition(suggestion?.sides.first?.displayTitle.contains("Fireflies meeting") == true,
                     "an unresolved side is named by its kind and a short id")
        // THE CAPTION IS PER SIDE. 0.5.230 put one sentence on the pane's header
        // and it spoke for every row, resolved or not.
        precondition(suggestion?.sides.first?.unresolvedNote == "Not in the library",
                     "a side the server could not place says so, on that side")
        precondition(suggestion?.sides.last?.unresolvedNote == nil,
                     "a resolved side carries no caption at all")
        precondition(suggestion?.sides.first?.line.contains("Not in the library") == false,
                     "the caption is its own line, not smuggled into the detail line")
        // A side with nothing to describe has an EMPTY detail line, and the row
        // leaves it out: its title already reads "Fireflies meeting 01K4EXAMPLE",
        // and a fallback here printed that same string twice, one under the other.
        precondition(suggestion?.sides.first?.line == "",
                     "an unresolved side has no detail line to render")
        precondition(suggestion?.sides.first?.displayTitle.contains("01K4EXAMPLE") == true,
                     "and its title is where the id is shown, once")
        let bareResolved = MeetingSuggestion(.object([
            "id": .string("s_2"), "sides": .array([
                .object(["kind": .string("g2"), "id": .string("meeting_1789_abc"), "resolved": .bool(true),
                         "date": .string("2026-09-10")]),
            ]),
        ]))
        precondition(bareResolved?.sides.first?.line == "2026-09-10",
                     "a side describes itself with whatever fields it has, and joins nothing it does not")
        let split = MeetingSuggestion(.object([
            "id": .string("s_1"), "kind": .string("split"), "spans": .number(3), "sides": .array([]),
        ]))
        precondition(split?.isSplit == true && split?.headline == "Split from a longer recording",
                     "a split suggestion says what it would do")
        precondition(split?.evidenceLine == "3 spans of one long recording", "a split states its spans, not a phrase count")
        precondition(MeetingSuggestion(.object(["kind": .string("merge")])) == nil, "a suggestion with no id is dropped")

        // Actions: what COS did, and whether COS may undo it.
        let auto = MergeAction(.object([
            "id": .string("a_0123456789abcdef"), "kind": .string("merge"), "tier": .string("auto"),
            "actionState": .string("applied"), "mode": .string("apply"),
            "outputs": .array([.string("quilt/meetings/2026-09/x.md")]),
            "sessionIds": .array([.string("meeting_1789_abc")]),
            "firefliesIds": .array([.string("01K4EXAMPLE")]),
            "at": .string("2026-09-14T10:00:00.000Z"),
        ]))
        precondition(auto?.headline == "Merged automatically: G2 + Fireflies", "an automatic merge says so")
        precondition(auto?.isRevertible == true, "an applied merge COS made can be undone")
        precondition(auto?.diagnostics.contains("action a_0123456789abcdef") == true, "diagnostics name the action")
        precondition(auto?.diagnostics.contains("g2 meeting_1789_abc") == true, "diagnostics name the inputs")
        let accepted = MergeAction(.object([
            "id": .string("a_1"), "tier": .string("accepted_suggestion"), "actionState": .string("applied"),
        ]))
        precondition(accepted?.headline == "Merged from your suggestion", "a merge a person asked for says so")
        // A PIPELINE MERGE FROM BEFORE THE ENGINE IS NOT COS'S TO UNDO.
        let legacy = MergeAction(.object([
            "id": .string("a_2"), "tier": .string("legacy_applied"), "actionState": .string("applied"),
            "legacyParentPath": .string("quilt/meetings/2026-08/y.md"),
        ]))
        precondition(legacy?.isLegacy == true && legacy?.isRevertible == false,
                     "COS never offers to undo a merge your pipeline made")
        precondition(legacy?.headline == "Merged by your COS pipeline", "and it says who made it")
        let failed = MergeAction(.object([
            "id": .string("a_3"), "actionState": .string("failed"), "error": .string("result_unreadable"),
        ]))
        precondition(failed?.isFailed == true && failed?.stateLine.contains("result_unreadable") == true,
                     "a failed apply names its error where a person can read it")
        precondition(MergeAction(.object(["kind": .string("merge")])) == nil, "an action with no id is dropped")

        // A FAILED REVERT IS NOT A FAILED MERGE. Without the direction, "This
        // merge did not finish" sat on a row whose undo failed, and Retry read as
        // "try the merge again" — the opposite of what was asked for.
        // THE SERVER DOES NOT DERIVE THIS, and says why: a retryable failure sends
        // an action back to a waiting state, so reading the direction out of the
        // state turned the retry of an undo into a redo. Control's fallback is
        // display-only and covers only the two states nothing but an undo makes.
        precondition(failed?.direction == "apply" && failed?.isUndoing == false,
                     "a legacy FAILED row stays an apply; that is the ambiguous case, and guessing it "
                     + "wrong is the redo bug in reverse")
        precondition(MergeAction(.object(["id": .string("a_6"), "actionState": .string("revert_pending")]))?.direction == "revert",
                     "a legacy revert_pending row can only have been an undo")
        precondition(MergeAction(.object(["id": .string("a_7"), "actionState": .string("reverted")]))?.direction == "revert",
                     "and so can a legacy reverted one")
        precondition(MergeAction(.object(["id": .string("a_8"), "actionState": .string("revert_pending"),
                                          "direction": .string("apply")]))?.direction == "apply",
                     "a direction the server DID send always wins over the fallback")
        precondition(failed?.stateLine.hasPrefix("This merge did not finish") == true
                     && failed?.retryLabel == "Try the merge again",
                     "a failed apply keeps its own words")
        let failedUndo = MergeAction(.object([
            "id": .string("a_4"), "actionState": .string("failed"), "direction": .string("revert"),
            "error": .string("sync_lock"),
        ]))
        precondition(failedUndo?.isUndoing == true && failedUndo?.stateLine == "Undo failed: sync_lock",
                     "a failed undo says Undo failed, and names why")
        precondition(failedUndo?.retryLabel == "Try the undo again", "and its button offers the undo, not the merge")
        precondition(failedUndo?.diagnostics.contains("direction revert") == true,
                     "diagnostics carry the direction, so a bug report cannot lose it")
        // EVERY FIELD, including the falsy ones. `code 0` with `timedOut true` is
        // a timeout kill; `code 1` is a non-zero exit; a `spawnError` is a failed
        // fork. A block that prints only what is truthy cannot tell them apart.
        let timedOut = MergeAction(.object([
            "id": .string("a_9"), "actionState": .string("failed"), "direction": .string("apply"),
            "diagnostics": .object(["code": .number(0), "signal": .string("SIGTERM"),
                                    "timedOut": .bool(true), "elapsedMs": .number(60_000),
                                    "stderr": .string("")]),
        ]))
        precondition(timedOut?.diagnosticLines == ["code 0", "signal SIGTERM", "timedOut true", "elapsedMs 60000"],
                     "a timeout kill keeps its zero exit code, which is the field that makes it one")
        precondition(timedOut?.diagnostics.contains("timedOut true") == true,
                     "and Copy diagnostics carries the block, not just the summary line")
        precondition(MergeAction(.object([
            "id": .string("a_10"), "actionState": .string("failed"),
            "diagnostics": .object(["code": .number(1), "spawnError": .string("ENOENT"),
                                    "stderr": .string("boom")]),
        ]))?.diagnosticLines == ["code 1", "spawnError ENOENT", "stderr boom"],
        "a failed fork and its stderr both survive, in that order")
        precondition(auto?.diagnosticLines.isEmpty == true,
                     "an action that did not fail carries no spawn detail at all")
        // A DEFERRED UNDO IS RECOVERABLE FROM THE UI. The server parks one behind
        // the sync lock, and before 6.47.0's retry route nothing re-drove it until
        // the server restarted: the row sat there with no affordance anywhere.
        let parked = MergeAction(.object([
            "id": .string("a_5"), "actionState": .string("revert_pending"), "direction": .string("revert"),
        ]))
        precondition(parked?.stateLine == "Undo waiting for the meeting sync",
                     "a parked undo says it is waiting, never that it is running")
        precondition(parked?.isRetryable == true && parked?.retryLabel == "Check on it",
                     "and it carries a button, worded for what the server will actually answer: "
                     + "a retry on anything but a failure comes back \"already queued\"")
        precondition(failedUndo?.isRetryable == true && auto?.isRetryable == false,
                     "Retry is offered for a failure or a parked undo, and for nothing that is simply applied")

        // The two-call Undo.
        let preview = MergeRevertPreview([
            "previewHash": .string(String(repeating: "a", count: 64)),
            "outputs": .array([.string("x.md"), .string("y.md")]),
            "editedOutputs": .array([.string("y.md")]),
            "missingOutputs": .array([]),
        ], actionId: "a_0123456789abcdef")
        precondition(preview?.previewHash.count == 64, "the preview carries the hash the confirm must send back")
        precondition(preview?.summary == "Removes 2 merged records.", "the preview says what it removes, in files")
        precondition(preview?.caution?.contains("copied aside, not lost") == true,
                     "an edited record is copied aside, and the preview says so before the second click")
        precondition(preview?.isAll == false, "a single-action preview is not a revert-all")
        let previewAll = MergeRevertPreview([
            "previewHash": .string(String(repeating: "b", count: 64)),
            "actions": .array([.string("a_1"), .string("a_2"), .string("a_3")]),
        ], actionId: "")
        precondition(previewAll?.isAll == true && previewAll?.summary == "Undo 3 merges.", "revert-all counts actions, not files")
        precondition(previewAll?.caution == nil, "a preview with nothing to warn about warns about nothing")
        precondition(MergeRevertPreview(["outputs": .array([])], actionId: "a_1") == nil,
                     "a preview with no hash is not a preview; the confirm has nothing to send back")

        // The engine row, and the one disagreement a person cannot see.
        let mismatch = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("apply"), "isPipelineMac": .bool(true),
            "pipelineSees": .object(["mode": .string("advise"), "active": .bool(false), "appliedActions": .number(0)]),
            "mismatch": .bool(true),
            "counts": .object(["auto": .number(4), "suggested": .number(2), "none": .number(1),
                               "reverted": .number(0), "pending": .number(0), "failed": .number(1)]),
            "firstRun": .object(["scanned": .number(198), "auto": .number(161), "wouldMerge": .number(0),
                                 "suggested": .number(21), "alreadyMerged": .number(0),
                                 "startedAt": .string("2026-09-14T09:00:00.000Z"),
                                 "completedAt": .string("2026-09-14T09:12:00.000Z")]),
            "lastRun": .object(["at": .string("2026-09-14T10:00:00.000Z"), "trigger": .string("tick")]),
        ])
        precondition(mismatch.mode == .apply && mismatch.isPipelineMac, "a pipeline Mac in apply mode reads as one")
        // THE SENTENCE NAMES BOTH SIDES. "still reads advise" describes half of a
        // disagreement, and leaves the reader to guess the other half.
        precondition(mismatch.mismatchWarning?.contains("server is on apply") == true
                     && mismatch.mismatchWarning?.contains("pipeline reads advise") == true,
                     "a disagreement names what each side reads, because nothing else can see it")
        precondition(mismatch.mismatchWarning?.contains("refresh this") == true,
                     "and it points at the refresh that settles it")
        // UNDO ALL COUNTS APPLIED MERGES, NEVER OPEN SUGGESTIONS (QA round 2
        // blocker 5). This line used to assert 6 here, the sum auto 4 +
        // suggested 2, so the contract test pinned the bug: two open suggestions
        // counted as merges to undo.
        precondition(mismatch.appliedMergeCount == 4,
                     "a server with no counts.applied falls back to auto; its 2 open suggestions are not merges")
        let freshMac = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"), "isPipelineMac": .bool(true),
            "counts": .object(["auto": .number(0), "suggested": .number(21), "reverted": .number(0)]),
        ])
        precondition(freshMac.appliedMergeCount == 0 && !freshMac.mergesRemainApplied,
                     "a fresh Mac with 21 open suggestions and nothing applied offers no Undo all merges")
        precondition(MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("apply"),
            "counts": .object(["auto": .number(2), "suggested": .number(21), "applied": .number(5)]),
        ]).appliedMergeCount == 5,
        "counts.applied is every merge Undo all would remove (auto or accepted, never legacy), and wins over auto")
        precondition(MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("apply"),
            "counts": .object(["auto": .number(3), "suggested": .number(4), "applied": .number(0)]),
        ]).appliedMergeCount == 0,
        "a served applied of zero is zero, not a reason to fall back to auto")
        precondition(mismatch.firstRunLine?.contains("198 recordings read") == true, "the first look reports what it scanned")
        precondition(mismatch.firstRunCompleted && !mismatch.firstRunInProgress, "a finished first look is not still running")
        precondition(mismatch.lastRunLine == "Last run 2026-09-14T10:00:00.000Z · tick", "the last run says when and why")
        precondition(mismatch.suggested == 2, "the open-suggestion count is what the doorway shows")

        // NOT KNOWN IS NOT DISAGREES.
        let unknown = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"), "isPipelineMac": .bool(true), "mismatch": .bool(false),
        ])
        precondition(unknown.pipelineSeesMode == nil && unknown.mismatchWarning == nil,
                     "a pipeline that could not be asked is not a pipeline that disagrees")
        // The FIELD, not only the sentence it feeds: mismatchWarning also requires
        // pipelineSeesMode, so a fixture with no pipelineSees never reaches the
        // decode of `mismatch` at all (found by the mutation gate).
        precondition(unknown.mismatch == false, "an absent mismatch must decode false, never true")
        precondition(MeetingEngineStatus(["routeState": .string("ready"), "mismatch": .bool(true),
                                          "pipelineSees": .object(["mode": .string("advise"), "active": .bool(false),
                                                                   "appliedActions": .number(0)])]).mismatch,
                     "a reported mismatch decodes true")
        precondition(unknown.modeLine.contains("does not change your pipeline"),
                     "advise mode says plainly that it writes nothing")
        precondition(MeetingEngineStatus(["routeState": .string("ready"), "mode": .string("imports")]).mode == .imports,
                     "a Mac with no pipeline is in imports mode")
        precondition(MeetingEngineMode.imports.switchTitle == nil, "imports is not a mode anyone chose or can leave")

        // AN UNREAD MODE IS NIL, NEVER imports. 0.5.230 defaulted it, so a failed
        // status load on a pipeline Mac in advise mode rendered the imports
        // surface: "Merge", on a screen where agreeing writes nothing.
        let noMode = MeetingEngineStatus(["routeState": .string("ready"), "isPipelineMac": .bool(true)])
        precondition(noMode.mode == nil && !noMode.modeKnown, "a body with no mode leaves the mode unknown")
        precondition(noMode.mode != .imports, "and an unknown mode is not imports mode")
        precondition(noMode.modeLine.contains("could not say"), "the row says the mode is unknown rather than guessing one")
        precondition(MeetingEngineStatus().mode == nil, "a status nobody has loaded knows no mode either")

        // ADVISE WITH MERGES STILL APPLIED IS THE EXPECTED POST-ROLLBACK STATE.
        let rolledBack = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"), "isPipelineMac": .bool(true),
            "mergesRemainApplied": .bool(true), "mismatch": .bool(false),
        ])
        precondition(rolledBack.mismatchWarning == nil, "merges left applied under advise are not a disagreement")
        precondition(rolledBack.mergesRemainAppliedLine?.contains("does not undo them") == true
                     && rolledBack.mergesRemainAppliedLine?.contains("pipeline leaves them alone") == true,
                     "the row says the merges stay, that suggesting only will not remove them, "
                     + "and that the old blend will not restart over them")
        precondition(MeetingEngineStatus(["routeState": .string("ready"), "mode": .string("apply"),
                                          "mergesRemainApplied": .bool(true)]).mergesRemainAppliedLine == nil,
                     "apply mode with applied merges is just apply mode, and says nothing extra")
        precondition(MeetingEngineStatus(["routeState": .string("ready"), "mode": .string("advise")])
                     .mergesRemainApplied == false,
                     "a server that does not report the flag leaves it false, never true")
        precondition(rolledBack.revertPending == 0 && MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("apply"),
            "counts": .object(["pending": .number(1), "revertPending": .number(2)]),
        ]).revertPending == 2,
        "an undo that cannot finish is counted on its own; folding it into pending hid it")

        // A MAC THAT CHANGED KIND CHANGED WHICH WRITER OWNS THE BLEND.
        // AN OBJECT ON THE WIRE, `{ observed, recorded?, changed }`. Decoding it
        // as a string left the observed class empty and the alarm nameless.
        let reclassified = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"),
            "macClass": .object(["observed": .string("pipeline"), "recorded": .string("standalone"),
                                 "changed": .bool(true)]),
        ])
        precondition(reclassified.macClassObserved == "pipeline" && reclassified.macClassChanged,
                     "the observed class and the change flag both come out of the object")
        precondition(reclassified.macClassAlarm?.contains("a Mac with no COS pipeline") == true
                     && reclassified.macClassAlarm?.contains("a Mac with the COS pipeline") == true,
                     "the alarm names what this Mac WAS and what it is now, in words, not in wire tokens")
        precondition(reclassified.macClassAlarm?.contains("standalone") == false,
                     "and never shows the token itself")
        precondition(MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"),
            "macClass": .object(["observed": .string("pipeline"), "changed": .bool(true)]),
        ]).macClassAlarm?.hasPrefix("COS now sees this Mac as") == true,
        "with nothing on record, the alarm says only what it is now")
        precondition(MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"),
            "macClass": .object(["observed": .string("pipeline"), "changed": .bool(false)]),
        ]).macClassAlarm == nil, "a Mac whose class did not change raises no alarm")
        precondition(MeetingEngineStatus(["routeState": .string("ready"), "mode": .string("advise")])
                     .macClassAlarm == nil, "and a server that sends no macClass at all raises none either")

        // A RUN THAT DID NOTHING SAYS WHY, in one sentence per reason. Silence and
        // a broken engine read the same on this row otherwise.
        for (reason, needle) in [("maintenance_deferred", "working on the server"),
                                 ("capture_active", "a recording was going"),
                                 ("inputs_unchanged", "nothing new"),
                                 ("inputs_unreadable", "could not read"),
                                 ("too_many_inputs", "more meetings changed at once")] {
            let skipped = MeetingEngineStatus([
                "routeState": .string("ready"), "mode": .string("advise"),
                "lastRun": .object(["at": .string("2026-09-14T10:00:00.000Z"), "skippedReason": .string(reason)]),
            ])
            precondition(skipped.skippedReasonLine?.contains(needle) == true,
                         "the \(reason) skip has its own sentence")
        }
        let unknownSkip = MeetingEngineStatus([
            "routeState": .string("ready"), "mode": .string("advise"),
            "lastRun": .object(["at": .string("x"), "skippedReason": .string("something_new")]),
        ])
        precondition(unknownSkip.skippedReasonLine?.contains("something_new") == true,
                     "a reason COS has no sentence for is still shown, not swallowed")
        precondition(mismatch.skippedReasonLine == nil, "a run that did something says nothing about skipping")

        let recorder = MeetingRecorder(.object([
            "id": .string("fireflies"), "name": .string("Fireflies"),
            "bundleId": .string("ai.fireflies.desktop"), "installed": .bool(true),
        ]))
        precondition(recorder?.installed == true && recorder?.bundleId == "ai.fireflies.desktop",
                     "an installed recorder is named by its bundle id")
        precondition(MeetingRecorder(.object(["name": .string("Fireflies")])) == nil, "a recorder with no id is dropped")

        print("COS Control: import and merge decoders, five library sources, mutable guard and Undo preview passed")
    }
}
