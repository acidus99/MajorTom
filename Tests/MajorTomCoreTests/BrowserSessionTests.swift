import Combine
import Foundation
import XCTest
@testable import MajorTomCore

final class BrowserSessionTests: XCTestCase {
    /// Live responses and retained history must use the same size rule as Page Info.
    @MainActor
    func testLoadedAndCachedStatusUseSharedByteFormatting() async {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let bytes = Data(repeating: 0x41, count: 10_234)
        await fixture.load(fixture.a, mime: "text/plain", bytes: bytes)
        XCTAssertEqual(fixture.session.statusText, "Loaded \(BrowserByteCount.formatted(bytes.count))")
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data([0x42]))
        XCTAssertEqual(fixture.session.statusText, "Loaded \(BrowserByteCount.formatted(1))")
        fixture.session.goBack()
        await fixture.wait { fixture.session.committedURL == fixture.a && !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.statusText, "Cached • \(BrowserByteCount.formatted(bytes.count))")
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
    }

    @MainActor
    func testDocumentReplacementCannotReviveOldHoverWhenModifiersChange() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        await fixture.load(fixture.a, mime: "text/gemini", bytes: Data("# Original\n".utf8))
        fixture.session.updateHoveredLink(fixture.b.absoluteString)
        XCTAssertNotNil(fixture.session.hoveredLinkURL)
        fixture.session.showPageSource()
        XCTAssertNil(fixture.session.hoveredDestination)
        XCTAssertNil(fixture.session.hoveredLinkURL)
        // The native modifier observer reuses this destination when Command changes.
        fixture.session.updateHoveredLink(fixture.session.hoveredDestination, modifiers: .command)
        XCTAssertNil(fixture.session.hoveredLinkURL)
    }

    @MainActor
    func testStreamingNavigationPreservesExactBytesAndRecordsOneFinalVisit() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        let bytes = Data("# Café 🚀\r\nA body without a final newline".utf8)
        fixture.source.send(0, status: 20, meta: "text/gemini", chunks: [bytes.prefix(9), bytes.dropFirst(9)])
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.committedURL, fixture.a)
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertEqual(fixture.session.title, "Café 🚀")
        XCTAssertEqual(fixture.session.restorationState.history.count, 1)
        XCTAssertEqual(fixture.visits.map(\.0), [fixture.a])
    }

    @MainActor
    func testSupersededRequestCannotReplaceNewerDocumentOrHistory() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.session.openLink(fixture.b)
        await fixture.source.waitForRequests(2)
        fixture.source.send(1, status: 20, meta: "text/plain", chunks: [Data("new bytes".utf8)])
        await fixture.wait { !fixture.session.isLoading }
        await fixture.source.waitForTermination(0)
        fixture.source.send(0, status: 20, meta: "text/gemini", chunks: [Data("# Stale title".utf8)])
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
        XCTAssertEqual(fixture.session.sourceBytes, Data("new bytes".utf8))
        XCTAssertEqual(fixture.session.restorationState.history, [fixture.b])
        XCTAssertEqual(fixture.visits.map(\.0), [fixture.b])
    }

    @MainActor
    func testStopAfterHeaderKeepsExactPartialBodyAndDoesNotRecordSuccess() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        let partial = Data([0x23, 0x20, 0x41, 0x0A, 0xF0, 0x9F])
        fixture.source.send(0, status: 20, meta: "text/gemini", chunks: [partial], completes: false)
        await fixture.wait { fixture.session.sourceBytes == partial }
        fixture.session.stop()
        await fixture.source.waitForTermination(0)
        fixture.source.sendBody(0, Data([0x9A, 0x80]))
        XCTAssertFalse(fixture.session.isLoading)
        XCTAssertEqual(fixture.session.sourceBytes, partial)
        XCTAssertEqual(fixture.session.restorationState.cachedPages.first(where: { $0.url == fixture.a })?.completion, .stopped)
        XCTAssertTrue(fixture.visits.isEmpty)
    }

    @MainActor
    func testClosingDrainsRequestPreservesStoppedBytesAndPermanentlyRejectsNavigation() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        let partial = Data("# Closing fixture\nRetained tail".utf8)
        fixture.source.send(0, status: 20, meta: "text/gemini", chunks: [partial], completes: false)
        await fixture.wait { fixture.session.sourceBytes == partial }
        let closing = fixture.session.close()
        XCTAssertTrue(fixture.session.isClosed)
        fixture.session.openLink(fixture.b)
        fixture.session.start()
        await closing.value
        await fixture.source.waitForTermination(0)
        fixture.source.sendBody(0, Data("late bytes".utf8))
        XCTAssertEqual(fixture.session.committedURL, fixture.a)
        XCTAssertEqual(fixture.session.sourceBytes, partial)
        XCTAssertNil(fixture.session.activeWebDocumentURL)
        XCTAssertEqual(fixture.session.restorationState.cachedPages.first(where: { $0.url == fixture.a })?.completion, .stopped)
    }

    @MainActor
    func testShowSourceCancelsPendingNavigationAndRetainsOriginalResponse() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let bytes = Data("# Original\n  exact source\n".utf8)
        await fixture.load(fixture.a, mime: "text/gemini", bytes: bytes)
        fixture.session.openLink(fixture.b)
        await fixture.source.waitForRequests(2)
        fixture.session.showPageSource()
        await fixture.source.waitForTermination(1)
        XCTAssertEqual(fixture.session.committedURL, ViewSourceURL.wrap(fixture.a))
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        fixture.source.send(1, status: 20, meta: "text/plain", chunks: [Data("late".utf8)])
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertFalse(fixture.session.canShowSource)
    }

    @MainActor
    func testRedirectsCommitAndRecordOnlyFinalDestination() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.send(0, status: 31, meta: fixture.b.absoluteString)
        await fixture.source.waitForRequests(2)
        fixture.source.send(1, status: 20, meta: "text/plain", chunks: [Data("destination".utf8)])
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.restorationState.history, [fixture.b])
        XCTAssertEqual(fixture.visits.map(\.0), [fixture.b])
    }

    @MainActor
    func testEveryResponseTypeRestoresThroughHistoryWithoutRetrieval() async throws {
        for mime in ["text/gemini", "text/plain", "image/png", "application/pgp-keys"] {
            let fixture = SessionFixture()
            defer { fixture.close() }
            let bytes = Data("# Exact fixture for \(mime)\n".utf8)
            await fixture.load(fixture.a, mime: mime, bytes: bytes)
            let liveURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
            await fixture.surface.waitForCompletedLoad(liveURL)
            let live = fixture.surface.documents[liveURL]
            await fixture.load(fixture.b, mime: "text/plain", bytes: Data("other".utf8))
            fixture.session.goBack()
            let replayURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
            await fixture.surface.waitForCompletedLoad(replayURL)
            XCTAssertEqual(fixture.surface.documents[replayURL], live, "Live and retained \(mime) must produce equivalent presentation")
            XCTAssertEqual(fixture.session.committedURL, fixture.a)
            XCTAssertEqual(fixture.session.sourceBytes, bytes)
            XCTAssertEqual(fixture.session.mimeType, mime)
            XCTAssertTrue(fixture.session.canGoForward)
            XCTAssertEqual(fixture.source.requestCount, 2)
            fixture.session.goForward()
            XCTAssertEqual(fixture.session.committedURL, fixture.b)
            XCTAssertEqual(fixture.source.requestCount, 2)
        }
    }

    @MainActor
    func testForwardRestoresUnsupportedContentAfterReturningToErrorPage() async throws {
        // An error → unsupported response → Back → Forward must replace the error document.
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.fail(0, URLError(.cannotFindHost))
        await fixture.wait { !fixture.session.isLoading }
        let errorURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(errorURL)
        let errorDocument = try XCTUnwrap(fixture.surface.documents[errorURL])

        let bytes = Data([0x00, 0xFF, 0x80, 0x41])
        await fixture.load(fixture.b, mime: "application/pgp-keys", bytes: bytes)
        let unsupportedURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(unsupportedURL)
        let unsupportedDocument = try XCTUnwrap(fixture.surface.documents[unsupportedURL])
        XCTAssertNotEqual(unsupportedDocument, errorDocument)

        fixture.session.goBack()
        await fixture.source.waitForRequests(3)
        fixture.source.fail(2, URLError(.cannotFindHost))
        await fixture.wait { !fixture.session.isLoading }
        let backURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(backURL)
        XCTAssertEqual(fixture.surface.documents[backURL], errorDocument)

        fixture.session.goForward()
        let forwardURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(forwardURL)
        XCTAssertEqual(fixture.surface.documents[forwardURL], unsupportedDocument)
        XCTAssertNotEqual(forwardURL, backURL)
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertEqual(fixture.session.mimeType, "application/pgp-keys")
        XCTAssertEqual(fixture.session.restorationState.history, [fixture.a, fixture.b])
        XCTAssertFalse(fixture.session.canGoForward)
        XCTAssertEqual(fixture.source.requestCount, 3)
    }

    @MainActor
    func testForwardRestoresAuthenticatedUnsupportedNoticeWithoutRetainingBodyOrRefetching() async throws {
        // Authenticated binary bodies are excluded from history; their generated notice still belongs to the visit.
        let keychain = ClientCertificateKeychain(namespace: "history-test")
        let descriptor = try keychain.create(ClientCertificateCreationRequest(
            commonName: "History Test \(UUID().uuidString)", validUntil: Date().addingTimeInterval(86_400)
        ))
        defer { try? keychain.delete(id: descriptor.id) }
        let identity = GeminiRetrievalIdentity(descriptor: descriptor, credential: try keychain.identity(for: descriptor.id))
        let fixture = SessionFixture(identity: identity)
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.fail(0, URLError(.cannotFindHost))
        await fixture.wait { !fixture.session.isLoading }
        let bytes = Data([0x00, 0xFF, 0x80, 0x41])
        await fixture.load(fixture.b, mime: "application/octet-stream", bytes: bytes)
        let liveURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(liveURL)
        let liveDocument = try XCTUnwrap(fixture.surface.documents[liveURL])
        XCTAssertTrue(fixture.session.restorationState.cachedPages.isEmpty)
        fixture.session.goBack()
        await fixture.source.waitForRequests(3)
        fixture.source.fail(2, URLError(.cannotFindHost))
        await fixture.wait { fixture.session.committedURL == fixture.a && !fixture.session.isLoading }
        fixture.session.goForward()
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
        XCTAssertFalse(fixture.session.isLoading)
        let forwardURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(forwardURL)
        XCTAssertEqual(fixture.surface.documents[forwardURL], liveDocument)
        XCTAssertTrue(fixture.session.sourceBytes.isEmpty)
        XCTAssertFalse(fixture.session.canSavePage)
        XCTAssertTrue(fixture.session.restorationState.cachedPages.isEmpty)
        XCTAssertEqual(fixture.session.pageSnapshot?.clientCertificate?.id, descriptor.id)
        XCTAssertEqual(fixture.session.pageSnapshot?.byteCount, bytes.count)
        XCTAssertEqual(fixture.session.mimeType, "application/octet-stream")
        XCTAssertNil(fixture.session.pageSnapshot?.serverIdentity)
        XCTAssertEqual(fixture.source.requestCount, 3)

        fixture.session.prepareForClearing(.emptyCaches, since: nil)
        fixture.session.finishClearing()
        XCTAssertEqual(fixture.session.pageSnapshot?.byteCount, bytes.count,
            "Clearing history snapshots must not change the displayed notice's response size")
        fixture.session.goBack()
        await fixture.source.waitForRequests(4)
        fixture.source.fail(3, URLError(.cannotFindHost))
        await fixture.wait { !fixture.session.isLoading }
        fixture.session.goForward()
        await fixture.source.waitForRequests(5)
        XCTAssertTrue(fixture.session.isLoading, "Cleared notices must be retrieved again")
        fixture.source.send(4, status: 20, meta: "application/octet-stream", chunks: [bytes])
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
    }

    @MainActor
    func testRestoringMidHistoryKeepsForwardEntriesZoomAndScrollWithoutRequest() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        await fixture.load(fixture.a, mime: "text/plain", bytes: Data("first".utf8))
        fixture.session.recordScrollPosition(240, from: fixture.session.activeWebDocumentURL)
        fixture.session.zoomIn()
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data("second".utf8))
        fixture.session.goBack()
        let state = fixture.session.restorationState
        let restored = SessionFixture(restoredState: state)
        defer { restored.close() }
        restored.session.start()
        await restored.wait { restored.session.hasPresentedInitialDocument }
        XCTAssertEqual(restored.session.committedURL, fixture.a)
        XCTAssertEqual(restored.session.pageZoom, 1.1, accuracy: 0.0001)
        XCTAssertTrue(restored.session.canGoForward)
        XCTAssertEqual(restored.source.requestCount, 0)
        XCTAssertTrue(restored.surface.restoredOffsets.contains(240))
        restored.session.goForward()
        XCTAssertEqual(restored.session.committedURL, fixture.b)
    }

    @MainActor
    func testInputChallengeEndsRequestAndSubmissionStartsNormalQueryNavigation() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.send(0, status: 10, meta: "Fixture input")
        await fixture.wait { fixture.session.inputPrompt != nil }
        XCTAssertFalse(fixture.session.isLoading)
        XCTAssertNil(fixture.session.committedURL)
        let prompt = try XCTUnwrap(fixture.session.inputPrompt)
        fixture.session.submitInput("a b", for: prompt.id)
        await fixture.source.waitForRequests(2)
        XCTAssertEqual(fixture.source.targets.last?.url.query, "a%20b")
        fixture.source.send(1, status: 20, meta: "text/plain", chunks: [Data("answer".utf8)])
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertNil(fixture.session.inputPrompt)
        XCTAssertEqual(fixture.session.restorationState.history.count, 1)
    }

    @MainActor
    func testStaleIdentityReplyCannotResumeReplacementNavigation() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.send(0, status: 60, meta: "Fixture identity")
        await fixture.wait { fixture.session.clientCertificatePrompt != nil }
        let prompt = try XCTUnwrap(fixture.session.clientCertificatePrompt)
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data("replacement".utf8))
        fixture.session.resumeClientCertificatePrompt(id: prompt.id)
        XCTAssertEqual(fixture.source.requestCount, 2)
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
    }

    @MainActor
    func testOldInputSheetCannotSubmitOrCancelReplacementPrompt() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.send(0, status: 10, meta: "First prompt")
        await fixture.wait { fixture.session.inputPrompt != nil }
        let oldPrompt = try XCTUnwrap(fixture.session.inputPrompt)
        fixture.session.openLink(fixture.b)
        await fixture.source.waitForRequests(2)
        fixture.source.send(1, status: 10, meta: "Replacement prompt")
        await fixture.wait { fixture.session.inputPrompt != nil }
        let current = try XCTUnwrap(fixture.session.inputPrompt)
        fixture.session.submitInput("stale response", for: oldPrompt.id)
        fixture.session.cancelInput(draft: "stale draft", for: oldPrompt.id)
        XCTAssertEqual(fixture.session.inputPrompt?.id, current.id)
        XCTAssertEqual(fixture.source.requestCount, 2)
        fixture.session.cancelInput(for: current.id)
        XCTAssertNil(fixture.session.inputPrompt)
    }

    @MainActor
    func testPendingBufferedResponseCannotReplaceDisplayedSourceBytes() async throws {
        for (mime, sourceView) in [("image/png", false), ("application/pgp-keys", false), ("text/gemini", true)] {
            let fixture = SessionFixture()
            defer { fixture.close() }
            let original = Data("# Displayed response\n".utf8)
            await fixture.load(fixture.a, mime: "text/plain", bytes: original)
            if sourceView {
                fixture.session.navigate(to: try GeminiRequestTarget(fixture.b.absoluteString),
                    disposition: .new, renderAsSource: true)
            } else { fixture.session.openLink(fixture.b) }
            await fixture.source.waitForRequests(2)
            fixture.source.send(1, status: 20, meta: mime, chunks: [Data("pending bytes".utf8)], completes: false)
            let pendingStatus = sourceView ? "Receiving source…" : "Response 20"
            await fixture.wait { fixture.session.statusText == pendingStatus && fixture.session.isLoading }
            XCTAssertEqual(fixture.session.committedURL, fixture.a)
            XCTAssertEqual(fixture.session.sourceBytes, original)
            XCTAssertEqual(fixture.session.pageSnapshot?.meta, "text/plain")
            XCTAssertEqual(fixture.session.pageSnapshot?.mimeType, "text/plain")
            fixture.session.stop()
            await fixture.source.waitForTermination(1)
            XCTAssertEqual(fixture.session.sourceBytes, original)
        }
    }

    @MainActor
    func testStopFinishesUnterminatedTextAndReplaysTheSameStoppedDocument() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let bytes = Data("# Finished heading\nPartial tail 🚀".utf8)
        fixture.session.openLink(fixture.a)
        await fixture.source.waitForRequests(1)
        fixture.source.send(0, status: 20, meta: "text/gemini", chunks: [bytes], completes: false)
        await fixture.wait { fixture.session.sourceBytes == bytes }
        fixture.session.stop()
        XCTAssertEqual(fixture.session.title, "Finished heading")
        let liveURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(liveURL)
        let live = fixture.surface.documents[liveURL]
        XCTAssertTrue(String(decoding: try XCTUnwrap(live), as: UTF8.self).contains("Partial tail 🚀"),
            "Stop must present the unfinished last source line")
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data("other".utf8))
        fixture.session.goBack()
        let replayURL = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForCompletedLoad(replayURL)
        XCTAssertEqual(fixture.surface.documents[replayURL], live)
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertEqual(fixture.session.restorationState.cachedPages.first(where: { $0.url == fixture.a })?.completion, .stopped)
    }

    @MainActor
    func testTrustDeclinedPreservesDisplayedPage() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let bytes = Data("# Retained\n".utf8)
        await fixture.load(fixture.a, mime: "text/gemini", bytes: bytes)
        let original = try XCTUnwrap(fixture.session.pageSnapshot)
        fixture.session.openLink(fixture.b)
        await fixture.source.waitForRequests(2)
        fixture.source.identity(1, PresentedServerIdentity(endpoint: CapsuleEndpoint(host: "other.invalid"), publicKeySHA256: "pending-fixture-key"))
        fixture.source.fail(1, GeminiTransportError.trustDeclined)
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.committedURL, fixture.a)
        XCTAssertEqual(fixture.session.locationText, fixture.a.absoluteString)
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertEqual(fixture.session.restorationState.history, [fixture.a])
        XCTAssertEqual(fixture.session.pageSnapshot?.meta, original.meta)
        XCTAssertEqual(fixture.session.pageSnapshot?.receivedAt, original.receivedAt)
        XCTAssertEqual(fixture.session.pageSnapshot?.serverIdentity, original.serverIdentity)
    }

    @MainActor
    func testInvocationSnapshotSurvivesReplacementAndMetadataCommitsWithResponse() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let original = Data("# Original snapshot\n".utf8)
        await fixture.load(fixture.a, mime: "text/gemini", bytes: original)
        let snapshot = try XCTUnwrap(fixture.session.pageSnapshot)
        await fixture.load(fixture.b, mime: "image/png", bytes: Data([1, 2, 3]))
        XCTAssertEqual(snapshot.url, fixture.a)
        XCTAssertEqual(snapshot.body, original)
        XCTAssertEqual(snapshot.mimeType, "text/gemini")
        XCTAssertEqual(fixture.session.pageSnapshot?.url, fixture.b)
        XCTAssertEqual(fixture.session.pageSnapshot?.meta, "image/png")
        XCTAssertNotEqual(fixture.session.pageSnapshot?.entryID, snapshot.entryID)
        fixture.session.showInternalPage(.bookmarks)
        XCTAssertNil(fixture.session.pageSnapshot?.status)
        XCTAssertNil(fixture.session.pageSnapshot?.serverIdentity)
        XCTAssertEqual(fixture.session.pageSnapshot?.body, Data())
    }

    @MainActor
    func testGeneratedFailureCommitsItsOwnResponseMetadata() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        await fixture.load(fixture.a, mime: "text/plain", bytes: Data("first".utf8))
        fixture.session.openLink(fixture.b)
        await fixture.source.waitForRequests(2)
        fixture.source.send(1, status: 51, meta: "Fixture missing")
        await fixture.wait { !fixture.session.isLoading }
        XCTAssertEqual(fixture.session.pageSnapshot?.url, fixture.b)
        XCTAssertEqual(fixture.session.pageSnapshot?.status, 51)
        XCTAssertEqual(fixture.session.pageSnapshot?.meta, "Fixture missing")
        XCTAssertFalse(fixture.session.canSavePage)
    }

    @MainActor
    func testOldImageMenuCannotActOnReplacementDocumentWithReusedLinkIdentity() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        let image = URL(string: "gemini://example.invalid/image.png")!
        let bytes = Data("=> \(image.absoluteString) Image\n".utf8)
        let renderer = BrowserDocumentRenderer(style: BrowserContentStyle(css: "", palette: .fallback, appearance: .dark))
        _ = renderer.start(kind: .gemtext, at: fixture.a)
        let fragment = renderer.render(.gemtext(.link(destination: image.absoluteString, label: "Image")),
            at: fixture.a, preferences: BrowserPreferences(), imagesPaused: true)
        let identifier = try XCTUnwrap(fragment.expandableLink?.identifier)
        await fixture.load(fixture.a, mime: "text/gemini", bytes: bytes)
        let oldDocument = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.load(fixture.b, mime: "text/gemini", bytes: bytes)
        let current = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        XCTAssertEqual(fixture.session.inlineImageIsExpanded(line: identifier, url: image), false)
        fixture.session.toggleInlineImage(lineIdentifier: identifier, url: image, documentURL: oldDocument)
        XCTAssertTrue(fixture.session.restorationState.entries.last!.presentation.expandedImages.isEmpty)
        fixture.session.toggleInlineImage(lineIdentifier: identifier, url: image, documentURL: current)
        XCTAssertEqual(fixture.session.restorationState.entries.last!.presentation.expandedImages, [image])
    }

    @MainActor
    func testAutoloadDoesNotCreateAnImageUntilTheResponseCompletes() async throws {
        // Queued and partial responses previously inserted an empty figure and filename.
        let fixture = SessionFixture(loadsImages: true)
        defer { fixture.close() }
        let bytes = Data("=> image.png Photograph\n".utf8)
        await fixture.load(fixture.a, mime: "text/gemini", bytes: bytes)
        let document = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        let image = URL(string: "image.png", relativeTo: fixture.a)!.absoluteURL
        fixture.session.handleInlineImageMessage(lineIdentifier: "mt-link-1", url: image, action: "load", documentURL: document)
        await fixture.source.waitForRequests(2)
        XCTAssertTrue(fixture.surface.insertedImages.isEmpty)
        XCTAssertTrue(fixture.surface.imageResponses.isEmpty)
        fixture.source.send(1, status: 20, meta: "image/png", chunks: [Data([1])], completes: false)
        XCTAssertTrue(fixture.surface.insertedImages.isEmpty)
        fixture.source.complete(1)
        await fulfillment(of: [fixture.surface.imageFinished], timeout: 2)
        XCTAssertEqual(fixture.surface.insertedImages.count, 1)
        XCTAssertEqual(fixture.surface.imageResponses.first?.body, Data([1]))
        XCTAssertEqual(fixture.session.sourceBytes, bytes)
        XCTAssertEqual(fixture.session.inlineImageIsExpanded(line: "mt-link-1", url: image), true)
    }

    @MainActor
    func testAutoloadFailuresLeaveNoFigureOrPersistedExpansion() async throws {
        // Failures must preserve navigation and source, rather than silently leave
        // an expanded/broken image that history restoration tries to load again.
        let failures: [(Int?, String, GeminiTransportError?)] = [
            (30, "gemini://other.invalid/image.png", nil),
            (20, "text/gemini", nil),
            (10, "Enter input", nil),
            (60, "Certificate required", nil),
            (51, "Not found", nil),
            (nil, "", .connectionFailed(.dnsRecordNotFound)),
            (nil, "", .connectionFailed(.connectionRefused)),
            (nil, "", .connectionFailed(.tlsHandshakeFailed)),
            (nil, "", .trustDeclined),
            (nil, "", .responseTimedOut)
        ]
        for (status, meta, error) in failures {
            let fixture = SessionFixture(loadsImages: true)
            defer { fixture.close() }
            let bytes = Data("=> image.png Photograph\n".utf8)
            await fixture.load(fixture.a, mime: "text/gemini", bytes: bytes)
            let document = try XCTUnwrap(fixture.session.activeWebDocumentURL)
            let image = URL(string: "image.png", relativeTo: fixture.a)!.absoluteURL
            // Manual expansion is persisted before retrieval, so failure must clear it too.
            fixture.session.toggleInlineImage(lineIdentifier: "mt-link-1", url: image, documentURL: document)
            await fixture.source.waitForRequests(2)
            if let error { fixture.source.fail(1, error) }
            else if let status { fixture.source.send(1, status: status, meta: meta) }
            await fulfillment(of: [fixture.surface.imageFinished], timeout: 2)
            XCTAssertTrue(fixture.surface.insertedImages.isEmpty)
            XCTAssertTrue(fixture.surface.imageResponses.isEmpty)
            XCTAssertEqual(fixture.source.requestCount, 2, "A cross-capsule redirect must not be contacted")
            XCTAssertEqual(fixture.session.sourceBytes, bytes)
            XCTAssertEqual(fixture.session.inlineImageIsExpanded(line: "mt-link-1", url: image), false)
            XCTAssertTrue(fixture.session.restorationState.entries.last!.presentation.expandedImages.isEmpty)
            let message = try XCTUnwrap(fixture.surface.imageFailures.last)
            XCTAssertTrue(message.contains("Open the link"))
            if let status, status != 20 && status != 30 { XCTAssertTrue(message.contains(String(status))) }
        }
    }

    @MainActor
    func testDecodingFailureClearsExpansionAndStopIgnoresLateResponse() async throws {
        let fixture = SessionFixture(loadsImages: true)
        defer { fixture.close() }
        fixture.surface.decodesImages = false
        await fixture.load(fixture.a, mime: "text/gemini", bytes: Data("=> image.png Image\n".utf8))
        let document = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        let image = URL(string: "image.png", relativeTo: fixture.a)!.absoluteURL
        fixture.session.toggleInlineImage(lineIdentifier: "mt-link-1", url: image, documentURL: document)
        await fixture.source.waitForRequests(2)
        fixture.source.send(1, status: 20, meta: "image/png", chunks: [Data([1, 2])])
        await fulfillment(of: [fixture.surface.imageFinished], timeout: 2)
        XCTAssertTrue(fixture.surface.imageFailures.last?.contains("decoded") == true)
        XCTAssertEqual(fixture.session.inlineImageIsExpanded(line: "mt-link-1", url: image), false)
        fixture.session.toggleInlineImage(lineIdentifier: "mt-link-1", url: image, documentURL: document)
        await fixture.source.waitForRequests(3)
        fixture.session.stop()
        await fixture.source.waitForTermination(2)
        fixture.source.send(2, status: 20, meta: "image/png", chunks: [Data([1])])
        XCTAssertEqual(fixture.surface.insertedImages.count, 1, "Stopped requests cannot reach presentation")
        XCTAssertEqual(fixture.surface.imageFailures.count, 1, "Cancellation must not become a failure")
    }

    @MainActor
    func testHistoryPreviewHasIndependentSurfaceAndCommitsOnlyOnAcceptance() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        await fixture.load(fixture.a, mime: "text/gemini", bytes: Data("# First\n".utf8))
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data("second".utf8))
        let document = fixture.session.activeWebDocumentURL
        let prepared = await fixture.session.prepareHistoryPreview(direction: .back)
        let token = try XCTUnwrap(prepared)
        XCTAssertEqual(fixture.session.activeWebDocumentURL, document)
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
        XCTAssertEqual(fixture.source.requestCount, 2)
        fixture.session.cancelHistoryPreview()
        fixture.session.acceptHistoryPreview(id: token)
        XCTAssertEqual(fixture.session.committedURL, fixture.b)
        let preparedAgain = await fixture.session.prepareHistoryPreview(direction: .back)
        let accepted = try XCTUnwrap(preparedAgain)
        fixture.session.acceptHistoryPreview(id: accepted)
        XCTAssertEqual(fixture.session.committedURL, fixture.a)
        XCTAssertEqual(fixture.source.requestCount, 2)
    }

    @MainActor
    func testLatePresentationCompletionCannotRevealReplacementDocument() async throws {
        let fixture = SessionFixture()
        defer { fixture.close() }
        fixture.surface.holdsLoadCompletion = true
        await fixture.load(fixture.a, mime: "text/plain", bytes: Data("first".utf8))
        let oldDocument = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForHeldLoad(oldDocument)
        await fixture.load(fixture.b, mime: "text/plain", bytes: Data("second".utf8))
        let replacement = try XCTUnwrap(fixture.session.activeWebDocumentURL)
        await fixture.surface.waitForHeldLoad(replacement)
        fixture.surface.releaseLoad(oldDocument)
        await fixture.surface.waitForCompletedLoad(oldDocument)
        XCTAssertFalse(fixture.session.hasPresentedInitialDocument)
        XCTAssertEqual(fixture.session.activeWebDocumentURL, replacement)
        fixture.surface.releaseLoad(replacement)
        await fixture.wait { fixture.session.hasPresentedInitialDocument }
    }

    @MainActor
    func testLocalFilesDataImagesAndInternalPagesAllAbandonPendingRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.gmi")
        let bytes = Data("# Local fixture\n".utf8)
        try bytes.write(to: file)
        for destination in [file, URL(string: "data:image/png;base64,AQID")!, InternalPage.allCases[0].url] {
            let fixture = SessionFixture()
            defer { fixture.close() }
            fixture.session.openLink(fixture.a)
            await fixture.source.waitForRequests(1)
            if let page = InternalPage.page(for: destination) { fixture.session.showInternalPage(page) }
            else { fixture.session.openLink(destination) }
            await fixture.source.waitForTermination(0)
            fixture.source.send(0, status: 20, meta: "text/plain", chunks: [Data("late".utf8)])
            XCTAssertEqual(fixture.session.committedURL, destination)
            XCTAssertEqual(fixture.session.restorationState.history, [destination])
            if destination == file { XCTAssertEqual(fixture.session.sourceBytes, bytes) }
        }
    }
}

