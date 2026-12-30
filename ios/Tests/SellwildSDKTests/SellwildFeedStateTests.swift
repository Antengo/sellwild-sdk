import XCTest
@testable import SellwildSDK

/// Step store, failure reporter, viewability, feed events and the reader id.
final class SellwildFeedStateTests: XCTestCase {

    // MARK: Step store

    func testStepReadsWholeNumbersAboveZeroOnly() {
        let store = MemoryStore()
        let steps = SellwildSliceSteps(store: store, reporter: nil)
        XCTAssertEqual(steps.read("k"), 0)
        for (raw, want) in [("5", 5), ("0", 0), ("-3", 0), ("2.5", 0), ("abc", 0), ("", 0)] {
            store.values["_sw_slice_step:k"] = raw
            XCTAssertEqual(steps.read("k"), want, raw)
        }
    }

    func testStepIncrementsAndWraps() {
        let store = MemoryStore()
        let steps = SellwildSliceSteps(store: store, reporter: nil)
        steps.increment("k")
        XCTAssertEqual(store.values["_sw_slice_step:k"], "1")
        store.values["_sw_slice_step:k"] = "999999999"
        steps.increment("k")
        XCTAssertEqual(store.values["_sw_slice_step:k"], "0")
    }

    func testStorageErrorsReadAsZeroAndAreReported() {
        let store = MemoryStore()
        let reporter = CollectingReporter()
        let steps = SellwildSliceSteps(store: store, reporter: reporter)
        store.throwOnRead = true
        XCTAssertEqual(steps.read("k"), 0)
        XCTAssertEqual(reporter.codes, ["storage.read.exception"])
        store.throwOnRead = false
        store.throwOnWrite = true
        steps.increment("k")
        XCTAssertEqual(reporter.codes, ["storage.read.exception", "storage.write.exception"])
        XCTAssertEqual(reporter.failures.last?.context["op"], "slice_step")
        XCTAssertEqual(reporter.failures.last?.component, .storage)
        XCTAssertNotNil(reporter.failures.last?.error, "the caught error goes with it")
    }

    func testDefaultsStoreReadsTextAndNumbers() throws {
        let defaults = UserDefaults(suiteName: "sellwild.tests.\(UUID().uuidString)")!
        let store = SellwildDefaultsStore(defaults)
        XCTAssertNil(try store.string(forKey: "a"))
        try store.set("3", forKey: "a")
        XCTAssertEqual(try store.string(forKey: "a"), "3")
        defaults.set(4, forKey: "b")
        XCTAssertEqual(try store.string(forKey: "b"), "4")
        defaults.set([1], forKey: "c")
        XCTAssertNil(try store.string(forKey: "c"))
    }

    func testPickSlicesFromTheReadersPlaceAndStepOncePerSlice() {
        let store = MemoryStore()
        let steps = SellwildSliceSteps(store: store, reporter: nil)
        let ids = ["s-a1", "s-b2", "s-c3", "s-d4", "s-e5"]
        // sliceStart(5, the vectors' first reader) is 3.
        let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
        store.values["_sw_slice_step:slices:examplepub"] = "1"
        let picked = steps.pickSlices(key: "slices:examplepub", ids: ids, readerId: uid, n: 2, rng: {
            XCTFail("no rng with an id")
            return 0
        })
        XCTAssertEqual(picked, ["s-e5", "s-a1"])
        XCTAssertEqual(steps.picked["s-e5"], "slices:examplepub")

        steps.noteSeen("s-e5")
        steps.noteSeen("s-e5")
        steps.noteSeen("s-zz")
        XCTAssertEqual(store.values["_sw_slice_step:slices:examplepub"], "2", "one step per slice, picked ones only")
        steps.noteSeen("s-a1")
        XCTAssertEqual(store.values["_sw_slice_step:slices:examplepub"], "3")
    }

