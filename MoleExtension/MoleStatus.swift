import Foundation

/// The parts of `mo status --json` the window shows. Mole leaves out or nulls what a Mac doesn't have.
struct MoleStatus: Decodable, Equatable, Sendable {
  struct Hardware: Decodable, Equatable, Sendable {
    var model: String?
    var cpuModel: String?
    var totalRam: String?
    var osVersion: String?
  }
  struct CPU: Decodable, Equatable, Sendable {
    var usage: Double?
    var perCore: [Double]?
    var load1: Double?
    var load5: Double?
    var load15: Double?
  }
  struct Memory: Decodable, Equatable, Sendable {
    var used: Int64?
    var total: Int64?
    var usedPercent: Double?
    var swapUsed: Int64?
    var pressure: String?
  }
  struct Disk: Decodable, Equatable, Sendable {
    var mount: String
    var used: Int64
    var total: Int64
    var usedPercent: Double
  }
  struct Network: Decodable, Equatable, Sendable {
    var name: String
    var rxRateMbs: Double?
    var txRateMbs: Double?
    var ip: String?
  }
  struct Battery: Decodable, Equatable, Sendable {
    var percent: Double
    var status: String?
    var timeLeft: String?
    var health: String?
    var cycleCount: Int?
    var capacity: Int?
  }
  struct Thermal: Decodable, Equatable, Sendable {
    var cpuTemp: Double?
    var fanSpeed: Double?
    var systemPower: Double?
  }
  struct Program: Decodable, Equatable, Sendable {
    var name: String
    var cpu: Double?
    var memory: Double?
  }

  var healthScore: Int
  var healthScoreMsg: String?
  var uptime: String?
  var procs: Int?
  var hardware: Hardware?
  var cpu: CPU?
  var memory: Memory?
  var disks: [Disk]?
  var network: [Network]?
  var batteries: [Battery]?
  var thermal: Thermal?
  var topProcesses: [Program]?

  static func parse(_ text: String) throws -> MoleStatus {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let status = try? decoder.decode(MoleStatus.self, from: Data(text.utf8)) else {
      throw MoleError.unreadable("this Mac")
    }
    return status
  }

  /// The interfaces that are connected.
  var activeNetworks: [Network] { (network ?? []).filter { !($0.ip ?? "").isEmpty } }

  static func rate(_ megabytes: Double?) -> String {
    let value = megabytes ?? 0
    if value < 0.001 { return "0 KB/s" }
    return value < 1 ? "\(Int((value * 1000).rounded())) KB/s" : String(format: "%.1f MB/s", value)
  }
}
