import Foundation

enum HueNetwork {
  static func bridgeCertificates() throws -> String {
    hueRootCertificates
  }

  static func discover() async throws -> (Data, URLResponse) {
    guard let url = URL(string: "https://discovery.meethue.com") else { throw HueError.response }
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    return try await URLSession.shared.data(for: request)
  }
}