    func testNoReaderIdStartsAtRandomAndKeepsNoPlace() {
        let store = MemoryStore()
        store.throwOnRead = true
        let reporter = CollectingReporter()
        let steps = SellwildSliceSteps(store: store, reporter: reporter)
        XCTAssertEqual(steps.pickSlices(key: "k", ids: ["s-a", "s-b", "s-c"], readerId: nil, n: 1, rng: { 0.5 }),
                       ["s-b"])
        XCTAssertEqual(steps.pickNumberedFile(key: "k", files: 10, readerId: "", fileId: { "f\($0)" }, rng: { 0.5 }), 6)
        XCTAssertTrue(steps.picked.isEmpty)
        XCTAssertTrue(reporter.failures.isEmpty, "no step is read")
    }

    func testPickNumberedFile() {
        let store = MemoryStore()
        let steps = SellwildSliceSteps(store: store, reporter: nil)
        let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"   // sliceStart(100) is 83
        store.values["_sw_slice_step:sports:tx"] = "20"
        let n = steps.pickNumberedFile(key: "sports:tx", files: 100, readerId: uid, fileId: { "tx-\($0)" }, rng: { 0 })
        XCTAssertEqual(n, 4, "1 + (83 + 20) % 100")
        XCTAssertEqual(steps.picked["tx-4"], "sports:tx")
        XCTAssertEqual(steps.pickNumberedFile(key: "x", files: 0, readerId: uid, fileId: { _ in nil }, rng: { 0 }), 1)
    }

    // MARK: Failure reporter

    /// The live reporter hands each failure to `SellwildFailures.log`: the
    /// contract's clientFailure, `ctx.<key>` context without empty values,
    /// `httpStatus`, and the caught error as `errName`.
    func testLiveReporterLogsThroughLogFailure() throws {
        SellwildFailures.resetForTests()
        let capture = FailureCapture()
        capture.install()
        defer { SellwildFailures.resetForTests() }

        SellwildFailureLogReporter.shared.report(SellwildFailure(
            code: .feedSliceMissing, component: .feed, message: "slice not used (timeout)",
            context: ["reason": "timeout", "file": "examplepub.json", "ms": ""]))
        SellwildFailureLogReporter.shared.report(SellwildFailure(
            code: .localizedFetchHttp, component: .localized, message: "m", httpStatus: 500))
        SellwildFailureLogReporter.shared.report(SellwildFailure(
            code: .storageWriteException, component: .storage, message: "w", error: MemoryStore.Refused()))

        let events = capture.events
        XCTAssertEqual(events.map(\.action), ["feed.slice.missing", "localized.fetch.http", "storage.write.exception"])
        XCTAssertEqual(events.map(\.label), ["feed", "localized", "storage"])
        let slice = try XCTUnwrap(events.first)
        XCTAssertEqual(slice.event, "clientFailure")
        XCTAssertEqual(slice.attributes["severity"], "warn")
        XCTAssertEqual(slice.attributes["client"], "ios")
        XCTAssertEqual(slice.attributes["msg"], "slice not used (timeout)")
        XCTAssertEqual(slice.attributes["ctx.reason"], "timeout")
        XCTAssertEqual(slice.attributes["ctx.file"], "examplepub.json")
        XCTAssertNil(slice.attributes["ctx.ms"], "an empty value is left out")
        XCTAssertEqual(events[1].attributes["httpStatus"], "500")
        XCTAssertNotNil(events[2].attributes["errName"])
    }

    func testFailuresCompareWithoutTheErrorInstance() {
        let a = SellwildFailure(code: .storageReadException, component: .storage, message: "m",
                                error: MemoryStore.Refused())
        XCTAssertEqual(a, SellwildFailure(code: .storageReadException, component: .storage, message: "m",
                                          error: MemoryStore.Refused()))
        XCTAssertNotEqual(a, SellwildFailure(code: .storageReadException, component: .storage, message: "m"))
    }

    // MARK: Viewability

