import Foundation

struct VikunjaProject: Sendable, Equatable {
  let id: Int
  let title: String
  let description: String
  let parentProjectID: Int
  let hexColor: String
  let isArchived: Bool
  let isFavorite: Bool
}

struct VikunjaLabel: Sendable, Equatable {
  let id: Int
  let title: String
  let hexColor: String
}

struct VikunjaTask: Sendable, Equatable {
  let id: Int
  let title: String
  let description: String
  let done: Bool
  let dueDate: Date?
  let priority: Int
  let projectID: Int
  let identifier: String
  let labels: [VikunjaLabel]
  let updatedAt: Date?

  /// Vikunja priorities: higher numbers are more urgent.
  var priorityName: String? {
    switch priority {
    case 1: return "Low"
    case 2: return "Medium"
    case 3: return "High"
    case 4: return "Urgent"
    case 5: return "Do now"
    default: return nil
    }
  }
}

/// Normalizes the user-entered server URL into API and web bases.
struct VikunjaServerConfiguration: Sendable, Equatable {
  let apiBaseURL: URL
  let webBaseURL: URL

  init(baseURLString: String) throws {
    let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw VikunjaAPIError.missingServerURL }

    let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard var components = URLComponents(string: withScheme),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty
    else {
      throw VikunjaAPIError.invalidServerURL
    }
    // The API token travels in every request header, so plain HTTP is only allowed on this Mac.
    guard scheme == "https" || Self.isLoopback(host: host) else {
      throw VikunjaAPIError.insecureServerURL
    }

    components.query = nil
    components.fragment = nil
    var path = components.path
    while path.hasSuffix("/") { path.removeLast() }
    if path.lowercased().hasSuffix("/api/v1") {
      path = String(path.dropLast("/api/v1".count))
    }
    components.path = path

    guard let webBaseURL = components.url else { throw VikunjaAPIError.invalidServerURL }
    self.webBaseURL = webBaseURL
    self.apiBaseURL = webBaseURL.appending(path: "api/v1")
  }

  /// True only for `localhost` and literal loopback addresses (127.0.0.0/8 and ::1). A DNS name
  /// that merely looks like one, such as `127.example.com`, is not loopback.
  static func isLoopback(host: String) -> Bool {
    var literal = host.lowercased()
    if literal.hasPrefix("["), literal.hasSuffix("]") {
      literal = String(literal.dropFirst().dropLast())
    }
    if literal == "localhost" { return true }

    // Strict dotted quad: exactly four decimal octets, the first being 127.
    let octets = literal.split(separator: ".", omittingEmptySubsequences: false)
    if octets.count == 4,
      octets.allSatisfy({ part in
        // No leading zeros: the system resolver doesn't read `08` as an address octet.
        !part.isEmpty && part.count <= 3 && part.allSatisfy { $0.isASCII && $0.isNumber }
          && (part.count == 1 || part.first != "0") && Int(part)! <= 255
      })
    {
      return octets[0] == "127"
    }

    var address = in6_addr()
    guard literal.contains(":"), inet_pton(AF_INET6, literal, &address) == 1 else { return false }
    var loopback = in6addr_loopback
    return memcmp(&address, &loopback, MemoryLayout<in6_addr>.size) == 0
  }

  /// Scheme, host, and port identify where the API token may be sent.
  static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    func port(_ url: URL) -> Int? {
      url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil)
    }
    guard let lhsScheme = lhs.scheme?.lowercased(), let lhsHost = lhs.host?.lowercased() else {
      return false
    }
    return lhsScheme == rhs.scheme?.lowercased() && lhsHost == rhs.host?.lowercased()
      && port(lhs) == port(rhs)
  }

  func taskURL(id: Int) -> URL {
    webBaseURL.appending(path: "tasks/\(id)")
  }

  func projectURL(id: Int) -> URL {
    webBaseURL.appending(path: "projects/\(id)")
  }
}

enum VikunjaAPIError: LocalizedError, Equatable {
  case missingConnection
  case missingServerURL
  case invalidServerURL
  case insecureServerURL
  case invalidToken
  case missingScope
  case notFound
  case rateLimited
  case unexpectedStatus(Int, String?)
  case decoding
  case projectNotFound(String)
  case redirectRefused
  case incompleteListing
  case connectionTokenUnavailable(String)
  case defaultConnectionMissing

