import XCTest

@MainActor
final class LIFTRWatchUITests: XCTestCase {
  private func launch(fixture: String = "", extra: [String: String] = [:]) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--liftr-ui-testing"]
    app.launchEnvironment = [
      "LIFTR_UI_TESTING": "1", "LIFTR_UI_TEST_RESET": "1", "LIFTR_UI_TEST_FIXTURE": fixture,
    ]
    .merging(extra) { _, value in value }
    app.launch()
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(
      app.frame.contains(app.buttons["watch.start"].frame), "Start must fit the compact viewport")
    return app
  }
  private func capture(_ name: String, _ app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
  private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
    for _ in 0..<12 {
      if element.exists {
        let frame = element.frame
        if frame.width > 1 && frame.height > 1 && app.frame.contains(frame) && element.isHittable {
          return
        }
      }
      let frame = element.exists ? element.frame : .zero
      let above = element.exists && frame.midY < app.frame.minY + app.frame.height * 0.25
      let far = !element.exists || frame.minY > app.frame.maxY + 40 || frame.maxY < 0
      app.coordinate(
        withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.40 : (far ? 0.76 : 0.66))
      )
      .press(
        forDuration: 0.1,
        thenDragTo: app.coordinate(
          withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.72 : (far ? 0.46 : 0.52))),
        withVelocity: .slow,
        thenHoldForDuration: 0.15)
    }
    XCTAssertTrue(element.isHittable, app.debugDescription)
  }
  private func choose(_ id: String = "machine_chest_press", app: XCUIApplication) {
    let chooser = app.buttons["watch.exercise"]
    reveal(chooser, app)
    chooser.tap()
    let option = app.buttons["exercise." + id]
    reveal(option, app)
    option.tap()
  }
  private func start(_ app: XCUIApplication) {
    app.buttons["watch.start"].tap()
    XCTAssertTrue(app.buttons["watch.startSet"].waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(
      app.frame.contains(app.buttons["watch.startSet"].frame), "Start set must fit compact Watch")
  }
  private func manualSet(_ app: XCUIApplication) {
    if !app.buttons["watch.endSet"].exists {
      let start = app.buttons["watch.startSet"]
      reveal(start, app)
      start.tap()
    }
    XCTAssertTrue(app.buttons["watch.endSet"].waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(
      app.frame.contains(app.buttons["watch.endSet"].frame), "Done must fit compact Watch")
  }
  private func done(_ app: XCUIApplication) {
    app.buttons["watch.endSet"].tap()
    XCTAssertTrue(app.buttons["watch.repsEntry"].waitForExistence(timeout: 5), app.debugDescription)
  }
  private func saveUnknown(_ app: XCUIApplication) {
    let save = app.buttons["watch.saveUnknown"]
    reveal(save, app)
    save.tap()
    XCTAssertTrue(app.buttons["watch.startSet"].waitForExistence(timeout: 5), app.debugDescription)
  }
  private func endSession(_ app: XCUIApplication) {
    let end = app.buttons["watch.endWorkout"]
    reveal(end, app)
    end.tap()
    // watchOS action sheets expose their row label, dropping the SwiftUI identifier.
    let confirm = app.tables.buttons["End Session"].firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
    reveal(confirm, app)
    confirm.tap()
  }
  func testSessionManualLabelRestRawContinuityAndFinish() {
    let app = launch()
    capture("Synthetic compact session home", app)
    start(app)
    choose(app: app)
    manualSet(app)
    capture("Synthetic compact manual set with Done", app)
    done(app)
    XCTAssertFalse(
      app.buttons["watch.save"].exists, "Unknown default must not become an actual count")
    app.buttons["watch.repsEntry"].tap()
    app.buttons["watch.repsQuick.10"].tap()
    let weight = app.buttons["watch.weight"]
    reveal(weight, app)
    weight.tap()
    app.buttons["watch.weightQuick.20"].tap()
    capture("Synthetic explicit actual label entry", app)
    let save = app.buttons["watch.save"]
    reveal(save, app)
    save.tap()
    XCTAssertTrue(app.buttons["watch.startSet"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(app.buttons["watch.startSet"].frame))
    capture("Synthetic rest with session timer", app)
    manualSet(app)
    done(app)
    saveUnknown(app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10), app.debugDescription)
    capture("Synthetic session finished", app)
  }
  func testProactivePromptCanFinishManualSetWithoutDoneAndNeedsConfirmation() {
    let app = launch(extra: ["LIFTR_UI_TEST_PATTERN": "proposal"])
    start(app)
    choose(app: app)
    manualSet(app)
    XCTAssertTrue(
      app.staticTexts["Set finished?"].waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertFalse(app.buttons["watch.endSet"].exists)
    XCTAssertFalse(app.buttons["watch.save"].exists)
    capture("Synthetic proactive prompt before manual Done", app)
    app.buttons["watch.repsEntry"].tap()
    let estimate = app.buttons["watch.useEstimate"]
    reveal(estimate, app)
    estimate.tap()
    let save = app.buttons["watch.save"]
    reveal(save, app)
    save.tap()
    XCTAssertTrue(app.buttons["watch.startSet"].waitForExistence(timeout: 5))
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10))
  }
  func testSavedManualSetDoesNotReopenDelayedPromptAndNextSetCanPrompt() {
    let app = launch(extra: ["LIFTR_UI_TEST_PATTERN": "proposalTwice"])
    start(app)
    choose(app: app)
    manualSet(app)
    // Keep a manual interval through part of the first synthetic bout, then save before
    // the detector end delay. These times describe the fixture, never real rep labels.
    let early = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == true"), object: app.staticTexts["Set finished?"])
    early.isInverted = true
    wait(for: [early], timeout: 10)
    done(app)
    saveUnknown(app)
    let duplicate = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == true"), object: app.staticTexts["Set finished?"])
    duplicate.isInverted = true
    wait(for: [duplicate], timeout: 18)
    XCTAssertTrue(app.buttons["watch.startSet"].exists)
    XCTAssertTrue(app.staticTexts["Set finished?"].waitForExistence(timeout: 40))
    capture("Synthetic later proposal after covered manual set", app)
    saveUnknown(app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10))
  }
  func testUnanchoredProposalDoesNotInventExerciseAndCanKeepRepsUnknown() {
    let app = launch(extra: ["LIFTR_UI_TEST_PATTERN": "proposal"])
    start(app)
    XCTAssertTrue(
      app.staticTexts["Set finished?"].waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertTrue(app.staticTexts["Choose exercise"].exists)
    XCTAssertFalse(app.staticTexts["From your leg-machine context"].exists)
    choose("machine_shoulder_press", app: app)
    saveUnknown(app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10))
  }
  func testStillExercisingSuppressesRepeatedPromptAndKeepsManualStart() {
    let app = launch(extra: ["LIFTR_UI_TEST_PATTERN": "proposal"])
    start(app)
    choose(app: app)
    manualSet(app)
    XCTAssertTrue(app.staticTexts["Set finished?"].waitForExistence(timeout: 30))
    let still = app.buttons["watch.stillExercising"]
    reveal(still, app)
    still.tap()
    XCTAssertTrue(app.buttons["watch.endSet"].waitForExistence(timeout: 5))
    let prompt = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == true"), object: app.staticTexts["Set finished?"])
    prompt.isInverted = true
    wait(for: [prompt], timeout: 9)
    done(app)
    saveUnknown(app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10))
  }
  func testRejectingProposalKeepsWholeRawSession() {
    let app = launch(extra: ["LIFTR_UI_TEST_PATTERN": "proposal"])
    start(app)
    XCTAssertTrue(app.staticTexts["Set finished?"].waitForExistence(timeout: 30))
    let reject = app.buttons["watch.reject"]
    reveal(reject, app)
    reject.tap()
    XCTAssertTrue(app.buttons["watch.startSet"].waitForExistence(timeout: 5))
    capture("Synthetic rejected prompt with raw still running", app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10))
  }
  func testEndSessionWithUnresolvedSetRequiresReviewAndPreservesRaw() {
    let app = launch()
    start(app)
    choose(app: app)
    manualSet(app)
    endSession(app)
    XCTAssertTrue(app.buttons["watch.repsEntry"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["watch.saveUnknown"].exists)
    capture("Synthetic unresolved set at session end", app)
    let reject = app.buttons["watch.reject"]
    reveal(reject, app)
    reject.tap()
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10), app.debugDescription)
  }
  func testCrashRecoveryRetainsContinuousRawAndSavedLabel() {
    let app = launch()
    start(app)
    choose(app: app)
    manualSet(app)
    done(app)
    saveUnknown(app)
    app.terminate()
    app.launchEnvironment["LIFTR_UI_TEST_RESET"] = "0"
    app.launch()
    let recover = app.buttons["watch.recover"]
    reveal(recover, app)
    recover.tap()
    XCTAssertTrue(
      app.staticTexts["Session notice"].waitForExistence(timeout: 10), app.debugDescription)
    capture("Synthetic continuous draft recovered", app)
    app.buttons["OK"].tap()
    XCTAssertFalse(app.buttons["watch.recover"].exists)
  }
  func testMotionAndHealthPermissionErrorsKeepStartAvailable() {
    for key in [
      "LIFTR_UI_TEST_MOTION_FAILURE", "LIFTR_UI_TEST_WORKOUT_FAILURE",
      "LIFTR_UI_TEST_DRAFT_STORAGE_FAILURE",
    ] {
      let app = launch(extra: [key: "1"])
      app.buttons["watch.start"].tap()
      XCTAssertTrue(
        app.staticTexts["Session notice"].waitForExistence(timeout: 10), app.debugDescription)
      app.buttons["OK"].tap()
      XCTAssertTrue(app.buttons["watch.start"].exists)
      app.terminate()
    }
  }
  func testSavedWatchCopyDeletionRequiresConfirmation() {
    let app = launch(fixture: "set")
    let recordings = app.buttons["watch.recordings"]
    reveal(recordings, app)
    recordings.tap()
    let delete = app.buttons["watch.delete.88888888-8888-4888-8888-888888888888"]
    reveal(delete, app)
    delete.tap()
    let cancel = app.buttons["AX_ActionContentControllerCancelButton"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.tap()
    XCTAssertTrue(delete.exists)
    delete.tap()
    let confirm = app.tables.buttons["Delete Watch copy"].firstMatch
    reveal(confirm, app)
    confirm.tap()
    XCTAssertTrue(
      app.staticTexts["Your saved sessions will appear here."].waitForExistence(timeout: 5))
  }
  func testFailedLabelCanStopCaptureAndRetryTheSameLabel() {
    let app = launch(extra: ["LIFTR_UI_TEST_LABEL_FAILURE_ONCE": "1"])
    start(app)
    choose(app: app)
    manualSet(app)
    done(app)
    let unknown = app.buttons["watch.saveUnknown"]
    reveal(unknown, app)
    unknown.tap()
    XCTAssertTrue(app.staticTexts["Session notice"].waitForExistence(timeout: 5))
    app.buttons["OK"].tap()
    let stop = app.buttons["watch.stopForRetry"]
    reveal(stop, app)
    stop.tap()
    let retry = app.buttons["watch.save"]
    reveal(retry, app)
    retry.tap()
    XCTAssertTrue(app.buttons["watch.start"].waitForExistence(timeout: 10), app.debugDescription)
    capture("Synthetic failed-label retry with retained raw", app)
  }

}