    func testViewableAfterOneContinuousSecondAtHalf() {
        var t = SellwildViewableTracker()
        XCTAssertEqual(t.update(ratios: ["a": 0.5, "b": 0.49], now: 10, active: true), [])
        XCTAssertEqual(t.update(ratios: ["a": 0.8, "b": 1], now: 10.9, active: true), [])
        XCTAssertEqual(t.update(ratios: ["a": 0.6, "b": 1], now: 11.0, active: true), ["a"])
        XCTAssertEqual(t.update(ratios: ["a": 1, "b": 1], now: 12.0, active: true), ["b"])
        XCTAssertEqual(t.update(ratios: ["a": 1, "b": 1], now: 20, active: true), [], "once per card")
    }

    func testDroppingBelowHalfOrGoingInactiveRestartsTheSecond() {
        var t = SellwildViewableTracker()
        _ = t.update(ratios: ["a": 1], now: 0, active: true)
        _ = t.update(ratios: ["a": 0.2], now: 0.5, active: true)
        XCTAssertEqual(t.update(ratios: ["a": 1], now: 1.0, active: true), [])
        XCTAssertEqual(t.update(ratios: [:], now: 1.5, active: true), [], "off screen")
        _ = t.update(ratios: ["a": 1], now: 2.0, active: true)
        XCTAssertEqual(t.update(ratios: ["a": 1], now: 2.5, active: false), [])
        XCTAssertEqual(t.update(ratios: ["a": 1], now: 3.0, active: true), [])
        XCTAssertEqual(t.update(ratios: ["a": 1], now: 3.5, active: true), [])
        XCTAssertEqual(t.update(ratios: ["a": 1], now: 4.0, active: true), ["a"])
        t.reset()
        XCTAssertTrue(t.fired.isEmpty, "a new feed load counts every card again")
    }

    func testVisibleRatio() {
        let visible = CGRect(x: 0, y: 0, width: 100, height: 100)
        let halfIn = CGRect(x: 0, y: 50, width: 100, height: 100)
        let below = CGRect(x: 0, y: 200, width: 100, height: 100)
        XCTAssertEqual(SellwildViewableTracker.visibleRatio(card: halfIn, visible: visible), 0.5)
        XCTAssertEqual(SellwildViewableTracker.visibleRatio(card: below, visible: visible), 0)
        XCTAssertEqual(SellwildViewableTracker.visibleRatio(card: .zero, visible: visible), 0)
    }
}

// MARK: Events

extension SellwildFeedStateTests {

    private func exposureLoad(tag: SellwildFeedTag, origins: [String: SellwildListingOrigin] = [:],
                              reads: [SellwildLocalKind: String] = [:],
                              store: MemoryStore = MemoryStore()) -> SellwildFeedLoad {
        SellwildFeedLoad(listings: [], tag: tag,
                         feedUrl: "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub",
                         origins: origins, sliceReads: reads, steps: SellwildSliceSteps(store: store, reporter: nil))
    }

    private func exposure(of load: SellwildFeedLoad) -> SellwildFeedExposure {
        SellwildFeedExposure(load: load, config: makeConfig())
    }

