import Foundation

enum HueNetwork {
  static func bridgeCertificates() throws -> String {
    hueRootCertificates
  }

  static func discover() async throws -> (Data, URLResponse) {
    guard let url = URL(string: "https://discovery.meethue.com") else { throw HueError.response }
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    return try await URLSession.shared.data(for: request, delegate: DiscoveryRedirectPolicy())
  }

  private final class DiscoveryRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(request.url?.scheme == "https" ? request : nil)
    }
  }
}
