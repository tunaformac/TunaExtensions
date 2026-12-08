# Password Generator

Generate strong random passwords from Tuna and copy them privately.

Requires Tuna 0.113 or later.

## Use

Search for **Generate Password** and open it. Tuna lists six new passwords: two at your configured
size, then four with every character count shifted by −2, −1, +1 and +2. Each result shows its
length and how many letters, digits and symbols it has. Opening the list again generates new ones.

Press Enter to run **Copy Password**. The password is copied with the
[`org.nspasteboard.ConcealedType`](http://nspasteboard.org) marker, so clipboard managers that
respect it don't record it. Each result is also ordinary text, so Tuna's text actions (paste, type,
Large Type) work too; those copy or paste without the marker.

## Settings

In Tuna's extension settings, set how many **Letters** (a–z, A–Z), **Digits** (0–9) and
**Symbols** (``!#$%&*+,-.:;<=>?@^_`~|``) each password has. The defaults are 15, 6 and 6. Each count
can be 0 to 256; a value that isn't a whole number uses its default, and if every count is 0 the
defaults are used.

## How passwords are made

Every character is picked from its set with the system's cryptographically secure random number
generator (`SystemRandomNumberGenerator`), and the characters are then shuffled with the same
generator.

## Privacy

Everything runs on your Mac. Password Generator makes no network requests, asks for no permissions,
and stores no passwords: they exist only in the open list and wherever you copy or paste them. Result
IDs name only a list position, so Tuna's ranking never contains a password, and **Copy Password**
isn't recorded in Tuna's command history. Tuna's generic text actions (paste, type, Large Type) may
still record the password there when you run them on a result. Nothing is logged.

## Credits

A Swift port of [alfred-pwd-gen](https://github.com/fedecalendino/alfred-pwd-gen) by Fede
Calendino (MIT License).
