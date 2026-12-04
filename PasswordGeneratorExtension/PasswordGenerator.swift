import Foundation

/// How many characters of each kind a password has.
struct PasswordRecipe: Equatable, Sendable {
  static let standard = PasswordRecipe(letters: 15, digits: 6, symbols: 6)
  static let maximumCount = 256

  var letters: Int
  var digits: Int
  var symbols: Int

  var length: Int { letters + digits + symbols }

  /// "15 letters, 6 digits, 6 symbols", leaving out kinds set to 0.
  var summary: String {
    [(letters, "letter"), (digits, "digit"), (symbols, "symbol")]
      .filter { $0.0 > 0 }
      .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
      .joined(separator: ", ")
  }

  /// The six recipes shown when browsing: two at the configured size, then each nonzero count
  /// shifted by -2, -1, +1 and +2 (as in alfred-pwd-gen). Counts set to 0 stay 0, and a shifted
  /// count never drops below 1 or rises above the maximum.
  var variants: [PasswordRecipe] {
    [0, 0, -2, -1, 1, 2].map { shift in
      PasswordRecipe(
        letters: Self.shifted(letters, by: shift),
        digits: Self.shifted(digits, by: shift),
        symbols: Self.shifted(symbols, by: shift)
      )
    }
  }

  private static func shifted(_ value: Int, by shift: Int) -> Int {
    guard value > 0 else { return 0 }
    return min(max(value + shift, 1), maximumCount)
  }
}

enum PasswordGenerator {
  static let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
  static let digits = Array("0123456789")
  static let symbols = Array("!#$%&*+,-.:;<=>?@^_`~|")

  /// Picks every character and shuffles them with `generator`. The default,
  /// `SystemRandomNumberGenerator`, is cryptographically secure.
  static func generate<G: RandomNumberGenerator>(
    _ recipe: PasswordRecipe, using generator: inout G
  ) -> String {
    var characters: [Character] = []
    characters.reserveCapacity(recipe.length)
    for (count, pool) in [(recipe.letters, letters), (recipe.digits, digits), (recipe.symbols, symbols)] {
      for _ in 0..<count {
        characters.append(pool.randomElement(using: &generator)!)
      }
    }
    characters.shuffle(using: &generator)
    return String(characters)
  }

  static func generate(_ recipe: PasswordRecipe) -> String {
    var generator = SystemRandomNumberGenerator()
    return generate(recipe, using: &generator)
  }
}
