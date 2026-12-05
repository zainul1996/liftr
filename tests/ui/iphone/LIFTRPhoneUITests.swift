import XCTest

@MainActor
final class LIFTRPhoneUITests: XCTestCase {
  private let sessionID = "22222222-2222-4222-8222-222222222222"
  private let legacySessionID = "11111111-1111-4111-8111-111111111111"
  private let firstSetID = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
  private let proposalID = "DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD"

  private func launch(
    reset: Bool = true, fixture: String = "session", extra: [String: String] = [:]
  ) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--liftr-ui-testing"]
    app.launchEnvironment = [
      "LIFTR_UI_TESTING": "1", "LIFTR_UI_TEST_RESET": reset ? "1" : "0",
      "LIFTR_UI_TEST_FIXTURE": fixture,
    ].merging(extra) { _, new in new }
    app.launch()
    return app
  }
  private func openSession(_ app: XCUIApplication, id: String? = nil, ready: Bool = true) {
    let row = app.buttons["session.row." + (id ?? sessionID)]
    XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
    row.tap()
    XCTAssertTrue(
      app.staticTexts["session.title"].waitForExistence(timeout: 5), app.debugDescription)
    if ready {
      XCTAssertTrue(
        app.staticTexts["Your labels"].waitForExistence(timeout: 10), app.debugDescription)
    }
  }
  private func reveal(_ element: XCUIElement, app: XCUIApplication) {
    for _ in 0..<24 {
      if element.exists && element.isHittable { return }
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
      start.press(
        forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
    }
    XCTAssertTrue(element.isHittable, app.debugDescription)
  }
  private func capture(_ name: String, app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
  private func replace(_ field: XCUIElement, with text: String) {
    let app = XCUIApplication()
    var cleared = false
    for _ in 0..<2 {
      field.tap()
      // Use the native selection menu: hardware Cmd+A can be ignored during simulator focus changes.
      field.press(forDuration: 1.2)
      let selectAll = app.menuItems["Select All"].firstMatch
      if selectAll.waitForExistence(timeout: 1) {
        selectAll.tap()
      } else if app.buttons["Select All"].firstMatch.exists {
        app.buttons["Select All"].firstMatch.tap()
      }
      field.typeText(XCUIKeyboardKey.delete.rawValue)
      let remaining = field.value as? String ?? ""
      cleared = remaining.isEmpty || remaining == field.placeholderValue
      if cleared { break }
    }
    XCTAssertTrue(
      cleared, "The native text field must be empty before replacement.\n" + app.debugDescription)
    guard cleared else { return }
    if !text.isEmpty {
      field.typeText(text)
      XCTAssertEqual(
        field.value as? String, text,
        "The test must enter the full value before checking persistence.")
    }
  }
  private func export(_ app: XCUIApplication) {
    let button = app.buttons["session.export"]
    reveal(button, app: app)
    button.tap()
    XCTAssertTrue(
      app.otherElements["ActivityListView"].waitForExistence(timeout: 10), app.debugDescription)
  }

  func testRenameReviewRelaunchAndExportSessionZIP() {
    var app = launch()
    openSession(app)
    capture("Synthetic session detail", app: app)
    app.buttons["session.rename"].tap()
    let name = "Upper body — synthetic session with a longer name to check wrapping"
    replace(app.textFields["session.rename.field"], with: name)
    app.buttons["session.rename.save"].tap()
    XCTAssertTrue(app.textFields["session.rename.field"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts[name].exists)
    let edit = app.buttons["set.edit." + firstSetID]
    reveal(edit, app: app)
    edit.tap()
    app.buttons["review.exercise"].tap()
    app.buttons["Seated Row"].tap()
    replace(app.textFields["review.equipment"], with: "Synthetic supported-arm variant")
    replace(app.textFields["review.reps"], with: "12")
    replace(app.textFields["review.weight"], with: "17.5")
    app.buttons["review.save"].tap()
    XCTAssertTrue(app.buttons["review.save"].waitForNonExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.staticTexts["12 reps · 17.5 kg"].firstMatch.exists)
    capture("Human correction is separate from app proposal", app: app)
    app.terminate()
    app = launch(reset: false)
    openSession(app)
    XCTAssertTrue(app.staticTexts[name].exists)
    XCTAssertTrue(app.staticTexts["Seated Row"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["Synthetic supported-arm variant"].exists)
    export(app)
    capture("Actual synthetic session ZIP share sheet", app: app)
  }

  func testUnknownRepsAndClearedWeightPersistWithReviewHistory() {
    var app = launch()
    openSession(app)
    let edit = app.buttons["set.edit." + firstSetID]
    reveal(edit, app: app)
    edit.tap()
    let knownReps = app.switches["review.repsKnown"]
    XCTAssertEqual(knownReps.value as? String, "1")
    knownReps.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertEqual(knownReps.value as? String, "0", app.debugDescription)
    XCTAssertFalse(app.textFields["review.reps"].exists)
    capture("Actual reps explicitly switched to unknown", app: app)
    replace(app.textFields["review.weight"], with: "")
    app.buttons["review.save"].tap()
    XCTAssertTrue(app.buttons["review.save"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Reps unknown"].firstMatch.exists)
    let history = app.buttons["set.history." + firstSetID]
    reveal(history, app: app)
    history.tap()
    XCTAssertTrue(app.staticTexts["Original label"].exists)
    XCTAssertTrue(app.staticTexts["5 reps · 10 kg"].exists)
    capture("Unknown count preserves original review history", app: app)
    app.terminate()
    app = launch(reset: false)
    openSession(app)
    XCTAssertTrue(app.staticTexts["Reps unknown"].firstMatch.exists)
    export(app)
  }

  func testDeleteCancelThenDeleteBlocksRawAndJournalRetries() {
    var app = launch()
    openSession(app)
    export(app)
    app.buttons["header.closeButton"].tap()
    let delete = app.buttons["session.delete"]
    reveal(delete, app: app)
    delete.tap()
    let dialog = app.sheets["Delete this iPhone session?"].firstMatch
    XCTAssertTrue(dialog.waitForExistence(timeout: 3), app.debugDescription)
    capture("Synthetic phone deletion scope confirmation", app: app)
    let cancel = app.buttons["session.cancelDelete"].firstMatch
    if cancel.waitForExistence(timeout: 2) {
      cancel.tap()
    } else if app.buttons["Cancel"].firstMatch.exists {
      app.buttons["Cancel"].firstMatch.tap()
    } else {
      // Compact native popovers omit the cancel button and expose an outside-dismiss region.
      let outside = app.otherElements["PopoverDismissRegion"].firstMatch
      XCTAssertTrue(outside.exists, app.debugDescription)
      outside.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    }
    XCTAssertTrue(dialog.waitForNonExistence(timeout: 3))
    XCTAssertTrue(app.buttons["session.delete"].exists)
    delete.tap()
    XCTAssertTrue(dialog.waitForExistence(timeout: 3))
    app.buttons["session.confirmDelete"].firstMatch.tap()
    XCTAssertTrue(
      app.otherElements["sessions.empty"].waitForExistence(timeout: 5)
        || app.staticTexts["Ready for your first session"].waitForExistence(timeout: 5),
      app.debugDescription)
    app.terminate()
    app = launch(reset: false, extra: ["LIFTR_UI_TEST_REIMPORT": "1"])
    XCTAssertTrue(
      app.staticTexts["Ready for your first session"].waitForExistence(timeout: 8),
      app.debugDescription)
    XCTAssertFalse(app.buttons["session.row." + sessionID].exists)
    XCTAssertEqual(app.alerts.count, 0, app.debugDescription)
    capture("Synthetic deleted session stays deleted after exact retries", app: app)
  }

  func testPendingJournalIsReadOnlyAndAutomaticallyBecomesReady() {
    let app = launch(fixture: "pending", extra: ["LIFTR_UI_TEST_DELAYED_JOURNAL": "1"])
    openSession(app, ready: false)
    let waiting = app.descendants(matching: .any).matching(identifier: "session.waiting").firstMatch
    XCTAssertTrue(waiting.waitForExistence(timeout: 3), app.debugDescription)
    XCTAssertFalse(app.buttons["session.rename"].isEnabled)
    let export = app.buttons["session.export"]
    reveal(export, app: app)
    XCTAssertFalse(export.isEnabled)
    capture("Synthetic raw received before session journal", app: app)
    XCTAssertTrue(waiting.waitForNonExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(app.buttons["session.rename"].isEnabled)
    reveal(export, app: app)
    XCTAssertTrue(app.buttons["session.export"].isEnabled)
    capture("Synthetic durable journal enables review without relaunch", app: app)
  }

  func testSuggestionConfirmationDoesNotCopyProposedCountIntoActualReps() {
    let app = launch()
    openSession(app)
    let review = app.buttons["suggestion.review." + proposalID]
    reveal(review, app: app)
    XCTAssertTrue(app.staticTexts["Exercise follows your manual selection"].exists)
    review.tap()
    XCTAssertEqual(app.switches["review.repsKnown"].value as? String, "0")
    XCTAssertFalse(app.textFields["review.reps"].exists)
    capture("Suggested count remains separate from actual unknown count", app: app)
    app.buttons["review.save"].tap()
    XCTAssertTrue(app.buttons["review.save"].waitForNonExistence(timeout: 5))
    for _ in 0..<5 { app.swipeDown() }
    let confirmed = app.staticTexts[
      "You confirmed this suggestion. Its start and end remain estimates."]
    reveal(confirmed, app: app)
    XCTAssertTrue(confirmed.exists)
    XCTAssertFalse(app.buttons["suggestion.review." + proposalID].exists)
    export(app)
  }

  func testRejectSuggestionKeepsOnlyTheTwoHumanMarkedSets() {
    let app = launch()
    openSession(app)
    let reject = app.buttons["suggestion.reject." + proposalID]
    reveal(reject, app: app)
    reject.tap()
    XCTAssertTrue(app.staticTexts["Not a set"].waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(app.buttons["suggestion.reject." + proposalID].exists)
    for _ in 0..<5 { app.swipeDown() }
    XCTAssertTrue(app.staticTexts["2 labelled sets"].exists)
    capture("Rejected suggestion does not become a human set", app: app)
  }

  func testCancelledContinuedAndCoveredSuggestionsStayReadOnly() {
    let app = launch(extra: ["LIFTR_UI_TEST_RESOLVED_PROPOSALS": "1"])
    openSession(app)
    let examples = [
      ("99999999-9999-4999-8999-999999999999", "Covered by your saved label"),
      ("EEEEEEEE-EEEE-4EEE-8EEE-EEEEEEEEEEEE", "Cancelled after movement resumed"),
      ("FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF", "Still exercising"),
    ]
    for (id, status) in examples {
      let label = app.staticTexts[status]
      reveal(label, app: app)
      XCTAssertTrue(label.exists, app.debugDescription)
      XCTAssertFalse(app.buttons["suggestion.review." + id].exists)
      XCTAssertFalse(app.buttons["suggestion.reject." + id].exists)
    }
    let unresolved = app.buttons["suggestion.review." + proposalID]
    reveal(unresolved, app: app)
    XCTAssertTrue(unresolved.isEnabled)
    capture(
      "Lifecycle status preserves original suggestions without requesting stale review", app: app)
    for _ in 0..<6 { app.swipeDown() }
    XCTAssertTrue(app.staticTexts["2 labelled sets"].exists)
  }

  func testExportFailureRetainsSessionAndRetryAfterStorageRecoveryWorks() {
    var app = launch(extra: ["LIFTR_UI_TEST_EXPORT_FAILURE": "1"])
    openSession(app)
    let exportButton = app.buttons["session.export"]
    reveal(exportButton, app: app)
    exportButton.tap()
    let retry = app.buttons["session.export.retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5), app.debugDescription)
    retry.tap()
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["session.delete"].exists)
    capture("Synthetic export failure has an explicit retry", app: app)
    app.terminate()
    app = launch(reset: false, extra: ["LIFTR_UI_TEST_CLEAR_EXPORT_FAILURE": "1"])
    openSession(app)
    export(app)
  }

  func testSnapshotOnlyExerciseCanBeReviewedWithoutReplacingItsIdentity() {
    let app = launch(extra: ["LIFTR_UI_TEST_SNAPSHOT_EXERCISE": "1"])
    openSession(app)
    XCTAssertTrue(app.staticTexts["Snapshot-only Press"].firstMatch.exists)
    let edit = app.buttons["set.edit." + firstSetID]
    reveal(edit, app: app)
    edit.tap()
    XCTAssertTrue(app.buttons["review.exercise"].label.contains("Snapshot-only Press"))
    app.buttons["review.save"].tap()
    XCTAssertTrue(app.buttons["review.save"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Snapshot-only Press"].firstMatch.exists)
    export(app)
  }

  func testLegacyJSONReviewMigratesAndExportsWithoutChangingTheOriginal() {
    var app = launch(fixture: "legacy-review")
    openSession(app, id: legacySessionID)
    XCTAssertTrue(app.staticTexts["Dumbbell Bicep Curl"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["12 reps · 17.5 kg"].exists)
    app.terminate()
    app = launch(reset: false, fixture: "legacy-review")
    openSession(app, id: legacySessionID)
    XCTAssertTrue(app.staticTexts["Dumbbell Bicep Curl"].firstMatch.exists)
    export(app)
    capture("Legacy raw and review migrate to session ZIP", app: app)
  }

  func testCorruptLegacyFileDoesNotHideTheHealthySession() {
    let app = launch(fixture: "corrupt")
    if app.alerts.firstMatch.waitForExistence(timeout: 2) { app.alerts.buttons["OK"].tap() }
    XCTAssertTrue(
      app.buttons["session.row." + legacySessionID].waitForExistence(timeout: 10),
      app.debugDescription)
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "need recovery"))
        .firstMatch.exists)
    openSession(app, id: legacySessionID)
  }
}
