import Foundation
import MajorTomCore
import Synchronization
import WebKit
import XCTest
@testable import MajorTomAppKitSupport

final class BrowserWebPresentationTests: XCTestCase {
    @MainActor
    func testForwardReplacesErrorPageWithAuthenticatedUnsupportedContent() async throws {
        // Regression: Forward changed the address but left the previous error on screen.
        let keychain = ClientCertificateKeychain(namespace: "history-presentation-test")
        let descriptor = try keychain.create(ClientCertificateCreationRequest(
            commonName: "History Presentation Test \(UUID().uuidString)", validUntil: Date().addingTimeInterval(86_400)
        ))
        defer { try? keychain.delete(id: descriptor.id) }
        let identity = GeminiRetrievalIdentity(descriptor: descriptor, credential: try keychain.identity(for: descriptor.id))
        for appearance in [ContentThemeAppearance.light, .dark] {
            let errorURL = URL(string: "gemini://example.invalid/image-0.png")!
            let unsupportedURL = URL(string: "gemini://other.invalid/publickey.pgp")!
            let bytes = Data([0x00, 0xFF, 0x80, 0x41])
            let requests = Mutex(0)
            let observer = HistoryDocumentObserver()
            let controller = WKUserContentController()
            controller.add(observer, contentWorld: .defaultClient, name: "historyTestDocument")
            controller.addUserScript(WKUserScript(source: """
                window.webkit.messageHandlers.historyTestDocument.postMessage(document.body.innerText);
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            let presentation = BrowserWebPresentation(userContentController: controller)
            let retriever = GeminiResourceRetriever<ClientTLSIdentity>(
                transportEvents: { target, _, _, _ in
                    requests.withLock { $0 += 1 }
                    return AsyncThrowingStream { continuation in
                        if target.url == errorURL {
                            continuation.finish(throwing: URLError(.cannotFindHost))
                        } else {
                            continuation.yield(.responseHeader(try! GeminiResponseHeader(status: 20, meta: "application/pgp-keys")))
                            continuation.yield(.body(bytes))
                            continuation.yield(.completed)
                            continuation.finish()
                        }
                    }
                }, cache: nil, resolveIdentity: { $0 == unsupportedURL ? identity : nil }, authorizeTrust: { _, _ in true }
            )
            var services = BrowserSessionServices(preferences: { BrowserPreferences() }, retriever: retriever)
            services.backForwardCache = BackForwardCacheStore(database: try BackForwardCacheDatabase(inMemory: ()))
            services.contentStyle = { _, _, _ in
                BrowserContentStyle(css: ContentThemeStylesheets.base, palette: .fallback, appearance: appearance)
            }
            let session = BrowserSession(services: services, presentation: presentation)
            defer { session.close(); controller.removeAllScriptMessageHandlers() }

            await observer.waitForDocument { session.openLink(errorURL) }
            XCTAssertTrue(observer.text.contains("Could Not Open Capsule"))
            await observer.waitForDocument { session.openLink(unsupportedURL) }
            XCTAssertTrue(observer.text.contains("Unsupported Content"))
            let unsupportedText = observer.text
            await observer.waitForDocument { session.goBack() }
            XCTAssertTrue(observer.text.contains("Could Not Open Capsule"))
            await observer.waitForDocument { session.goForward() }
            XCTAssertEqual(observer.text, unsupportedText)
            XCTAssertEqual(session.committedURL, unsupportedURL)
            XCTAssertTrue(session.sourceBytes.isEmpty)
            XCTAssertEqual(requests.withLock { $0 }, 3)
            let displayedText = try await presentation.page.callJavaScript("return document.body.innerText") as? String
            XCTAssertEqual(displayedText, unsupportedText)
        }
    }
}

@MainActor
private final class HistoryDocumentObserver: NSObject, WKScriptMessageHandler {
    var text = ""
    private var pendingLoad: XCTestExpectation?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        text = message.body as? String ?? ""
        pendingLoad?.fulfill()
        pendingLoad = nil
    }

    func waitForDocument(_ action: () -> Void) async {
        let loaded = XCTestExpectation(description: "WebKit presented the replacement document")
        pendingLoad = loaded
        action()
        let result = await XCTWaiter.fulfillment(of: [loaded], timeout: 5)
        XCTAssertEqual(result, .completed)
        pendingLoad = nil
    }
}