  var title: String {
    switch self {
    case .missingConnection: return "Connect Vikunja"
    case .missingServerURL: return "Vikunja URL missing"
    case .invalidServerURL: return "Invalid Vikunja URL"
    case .insecureServerURL: return "Vikunja URL must use HTTPS"
    case .invalidToken: return "Invalid Vikunja token"
    case .missingScope: return "Token missing permissions"
    case .notFound: return "Not found in Vikunja"
    case .rateLimited: return "Vikunja rate limit reached"
    case .unexpectedStatus: return "Vikunja request failed"
    case .decoding: return "Vikunja response error"
    case .projectNotFound: return "Default project not found"
    case .redirectRefused: return "Vikunja redirect refused"
    case .incompleteListing: return "Vikunja list incomplete"
    case .connectionTokenUnavailable: return "Reconnect Vikunja"
    case .defaultConnectionMissing: return "Choose a default Vikunja connection"
    }
  }

  var errorDescription: String? {
    switch self {
    case .missingConnection:
      return "Add a Vikunja connection in extension settings and try again."
    case .missingServerURL:
      return "Enter your Vikunja server URL in the connection settings."
    case .invalidServerURL:
      return "Use a full URL such as https://tasks.example.com."
    case .insecureServerURL:
      return "Your API token would be sent unencrypted over HTTP. Change the URL to https://."
    case .invalidToken:
      return "Update the API token in extension settings and try again."
    case .missingScope:
      return "Create a token with read and write access to Projects and Tasks."
    case .notFound:
      return "The task or project no longer exists."
    case .rateLimited:
      return "Try again in a moment."
    case .unexpectedStatus(let code, let message):
      if let message, !message.isEmpty {
        return "Vikunja returned HTTP \(code): \(message)"
      }
      return "Vikunja returned HTTP \(code)."
    case .decoding:
      return "Could not parse the Vikunja response."
    case .projectNotFound(let name):
      return "No project matches “\(name)”. Change the default project in extension settings."
    case .redirectRefused:
      return
        "The server redirected to a different address, so the API token was not sent. Check the Vikunja URL in the connection settings."
    case .incompleteListing:
      return "Vikunja stopped returning results before the end of the list. Try again."
    case .connectionTokenUnavailable(let name):
      return
        "The API token for “\(name)” could not be read, so nothing was sent. Reconnect it in extension settings, or choose another default connection."
    case .defaultConnectionMissing:
      return
        "The default connection no longer exists, so nothing was sent. Choose a default connection in extension settings."
    }
  }
}

/// A task listing plus whether more matching tasks exist past the fetch limit.
struct VikunjaTaskListing: Sendable, Equatable {
  let tasks: [VikunjaTask]
  let isTruncated: Bool
}

struct VikunjaAPIClient: Sendable {
  static let nullDateString = "0001-01-01T00:00:00Z"
  static let perPage = 50
  /// Task listings stop after this many pages (300 tasks) and report `isTruncated`.
  static let maxTaskPages = 6
  /// Search results stop after this many pages (100 tasks) and report `isTruncated`.
  static let maxSearchPages = 2
  /// Safety stop for listings that should be complete (projects).
  private static let maxPagesUnbounded = 1_000
  static let requestTimeout: TimeInterval = 20