    func testClickEvent() throws {
        let config = makeConfig(partnerCode: "ExamplePub")
        let tag = SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "", swc: "examplepub")
        let click = try XCTUnwrap(SellwildFeedEvents.click(listing: try makeListing("9"), config: config, tag: tag,
                                                           rules: exampleLinkRules))
        XCTAssertEqual(click.event, "click")
        XCTAssertEqual(click.label, "9")
        XCTAssertEqual(click.attributes, [
            "target": "listing", "widgetType": "app", "widgetName": "examplepub-app", "code": "examplepub",
            "version": SellwildSDK.sdkVersion, "release": SellwildSDK.sdkVersion, "swx": "slices", "swr": "s-a1"
        ])
        let dealer = try makeListing("9", ["dataSourceId": "31"])
        let dealerClick = SellwildFeedEvents.click(listing: dealer, config: config, tag: tag, rules: exampleLinkRules)
        XCTAssertEqual(dealerClick?.event, "clickDealer", "the dealer rule's click event for its data source")
        XCTAssertEqual(dealerClick?.attributes?["dataSourceId"], "31")
        XCTAssertEqual(SellwildFeedEvents.click(listing: dealer, config: config, tag: tag, rules: .none)?.event,
                       "click", "no dealer rule: click")
        XCTAssertNil(SellwildFeedEvents.click(listing: try makeListing(""), config: config, tag: tag, rules: .none),
                     "a listing without an id sends nothing")
    }

    func testFeedViewEvent() {
        let config = makeConfig()
        let feedView = SellwildFeedEvents.feedView(config: config, fields: ["pf_fx": "base", "pf_fv": ""])
        XCTAssertEqual(feedView.event, "feedView")
        XCTAssertEqual(feedView.attributes, [
            "pf_fx": "base", "code": "examplepub", "release": SellwildSDK.sdkVersion
        ])
        XCTAssertEqual(SellwildFeedEvents.count(-1), "0")
        XCTAssertEqual(SellwildFeedEvents.count(123_456), "9999")
    }

    func testFeedFieldsOnlyOnceAFeedCardWasViewable() {
        let exposure = exposure(of: exposureLoad(tag: .base(rv: "d0")))
        exposure.noteClick("1", url: "https://sellwild.com/product/1")
        XCTAssertNil(exposure.takeFeedView(), "nothing seen, nothing read: no feedView")
        exposure.noteViewable("1")
        exposure.noteClick("2", url: "https://dealer.example/x")
        XCTAssertEqual(exposure.takeFeedView(), [
            "pf_fx": "base", "pf_fr": "control", "pf_fv": "d0", "pf_fc": "examplepub", "pf_fk": "2", "pf_fo": "1",
            "pf_ids": "1"
        ])
        XCTAssertNil(exposure.takeFeedView(), "at most once")
        XCTAssertTrue(exposure.feedViewSent)
    }

    /// A pf_cr or pf_lr alone is not a reader's doing: a reader who only
    /// leaves keeps the feedView for when they come back.
    func testOnlyACardSeenOrALocalTapCountsAsTheReadersDoing() {
        let origins = ["c1": SellwildListingOrigin.local(.cars, "car-1")]
        let load = exposureLoad(tag: .base(rv: "d0"), origins: origins, reads: [.cars: "ok"])
        let tapped = exposure(of: load)
        tapped.notePainted("c1")
        XCTAssertFalse(tapped.hasCounts, "drawn and read, not seen")
        tapped.noteClick("c1", url: "https://dealer.example/x")
        XCTAssertTrue(tapped.hasCounts)

        let seen = exposure(of: load)
        seen.noteViewable("1")
        XCTAssertTrue(seen.hasCounts)
    }

    func testWhatWasCountedBeforeTheLocalFilesCameStaysInTheOneFeedView() {
        let exposure = exposure(of: exposureLoad(tag: .base(rv: "d0")))
        exposure.noteViewable("1")
        exposure.noteClick("1", url: "https://sellwild.com/product/1")
        let origins = ["c1": SellwildListingOrigin.local(.cars, "car-1")]
        exposure.mixed(exposureLoad(tag: .base(rv: "d0"), origins: origins, reads: [.cars: "ok"]))
        exposure.notePainted("c1")
        exposure.noteViewable("c1")
        XCTAssertEqual(exposure.takeFeedView(), [
            "pf_fx": "base", "pf_fr": "control", "pf_fv": "d0", "pf_fc": "examplepub", "pf_fk": "1", "pf_fo": "0",
            "pf_cf": "car-1", "pf_cs": "1", "pf_ck": "0", "pf_co": "0", "pf_cr": "ok", "pf_ids": "1"
        ])
    }

    func testPfIdsAreTheListingsSeenInOrder() {
        let store = MemoryStore()
        let seen = exposure(of: exposureLoad(tag: .base(rv: nil), origins: ["7": .local(.cars, "car-1")], store: store))
        for id in ["9", "10", "9", "c1", "12345678901234567890", "123456789012345678901", "", "-1", "\u{0663}", "7"] {
            seen.noteViewable(id)
        }
        XCTAssertEqual(seen.fields["pf_ids"], "9,10,12345678901234567890,7",
                       "1 to 20 plain digits, each once, a local card's too")
        seen.noteViewable("55", inHouseCard: true)
        XCTAssertEqual(seen.fields["pf_ids"], "9,10,12345678901234567890,7", "a house card's listing is not one")
        for n in 100..<200 { seen.noteViewable("\(n)") }
        XCTAssertEqual(seen.fields["pf_ids"]?.split(separator: ",").count, 40)
        XCTAssertEqual(seen.fields["pf_ids"]?.hasSuffix(",135"), true)

        let house = exposure(of: exposureLoad(tag: .base(rv: nil)))
        house.noteViewable("55", inHouseCard: true)
        XCTAssertEqual(house.fields["pf_fx"], "base", "a feed card was seen")
        XCTAssertNil(house.fields["pf_ids"])
    }

    func testAReadKnownAfterTheCardsIsSent() {
        let load = exposure(of: exposureLoad(tag: .base(rv: nil), reads: [.cars: "ok"]))
        load.noteRead(.local, "mto")
        XCTAssertEqual(load.fields, ["pf_cr": "ok", "pf_lr": "mto"])
    }

    func testTheFeedViewIsSentOnce() {
        let recorder = EventRecorder()
        let load = exposure(of: exposureLoad(tag: .base(rv: nil)))
        load.sendFeedView(to: recorder.client)
        XCTAssertEqual(recorder.names(), [], "nothing to say yet")
        load.noteViewable("1")
        load.sendFeedView(to: recorder.client)
        load.sendFeedView(to: recorder.client)
        XCTAssertEqual(recorder.names(), ["feedView"])
    }

    func testSliceReaderFieldsCarryThePubCodeAndMoveTheStep() {
        let store = MemoryStore()
        let load = exposureLoad(tag: SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "r12", swc: "examplepub"),
                                origins: ["1": .slice("s-a1")], store: store)
        _ = load.steps.pickSlices(key: "slices:examplepub", ids: ["s-a1"], readerId: "u", n: 1, rng: { 0 })
        let exposure = exposure(of: load)
        exposure.noteViewable("1")
        exposure.noteViewable("1")
        XCTAssertEqual(store.values["_sw_slice_step:slices:examplepub"], "1")
        XCTAssertEqual(exposure.fields["pf_fc"], "examplepub")
        XCTAssertEqual(exposure.fields["pf_fr"], "s-a1")
        XCTAssertEqual(exposure.fields["pf_fv"], "r12")
    }

    func testLocalCardsCountForTheirFile() {
        let store = MemoryStore()
        let load = exposureLoad(tag: .base(rv: nil),
                                origins: ["c1": .local(.cars, "examplecars-tx-1"),
                                          "c2": .local(.cars, "examplecars-tx-1"),
                                          "s1": .local(.local, "tx-4")],
                                reads: [.cars: "ok", .local: "m404"], store: store)
        _ = load.steps.pickSlices(key: "examplecars:tx", ids: ["examplecars-tx-1"], readerId: "u", n: 1, rng: { 0 })
        let exposure = exposure(of: load)
        XCTAssertEqual(exposure.fields, ["pf_cr": "ok", "pf_lr": "m404"], "reads go even with no card drawn")

        exposure.notePainted("c1")
        exposure.notePainted("plain")
        exposure.noteViewable("c1")
        exposure.noteViewable("c2")
        exposure.noteClick("c1", url: "https://dealer.example/car")
        exposure.noteClick("s1", url: "https://sellwild.com/product/s1")   // its file drew no card: counted nowhere
        exposure.noteClick("plain", url: "https://sellwild.com/product/plain")
        XCTAssertEqual(store.values["_sw_slice_step:examplecars:tx"], "1")
        let f = exposure.fields
        XCTAssertEqual(f["pf_cf"], "examplecars-tx-1")
        XCTAssertEqual(f["pf_cs"], "2")
        XCTAssertEqual(f["pf_ck"], "1")
        XCTAssertEqual(f["pf_co"], "1")
        XCTAssertNil(f["pf_lf"])
        XCTAssertEqual(f["pf_fk"], "1")
        XCTAssertEqual(f["pf_fo"], "0")
        XCTAssertEqual(f["pf_fc"], "examplepub")
    }
}
