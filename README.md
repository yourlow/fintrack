# FinTrack

A double-entry money tracker for macOS and iPhone (SwiftUI, SQLite, synced through iCloud). Bank
transactions come in through Australian open banking, land in an inbox, and get categorised from the
keyboard, with shortcuts or with AI.

## Run it

Open `macos/Package.swift` in Xcode and press ⌘R, or build a standalone app:

```sh
cd macos && ./build.sh        # builds, installs to /Applications and relaunches
cd macos && ./build.sh --no-install   # → macos/build/FinTrack.app only
```

Needs macOS 26 and Xcode 26. The database lives at `~/Library/Application Support/FinTrack/fintrack.sqlite`
and migrates itself on launch (`Database/Schema.swift`).

`build.sh` generates `FinTrack.xcodeproj` from `project.yml` (needs `brew install xcodegen`) and signs the
app with the personal team (2V2P5QJST5), which iCloud sync needs. Without an Apple ID in Xcode ▸ Settings ▸
Accounts it warns and builds an unsigned copy that works but doesn't sync; so does running from
`Package.swift`.

### iPhone

`xcodegen generate` in this folder, open `FinTrack.xcodeproj`, pick the **FinTrackPhone** scheme and run it
on your iPhone. It shares the Mac's database, ledger, model and service code (`macos/Sources/FinTrack`,
minus `App/` and `Views/`) and has its own screens in `ios/FinTrackPhone/`: inbox (tap through, swipe
for quick categories, multi-select, AI), transactions, accounts with statements, reports and settings.
Bank feeds stay on the Mac; their transactions reach the phone through iCloud.

### Tests

```sh
cd macos && swift test
# Also check the migration against a copy of the real database:
sqlite3 ~/Library/Application\ Support/FinTrack/fintrack.sqlite ".backup /tmp/fintrack-copy.sqlite"
FINTRACK_MIGRATION_DB=/tmp/fintrack-copy.sqlite swift test
```

## Set up

In Settings (⌘,), add:

- **Redbark API key**: bank feeds over CDR (Developer plan or above). Link each bank account to a
  ledger account on the Bank Feeds screen (⌘6), then Sync Now (⌘R).
- **Gemini API key**: optional, for Categorise with AI (⇧⌘A). On Gemini's free tier, Google may use
  what's sent to improve its products.

Keys are kept in the login keychain, never in the database, and don't sync: add the Gemini key on the
iPhone too (its Settings tab) to categorise with AI there.

## iCloud sync

Both apps sync every account, group, shortcut, rate period, bank feed, transaction, receipt and transfer
through `CKSyncEngine` into the `FinTrack` zone of your private database in `iCloud.com.mholloway.FinTrack`
(`Sync/`). Values are end-to-end encrypted. Each row is one record named `Type:id`; a transaction's entries
and AI mark travel inside its record, so it always arrives balanced. Triggers stamp `modified_at` on every
local write and queue the row in `sync_pending`; the newest `modified_at` wins a conflict. Incoming records
are written straight to SQLite, parents first; one whose parent hasn't arrived waits in `sync_deferred`.
Both apps work offline and catch up later; the sidebar (Mac) and Settings (iPhone) show how sync is going.

One-time setup: sign in to Xcode with the personal team's Apple ID, build both apps once (signing
registers the iCloud container), then in the CloudKit Console deploy the Development schema to Production
before using non-development builds.

## Layout

| Folder | Holds |
|---|---|
| `App/` | Entry point and app-wide state |
| `Models/` | Value types: Account, Transaction, Money… |
| `Ledger/` | `Ledger` and its `+Feature` extensions: the only code that reads or writes the database |
| `Sync/` | iCloud sync: the synced tables, applying records (`Ledger+Sync`), CloudKit mapping, the engine |
| `Database/` | SQLite wrapper and migrations |
| `Services/` | Outside the ledger: Redbark, Gemini, Keychain, bank sync, CSV import, tax export |
| `Views/<Feature>/` | Screens, grouped by feature; shared pieces in `Views/Components/` |
| `Extensions/` | Small additions to standard types |

All under `macos/Sources/FinTrack/`. The iPhone app's own screens are in `ios/FinTrackPhone/`; `project.yml`
at the top describes both apps.

## How the books work

Every transaction is a set of debit and credit lines that balance. A bank line starts in the inbox
with only its bank side known, and categorising claims the other side. A transfer between your own
accounts arrives as two bank lines and is recorded once, on the money-out line (`Ledger+Transfers`).