@MainActor
private final class SessionFixture {
    let a = URL(string: "gemini://example.invalid/a")!
    let b = URL(string: "gemini://example.invalid/b")!
    let source = SessionEventSource()
    let surface = SessionPresentationSurface()
    let session: BrowserSession
    var visits: [(URL, String?)] = []

    init(restoredState: RestoredTabState? = nil, loadsImages: Bool = false,
         identity: GeminiRetrievalIdentity<ClientTLSIdentity>? = nil) {
        let source = source
        let authenticatedURL = b
        let retriever = GeminiResourceRetriever<ClientTLSIdentity>(
            transportEvents: { target, credential, _, _ in
                if target.url == authenticatedURL, let identity {
                    XCTAssertTrue(credential === identity.credential)
                } else { XCTAssertNil(credential) }
                return source.events(target)
            }, cache: nil, resolveIdentity: { $0 == authenticatedURL ? identity : nil }, authorizeTrust: { _, _ in true }
        )
        var services = BrowserSessionServices(preferences: {
            BrowserPreferences(sameCapsuleImageLoading: loadsImages ? .whenVisible : .off)
        }, retriever: retriever)
        if loadsImages {
            services.imageLoader = GeminiImageLoader(cache: nil, transportEvents: { target, _, _, _ in
                source.events(target)
            }, clock: GeminiImageClock(now: { .now }, sleep: { _ in try Task.checkCancellation() }))
        }
        var record: ((URL, String?) -> Void)?
        services.recordVisit = { record?($0, $1) }
        session = BrowserSession(services: services, presentation: surface, restoredState: restoredState)
        record = { [weak self] in self?.visits.append(($0, $1)) }
    }

