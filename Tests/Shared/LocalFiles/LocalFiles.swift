import XCTest

struct LocalFiles {
  let origin: String
  private let token = "putilator-token"

  init() throws {
    guard let value = ProcessInfo.processInfo.environment["PUTIO_LOCAL_PORT"] else {
      throw XCTSkip("local-files runs only from the harness")
    }
    let port = try XCTUnwrap(UInt16(value))
    XCTAssertGreaterThan(port, 0)
    origin = "http://127.0.0.1:\(port)"
  }

  var arguments: [String] {
    ["--putio-local-server", origin, "--putio-local-server-token", token]
  }

  private struct Page: Decodable {
    let files: [Item]
    let cursor: String?
  }

  @MainActor
  func verifyRestored(in app: XCUIApplication) async throws {
    let rows = app.descendants(matching: .any).matching(identifier: "files.item.11")
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(rows.count, 1)
    XCTAssertTrue(rows.firstMatch.label.contains("Northbound"))
    try await check(inTrash: false)
  }

  private struct Item: Decodable, Equatable {
    let id: Int
    let parentID: Int
    let name: String

    enum CodingKeys: String, CodingKey {
      case id, name
      case parentID = "parent_id"
    }
  }

  private func read(_ path: String) async throws -> [Item] {
    let url = try XCTUnwrap(URL(string: "\(origin)/v2/\(path)"))
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
    XCTAssertEqual(response.url, url)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    let page = try JSONDecoder().decode(Page.self, from: data)
    XCTAssertNil(page.cursor)
    return page.files
  }

  func check(inTrash: Bool, line: UInt = #line) async throws {
    let root = try await read("files/list?parent_id=0")
    let films = try await read("files/list?parent_id=10")
    let trash = try await read("trash/list")
    let file = Item(id: 11, parentID: 10, name: "Northbound.srt")
    XCTAssertEqual(root, [Item(id: 10, parentID: 0, name: "Films")], line: line)
    XCTAssertEqual(films, inTrash ? [] : [file], line: line)
    XCTAssertEqual(trash, inTrash ? [file] : [], line: line)
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}