  /// Ephemeral, so responses, cookies, and credentials are never written to disk. Requests
  /// fail after `requestTimeout` without data, and after 60 seconds whatever happens.
  static let defaultSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = requestTimeout
    configuration.timeoutIntervalForResource = 60
    return URLSession(configuration: configuration)
  }()

  let server: VikunjaServerConfiguration
  private let token: String
  private let session: URLSession

  init(connection: VikunjaConnection, session: URLSession = VikunjaAPIClient.defaultSession) throws {
    self.token = connection.accessToken
    self.server = try VikunjaServerConfiguration(baseURLString: connection.record.baseURLString)
    self.session = session
  }

  init(server: VikunjaServerConfiguration, token: String, session: URLSession = VikunjaAPIClient.defaultSession) {
    self.server = server
    self.token = token
    self.session = session
  }

  // MARK: Projects

  func fetchProjects() async throws -> [VikunjaProject] {
    let (payloads, isTruncated) = try await fetchPaged(
      path: "projects", queryItems: [], maxPages: Self.maxPagesUnbounded)
    // Projects are targets for new tasks, so a partial list is an error, not a shorter list.
    guard !isTruncated else { throw VikunjaAPIError.incompleteListing }
    return payloads.compactMap(Self.parseProject)
      .filter { $0.id > 0 && !$0.isArchived }
  }

  // MARK: Tasks

  private static let openTaskQuery = [
    URLQueryItem(name: "filter", value: "done = false"),
    URLQueryItem(name: "sort_by", value: "due_date"),
    URLQueryItem(name: "order_by", value: "asc"),
  ]

  /// Open tasks across every project the token can see, soonest due first.
  func fetchOpenTasks() async throws -> VikunjaTaskListing {
    try await fetchTaskListing(path: "tasks", queryItems: Self.openTaskQuery, maxPages: Self.maxTaskPages)
  }

  /// Open tasks in one project, soonest due first.
  func fetchOpenTasks(projectID: Int) async throws -> VikunjaTaskListing {
    try await fetchTaskListing(
      path: "projects/\(projectID)/tasks", queryItems: Self.openTaskQuery, maxPages: Self.maxTaskPages)
  }

  /// Server-side text search over open tasks (title and description).
  func searchOpenTasks(query: String) async throws -> VikunjaTaskListing {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return try await fetchOpenTasks() }
    return try await fetchTaskListing(
      path: "tasks",
      queryItems: [URLQueryItem(name: "s", value: trimmed)] + Self.openTaskQuery,
      maxPages: Self.maxSearchPages
    )
  }

  private func fetchTaskListing(
    path: String, queryItems: [URLQueryItem], maxPages: Int
  ) async throws -> VikunjaTaskListing {
    let (payloads, isTruncated) = try await fetchPaged(
      path: path, queryItems: queryItems, maxPages: maxPages)
    return VikunjaTaskListing(tasks: payloads.compactMap(Self.parseTask), isTruncated: isTruncated)
  }

  func fetchTask(id: Int) async throws -> [String: Any] {
    try await requestObject(path: "tasks/\(id)", method: "GET")
  }

  /// Vikunja resets omitted fields on update, so send the full task back with `done` changed.
  func setTaskDone(id: Int, done: Bool) async throws -> VikunjaTask {
    var payload = try await fetchTask(id: id)
    payload["done"] = done
    let updated = try await requestObject(path: "tasks/\(id)", method: "POST", body: payload)
    guard let task = Self.parseTask(updated) else { throw VikunjaAPIError.decoding }
    return task
  }

  func createTask(title: String, projectID: Int) async throws -> VikunjaTask {
    let created = try await requestObject(
      path: "projects/\(projectID)/tasks",
      method: "PUT",
      body: ["title": title]
    )
    guard let task = Self.parseTask(created) else { throw VikunjaAPIError.decoding }
    return task
  }

  // MARK: Requests

  /// Follows Vikunja's `x-pagination-total-pages` header, which is authoritative: servers may
  /// cap the page size below `perPage`, so a short page does not mean the last page. Without a
  /// usable header, pages are fetched until one comes back empty or repeats rows already seen.
  /// `isTruncated` is true whenever the listing stops before the server's last page.
  private func fetchPaged(
    path: String,
    queryItems: [URLQueryItem],
    maxPages: Int
  ) async throws -> (items: [[String: Any]], isTruncated: Bool) {
    var collected: [[String: Any]] = []
    var seenIDs = Set<Int>()
    for page in 1...max(1, maxPages) {
      let items = queryItems + [
        URLQueryItem(name: "per_page", value: "\(Self.perPage)"),
        URLQueryItem(name: "page", value: "\(page)"),
      ]
      let (data, response) = try await perform(path: path, method: "GET", queryItems: items)
      guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw VikunjaAPIError.decoding
      }
      // Rows a server sends twice (one that ignores `page`, say) are kept once.
      let fresh = array.filter { row in
        guard let id = row["id"] as? Int else { return true }
        return seenIDs.insert(id).inserted
      }
      collected.append(contentsOf: fresh)

      // A proxy may merge repeated headers into "3, 3"; read the first value.
      let totalPages = response.value(forHTTPHeaderField: "x-pagination-total-pages")?
        .split(separator: ",").first
        .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      if let totalPages, totalPages >= 1 {
        if page >= totalPages { return (collected, false) }
        // An empty page before the announced end: stop rather than loop, and say so.
        if array.isEmpty { return (collected, true) }
      } else if fresh.isEmpty {
        return (collected, false)
      }
    }
    return (collected, true)
  }

  private func requestObject(
    path: String, method: String, body: [String: Any]? = nil
  ) async throws -> [String: Any] {
    let (data, _) = try await perform(path: path, method: method, queryItems: [], body: body)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw VikunjaAPIError.decoding
    }
    return object
  }

  /// Internal rather than private so the live tests can clean up after themselves.
  func perform(
    path: String,
    method: String,
    queryItems: [URLQueryItem],
    body: [String: Any]? = nil
  ) async throws -> (Data, HTTPURLResponse) {
    guard
      var components = URLComponents(
        url: server.apiBaseURL.appending(path: path), resolvingAgainstBaseURL: false)
    else { throw VikunjaAPIError.invalidServerURL }
    components.queryItems = queryItems.isEmpty ? nil : queryItems
    guard let url = components.url else { throw VikunjaAPIError.invalidServerURL }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = Self.requestTimeout
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Tuna-Vikunja-Extension", forHTTPHeaderField: "User-Agent")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }

    let redirectGuard = VikunjaRedirectGuard(origin: server.apiBaseURL)
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request, delegate: redirectGuard)
    } catch {
      // The guard cancels the request when it refuses a redirect.
      if redirectGuard.didRefuse { throw VikunjaAPIError.redirectRefused }
      throw error
    }
    guard let http = response as? HTTPURLResponse else {
      throw VikunjaAPIError.unexpectedStatus(-1, nil)
    }
    if redirectGuard.didRefuse { throw VikunjaAPIError.redirectRefused }
    guard (200...299).contains(http.statusCode) else {
      throw Self.mapError(status: http.statusCode, data: data)
    }
    return (data, http)
  }

  static func mapError(status: Int, data: Data) -> VikunjaAPIError {
    let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let message = payload?["message"] as? String
    switch status {
    case 401: return .invalidToken
    case 403: return .missingScope
    case 404: return .notFound
    case 429: return .rateLimited
    default: return .unexpectedStatus(status, message)
    }
  }

  // MARK: Parsing

  static func parseProject(_ payload: [String: Any]) -> VikunjaProject? {
    guard let id = payload["id"] as? Int, let title = payload["title"] as? String else {
      return nil
    }
    return VikunjaProject(
      id: id,
      title: title,
      description: payload["description"] as? String ?? "",
      parentProjectID: payload["parent_project_id"] as? Int ?? 0,
      hexColor: payload["hex_color"] as? String ?? "",
      isArchived: payload["is_archived"] as? Bool ?? false,
      isFavorite: payload["is_favorite"] as? Bool ?? false
    )
  }

  static func parseTask(_ payload: [String: Any]) -> VikunjaTask? {
    guard let id = payload["id"] as? Int, let title = payload["title"] as? String else {
      return nil
    }
    let labels = (payload["labels"] as? [[String: Any]] ?? []).compactMap { label -> VikunjaLabel? in
      guard let labelID = label["id"] as? Int, let labelTitle = label["title"] as? String else {
        return nil
      }
      return VikunjaLabel(
        id: labelID, title: labelTitle, hexColor: label["hex_color"] as? String ?? "")
    }
    return VikunjaTask(
      id: id,
      title: title,
      description: payload["description"] as? String ?? "",
      done: payload["done"] as? Bool ?? false,
      dueDate: parseDate(payload["due_date"] as? String),
      priority: payload["priority"] as? Int ?? 0,
      projectID: payload["project_id"] as? Int ?? 0,
      identifier: payload["identifier"] as? String ?? "",
      labels: labels,
      updatedAt: parseDate(payload["updated"] as? String)
    )
  }

  private static let dateFormatter = ISO8601DateFormatter()
  private static let fractionalDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  /// Vikunja encodes "no date" as year 1; treat that (and anything unparseable) as nil.
  static func parseDate(_ value: String?) -> Date? {
    guard let value, !value.isEmpty, !value.hasPrefix("0001-01-01") else { return nil }
    return dateFormatter.date(from: value) ?? fractionalDateFormatter.date(from: value)
  }
}

/// Keeps the bearer token on the configured origin: a redirect is followed only when it stays
/// on the same scheme, host, and port. Anything else (another host, or HTTPS to HTTP) is
/// refused: the request is cancelled before anything is sent to the new address, and fails
/// with `redirectRefused`.
final class VikunjaRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let origin: URL
  private let lock = NSLock()
  private var refused = false

  init(origin: URL) {
    self.origin = origin
  }

  var didRefuse: Bool {
    lock.lock()
    defer { lock.unlock() }
    return refused
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    if let target = request.url, VikunjaServerConfiguration.isSameOrigin(origin, target) {
      completionHandler(request)
      return
    }
    lock.lock()
    refused = true
    lock.unlock()
    completionHandler(nil)
    task.cancel()
  }
}