    func close() { session.stop(); source.finishAll(); surface.finishAll() }

    func load(_ url: URL, mime: String, bytes: Data) async {
        let count = source.requestCount + 1
        session.openLink(url)
        await source.waitForRequests(count)
        source.send(count - 1, status: 20, meta: mime, chunks: [bytes])
        await wait { !self.session.isLoading }
    }

    func wait(_ predicate: @escaping @MainActor () -> Bool) async {
        let reached = XCTestExpectation(description: "Session reached expected state")
        var fulfilled = false
        let check = {
            if !fulfilled, predicate() { fulfilled = true; reached.fulfill() }
        }
        let observation = session.objectWillChange.sink { _ in Task { @MainActor in check() } }
        check()
        let result = await XCTWaiter.fulfillment(of: [reached], timeout: 2)
        observation.cancel()
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(predicate())
    }
}

@MainActor
private final class SessionPresentationSurface: BrowserPresentationSink {
    private var streams: [URL: AsyncThrowingStream<Data, any Error>] = [:]
    private var continuations: [AsyncThrowingStream<Data, any Error>.Continuation] = []
    var documents: [URL: Data] = [:]
    var previews: [Data] = []
    var restoredOffsets: [Double] = []
    var insertedImages: [String] = []
    var imageResponses: [ContentResponse] = []
    var imageFailures: [String] = []
    var decodesImages = true
    let imageFinished = XCTestExpectation(description: "Image reached terminal presentation state")
    var holdsLoadCompletion = false
    private var loadGates: [URL: AsyncStream<Void>.Continuation] = [:]
    private var heldLoads: Set<URL> = []
    private var completedLoads: Set<URL> = []
    private var loadObservers: [(URL, Bool, XCTestExpectation)] = []
    func createDocument() -> BrowserPresentationDocument {
        let stream = AsyncThrowingStream<Data, any Error>.makeStream()
        let url = URL(string: "fixture-document://document/\(UUID())")!
        streams[url] = stream.stream
        continuations.append(stream.continuation)
        return BrowserPresentationDocument(url: url, continuation: stream.continuation)
    }
    func invalidateDocument() {}
    func loadDocument(at url: URL) async throws {
        guard let stream = streams.removeValue(forKey: url) else { throw URLError(.resourceUnavailable) }
        for try await bytes in stream { documents[url, default: Data()].append(bytes) }
        if holdsLoadCompletion {
            let gate = AsyncStream<Void>.makeStream()
            loadGates[url] = gate.continuation
            heldLoads.insert(url)
            notifyLoads()
            for await _ in gate.stream {}
        }
        completedLoads.insert(url)
        notifyLoads()
    }
    func updateDocument(_ update: BrowserDocumentUpdate, at url: URL) async {
        if case .restoreScroll(let offset) = update { restoredOffsets.append(offset) }
        if case .imageFailure(_, let message) = update {
            imageFailures.append(message)
            imageFinished.fulfill()
        }
    }
    func createImageResource() -> BrowserPresentationResource {
        BrowserPresentationResource(url: URL(string: "fixture-resource://image/\(UUID())")!, finish: { [weak self] result in
            if case .success(let response) = result { self?.imageResponses.append(response) }
        })
    }
    func insertImage(_ figure: String, after line: String, at url: URL) async -> Bool {
        XCTAssertFalse(imageResponses.isEmpty, "Bytes must be available before decoding starts")
        insertedImages.append(figure)
        if decodesImages { imageFinished.fulfill() }
        return decodesImages
    }
    func showHistoryPreview(_ data: Data, entry: BackForwardEntry) async throws { previews.append(data) }
    func discardHistoryPreview() { previews.removeAll() }
    func finishAll() {
        for continuation in continuations { continuation.finish() }
        for gate in loadGates.values { gate.finish() }
        streams.removeAll()
    }
    func releaseLoad(_ url: URL) { loadGates.removeValue(forKey: url)?.finish() }
    func waitForHeldLoad(_ url: URL) async { await waitForLoad(url, completed: false) }
    func waitForCompletedLoad(_ url: URL) async { await waitForLoad(url, completed: true) }
    private func waitForLoad(_ url: URL, completed: Bool) async {
        let reached = XCTestExpectation(description: "Presentation completion gate")
        loadObservers.append((url, completed, reached))
        notifyLoads()
        let result = await XCTWaiter.fulfillment(of: [reached], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
    private func notifyLoads() {
        let ready = loadObservers.filter { $0.1 ? completedLoads.contains($0.0) : heldLoads.contains($0.0) }
        loadObservers.removeAll { $0.1 ? completedLoads.contains($0.0) : heldLoads.contains($0.0) }
        for (_, _, observer) in ready { observer.fulfill() }
    }
}

private final class SessionEventSource: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [(GeminiRequestTarget, AsyncThrowingStream<GeminiTransportEvent, any Error>.Continuation)] = []
    private var terminated = Set<Int>()
    private var requestWaiters: [(Int, XCTestExpectation)] = []
    private var terminationWaiters: [(Int, XCTestExpectation)] = []
    var requestCount: Int { lock.withLock { requests.count } }
    var targets: [GeminiRequestTarget] { lock.withLock { requests.map(\.0) } }
    func events(_ target: GeminiRequestTarget) -> AsyncThrowingStream<GeminiTransportEvent, any Error> {
        let stream = AsyncThrowingStream<GeminiTransportEvent, any Error>.makeStream()
        let index = lock.withLock {
            let index = requests.count
            requests.append((target, stream.continuation))
            let ready = requestWaiters.filter { requests.count >= $0.0 }
            requestWaiters.removeAll { requests.count >= $0.0 }
            for (_, waiter) in ready { waiter.fulfill() }
            return index
        }
        stream.continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                terminated.insert(index)
                let ready = terminationWaiters.filter { $0.0 == index }
                terminationWaiters.removeAll { $0.0 == index }
                for (_, waiter) in ready { waiter.fulfill() }
            }
        }
        return stream.stream
    }
    func send(_ index: Int, status: Int, meta: String, chunks: [Data] = [], completes: Bool = true) {
        guard let continuation = lock.withLock({ requests.indices.contains(index) ? requests[index].1 : nil }) else {
            XCTFail("Missing controlled request"); return
        }
        continuation.yield(.responseHeader(try! GeminiResponseHeader(status: status, meta: meta)))
        for chunk in chunks { continuation.yield(.body(chunk)) }
        if completes { continuation.yield(.completed); continuation.finish() }
    }
    func complete(_ index: Int) {
        let continuation = lock.withLock { requests[index].1 }
        continuation.yield(.completed)
        continuation.finish()
    }
    func sendBody(_ index: Int, _ bytes: Data) { lock.withLock { requests[index].1 }.yield(.body(bytes)) }
    func identity(_ index: Int, _ identity: PresentedServerIdentity) { lock.withLock { requests[index].1 }.yield(.serverIdentity(identity)) }
    func fail(_ index: Int, _ error: any Error) { lock.withLock { requests[index].1 }.finish(throwing: error) }
    func finishAll() { for request in lock.withLock({ requests }) { request.1.finish() } }
    func waitForRequests(_ count: Int) async {
        let reached = XCTestExpectation(description: "Controlled requests: \(count)")
        lock.withLock {
            if requests.count >= count { reached.fulfill() } else { requestWaiters.append((count, reached)) }
        }
        let result = await XCTWaiter.fulfillment(of: [reached], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
    func waitForTermination(_ index: Int) async {
        let reached = XCTestExpectation(description: "Controlled request terminated")
        lock.withLock {
            if terminated.contains(index) { reached.fulfill() } else { terminationWaiters.append((index, reached)) }
        }
        let result = await XCTWaiter.fulfillment(of: [reached], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
}
