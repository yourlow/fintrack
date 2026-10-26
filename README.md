# FinTrack

A double-entry money tracker for macOS (SwiftUI, SQLite). Bank transactions come in through
Australian open banking, land in an inbox, and get categorised from the keyboard, with shortcuts or
with AI.

## Run it

Open `macos/Package.swift` in Xcode and press ⌘R, or build a standalone app:

```sh
cd macos && ./build.sh        # → macos/build/FinTrack.app
```

Needs macOS 26 and Xcode 26. The database lives at `~/Library/Application Support/FinTrack/fintrack.sqlite`
and migrates itself on launch (`Database/Schema.swift`).

## Set up

In Settings (⌘,), add:

- **Redbark API key**: bank feeds over CDR (Developer plan or above). Link each bank account to a
  ledger account on the Bank Feeds screen (⌘6), then Sync Now (⌘R).
- **Gemini API key**: optional, for Categorise with AI (⇧⌘A). On Gemini's free tier, Google may use
  what's sent to improve its products.

Keys are kept in the login keychain, never in the database.

## Layout

| Folder | Holds |
|---|---|
| `App/` | Entry point and app-wide state |
| `Models/` | Value types: Account, Transaction, Money… |
| `Ledger/` | `Ledger` and its `+Feature` extensions: the only code that reads or writes the database |
| `Database/` | SQLite wrapper and migrations |
| `Services/` | Outside the ledger: Redbark, Gemini, Keychain, bank sync, CSV import, tax export |
| `Views/<Feature>/` | Screens, grouped by feature; shared pieces in `Views/Components/` |
| `Extensions/` | Small additions to standard types |

## How the books work

Every transaction is a set of debit and credit lines that balance. A bank line starts in the inbox
with only its bank side known, and categorising claims the other side. A transfer between your own
accounts arrives as two bank lines and is recorded once, on the money-out line (`Ledger+Transfers`).
