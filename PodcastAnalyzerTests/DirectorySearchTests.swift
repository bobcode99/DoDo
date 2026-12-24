//
//  DirectorySearchTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import Testing

@testable import PodcastAnalyzer

/// A directory that is offline for search, and lists one show only in a
/// regional store.
private nonisolated final class StubDirectory: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.path() == "/lookup" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let body = url.query()?.contains("country=") == true
            ? #"{"resultCount":1,"results":[{"collectionId":1,"collectionName":"Regional","artistName":"A"}]}"#
            : #"{"resultCount":0,"results":[]}"#
        client?.urlProtocol(self, didReceive: URLResponse(), cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite("Directory search")
struct DirectorySearchTests {

    private var service: ApplePodcastService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDirectory.self]
        return ApplePodcastService(session: URLSession(configuration: configuration))
    }

    @Test("A query keeps its &, + and = and names the store", arguments: ["Q&A", "C++", "a=b"])
    func queryIsEncoded(_ term: String) throws {
        let url = try #require(
            ApplePodcastService.searchURL(term: term, entity: "podcast", limit: 20, country: "tw"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "term" }?.value == term)
        #expect(components.queryItems?.first { $0.name == "country" }?.value == "tw")
        #expect(!url.absoluteString.contains("+"))
    }

    @Test("A show the US store does not list is looked up again in the chosen region")
    func lookupFallsBackToRegion() async throws {
        let podcast = try await service.lookupPodcast(collectionId: "1")
        #expect(podcast?.collectionName == "Regional")
    }

    @Test("A failed search reports the error against its query, not as an empty result")
    func failureIsReported() async throws {
        let viewModel = PodcastSearchViewModel(service: service)
        viewModel.searchText = "news"
        viewModel.performSearch()
        #expect(viewModel.searchedText != "news")
        for _ in 0..<200 where viewModel.isLoading {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(viewModel.searchedText == "news")
        #expect(viewModel.errorMessage != nil)
    }
}
