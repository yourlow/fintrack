import Foundation

/// Migrations, applied in order and tracked with `PRAGMA user_version`.
///
/// Money is always INTEGER cents. Dates are ISO `YYYY-MM-DD` text. IDs are UUID text so rows
/// stay unique if this database is ever synced elsewhere.
enum Schema {
    static let migrations: [String] = [
        """
        CREATE TABLE account_types (
            code        TEXT PRIMARY KEY,
            name        TEXT NOT NULL,
            normal_side TEXT NOT NULL CHECK (normal_side IN ('debit', 'credit')),
            sort_order  INTEGER NOT NULL
        );
        INSERT INTO account_types (code, name, normal_side, sort_order) VALUES
            ('asset',     'Asset',     'debit',  1),
            ('liability', 'Liability', 'credit', 2),
            ('equity',    'Equity',    'credit', 3),
            ('revenue',   'Income',    'credit', 4),
            ('expense',   'Expense',   'debit',  5);

        CREATE TABLE accounts (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (length(trim(name)) > 0),
            type       TEXT NOT NULL REFERENCES account_types (code),
            created_at TEXT NOT NULL
        );

        CREATE TABLE transactions (
            id                TEXT PRIMARY KEY,
            date              TEXT NOT NULL CHECK (date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
            raw_description   TEXT NOT NULL,
            description       TEXT,
            -- Signed, as the bank reports it: negative is money leaving the source account.
            amount_cents      INTEGER NOT NULL,
            -- The bank/card account the transaction was imported from, if any.
            source_account_id TEXT REFERENCES accounts (id) ON DELETE RESTRICT,
            created_at        TEXT NOT NULL
        );
        CREATE INDEX transactions_date ON transactions (date, created_at);
        CREATE INDEX transactions_source ON transactions (source_account_id);

        CREATE TABLE entries (
            id             TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES transactions (id) ON DELETE CASCADE,
            account_id     TEXT NOT NULL REFERENCES accounts (id) ON DELETE RESTRICT,
            side           TEXT NOT NULL CHECK (side IN ('debit', 'credit')),
            amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
            position       INTEGER NOT NULL
        );
        CREATE INDEX entries_transaction ON entries (transaction_id, position);
        CREATE INDEX entries_account ON entries (account_id);

        CREATE TABLE shortcuts (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL CHECK (length(trim(name)) > 0),
            key        TEXT NOT NULL UNIQUE CHECK (length(key) = 1),
            created_at TEXT NOT NULL
        );

        CREATE TABLE shortcut_entries (
            id          TEXT PRIMARY KEY,
            shortcut_id TEXT NOT NULL REFERENCES shortcuts (id) ON DELETE CASCADE,
            account_id  TEXT NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
            -- NULL means "work it out from the transaction's sign" (single-account shortcuts).
            side        TEXT CHECK (side IN ('debit', 'credit')),
            position    INTEGER NOT NULL
        );
        CREATE INDEX shortcut_entries_shortcut ON shortcut_entries (shortcut_id, position);

        -- Derived, never stored: a transaction is balanced when its debits equal its credits
        -- and both equal the size of the bank amount.
        CREATE VIEW transaction_totals AS
        SELECT t.id AS transaction_id,
               COALESCE(SUM(CASE e.side WHEN 'debit'  THEN e.amount_cents END), 0) AS debit_cents,
               COALESCE(SUM(CASE e.side WHEN 'credit' THEN e.amount_cents END), 0) AS credit_cents,
               COUNT(e.id) AS entry_count
        FROM transactions t
        LEFT JOIN entries e ON e.transaction_id = t.id
        GROUP BY t.id;
        """,
        """
        -- Groups roll accounts up for the overview: "Spending" = every everyday account at every bank.
        CREATE TABLE account_groups (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (length(trim(name)) > 0),
            created_at TEXT NOT NULL
        );
        ALTER TABLE accounts ADD COLUMN group_id TEXT REFERENCES account_groups (id) ON DELETE SET NULL;
        CREATE INDEX accounts_group ON accounts (group_id);

        -- ATO return labels a deductible transaction can be filed under.
        CREATE TABLE deduction_types (
            code       TEXT PRIMARY KEY,
            name       TEXT NOT NULL,
            sort_order INTEGER NOT NULL
        );
        INSERT INTO deduction_types (code, name, sort_order) VALUES
            ('D1',  'Work-related car expenses', 1),
            ('D2',  'Work-related travel expenses', 2),
            ('D3',  'Work-related clothing, laundry and dry-cleaning', 3),
            ('D4',  'Work-related self-education expenses', 4),
            ('D5',  'Other work-related expenses', 5),
            ('D6',  'Low-value pool deduction', 6),
            ('D7',  'Interest deductions', 7),
            ('D8',  'Dividend deductions', 8),
            ('D9',  'Gifts or donations', 9),
            ('D10', 'Cost of managing tax affairs', 10),
            ('D12', 'Personal super contributions', 12),
            ('D15', 'Other deductions', 15),
            ('RENT', 'Rental property expenses', 20),
            ('BUS', 'Business expenses', 21);

        ALTER TABLE transactions ADD COLUMN notes TEXT;
        -- NULL = not deductible.
        ALTER TABLE transactions ADD COLUMN deduction_code TEXT REFERENCES deduction_types (code);
        -- Imported transactions keep the bank's date, amount, description and account.
        ALTER TABLE transactions ADD COLUMN origin TEXT NOT NULL DEFAULT 'manual' CHECK (origin IN ('import', 'manual'));
        UPDATE transactions SET origin = 'import' WHERE source_account_id IS NOT NULL;

        -- Receipt files live beside the database, named by content hash; rows point at them.
        CREATE TABLE attachments (
            id             TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES transactions (id) ON DELETE CASCADE,
            filename       TEXT NOT NULL,
            sha256         TEXT NOT NULL CHECK (length(sha256) = 64),
            extension      TEXT NOT NULL,
            byte_size      INTEGER NOT NULL CHECK (byte_size >= 0),
            added_at       TEXT NOT NULL
        );
        CREATE INDEX attachments_transaction ON attachments (transaction_id);
        CREATE INDEX attachments_sha ON attachments (sha256);

        -- Interest rate periods for planning. Rates are thousandths of a percent: 5.25% p.a. = 5250.
        CREATE TABLE interest_terms (
            id                TEXT PRIMARY KEY,
            account_id        TEXT NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
            rate_millipercent INTEGER NOT NULL CHECK (rate_millipercent BETWEEN 0 AND 100000),
            starts_on         TEXT NOT NULL,
            ends_on           TEXT NOT NULL,
            CHECK (ends_on >= starts_on)
        );
        CREATE INDEX interest_terms_account ON interest_terms (account_id, starts_on);

        -- A shortcut is one category; the other side is always the transaction's own account.
        CREATE TABLE shortcuts_v2 (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL CHECK (length(trim(name)) > 0),
            key        TEXT NOT NULL UNIQUE CHECK (length(key) = 1),
            account_id TEXT NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
            created_at TEXT NOT NULL
        );
        INSERT INTO shortcuts_v2 (id, name, key, account_id, created_at)
        SELECT s.id, s.name, s.key,
               (SELECT se.account_id FROM shortcut_entries se JOIN accounts a ON a.id = se.account_id
                WHERE se.shortcut_id = s.id
                ORDER BY a.type IN ('asset', 'liability'), se.position LIMIT 1),
               s.created_at
        FROM shortcuts s
        WHERE EXISTS (SELECT 1 FROM shortcut_entries se WHERE se.shortcut_id = s.id);
        DROP TABLE shortcut_entries;
        DROP TABLE shortcuts;
        ALTER TABLE shortcuts_v2 RENAME TO shortcuts;
        CREATE INDEX shortcuts_account ON shortcuts (account_id);
        """,
        """
        -- One row per transaction whose current categories the AI chose; none means you did.
        -- Changing the categories by hand deletes the row, so it never outlives the AI's choice.
        CREATE TABLE ai_categorisations (
            transaction_id TEXT PRIMARY KEY REFERENCES transactions (id) ON DELETE CASCADE,
            model          TEXT NOT NULL CHECK (length(trim(model)) > 0),
            reason         TEXT,
            categorised_at TEXT NOT NULL
        );

        -- Transactions with the AI mark as fields, so readers needn't know about the extra table.
        CREATE VIEW transaction_details AS
        SELECT t.id, t.date, t.raw_description, t.description, t.amount_cents, t.source_account_id,
               t.notes, t.deduction_code, t.origin, t.created_at,
               c.transaction_id IS NOT NULL AS categorised_by_ai,
               c.model          AS ai_model,
               c.reason         AS ai_reason,
               c.categorised_at AS ai_categorised_at
        FROM transactions t
        LEFT JOIN ai_categorisations c ON c.transaction_id = t.id;
        """,
        """
        -- Bank accounts seen at Redbark. account_id is the ledger account they import into; NULL
        -- until you choose one. Each ledger account takes at most one feed.
        CREATE TABLE bank_feeds (
            remote_id      TEXT PRIMARY KEY,
            institution    TEXT NOT NULL,
            institution_logo TEXT,
            name           TEXT NOT NULL,
            account_number TEXT,
            account_id     TEXT UNIQUE REFERENCES accounts (id) ON DELETE SET NULL,
            -- First date to import; later syncs re-read a few days before synced_through.
            sync_from      TEXT NOT NULL,
            synced_through TEXT,
            balance_cents  INTEGER,
            balance_at     TEXT,
            last_synced_at TEXT
        );

        -- The bank's own id for a synced transaction, so syncing again never imports it twice.
        ALTER TABLE transactions ADD COLUMN external_id TEXT;
        CREATE UNIQUE INDEX transactions_external ON transactions (source_account_id, external_id)
            WHERE external_id IS NOT NULL;
        """,
        """
        -- The bank's published deposit rates for a feed, replaced on each sync. One row per rate per
        -- balance tier; rates of every kind that apply to a balance add up.
        ALTER TABLE bank_feeds ADD COLUMN product_name TEXT;
        CREATE TABLE bank_feed_rates (
            id                TEXT PRIMARY KEY,
            remote_id         TEXT NOT NULL REFERENCES bank_feeds (remote_id) ON DELETE CASCADE,
            kind              TEXT NOT NULL,
            rate_millipercent INTEGER NOT NULL CHECK (rate_millipercent BETWEEN 0 AND 100000),
            min_balance_cents INTEGER,
            max_balance_cents INTEGER,
            -- Introductory rates: months it lasts from the account opening.
            lasts_months      INTEGER,
            conditions        TEXT,
            position          INTEGER NOT NULL
        );
        CREATE INDEX bank_feed_rates_feed ON bank_feed_rates (remote_id, position);
        """,
        """
        -- A transfer between your own accounts arrives as two bank lines: money out of one, money in
        -- to the other. It's one event, so only the money-out line carries entries (debit the
        -- receiving account, credit the paying one); the money-in line has none and counts as done
        -- while its partner records the transfer.
        CREATE TABLE transfers (
            out_id     TEXT PRIMARY KEY REFERENCES transactions (id) ON DELETE CASCADE,
            in_id      TEXT NOT NULL UNIQUE REFERENCES transactions (id) ON DELETE CASCADE,
            matched_at TEXT NOT NULL
        );

        -- Pairs you unmatched, so matching never pairs them again.
        CREATE TABLE transfer_rejections (
            out_id TEXT NOT NULL REFERENCES transactions (id) ON DELETE CASCADE,
            in_id  TEXT NOT NULL REFERENCES transactions (id) ON DELETE CASCADE,
            PRIMARY KEY (out_id, in_id)
        );
        """,
        """
        -- SQLite doesn't index foreign keys itself; without one, deleting a parent row (or filtering
        -- on the column) scans the whole child table. Every foreign key now has one.
        CREATE INDEX accounts_type ON accounts (type);
        CREATE INDEX transactions_deduction ON transactions (deduction_code);
        CREATE INDEX transfer_rejections_in ON transfer_rejections (in_id);

        -- Per-account reads go by date (balances, first/last date, interest, matching CSV rows), so
        -- index the pair rather than the account alone.
        DROP INDEX transactions_source;
        CREATE INDEX transactions_source_date ON transactions (source_account_id, date);
        """,
        iCloudSync,
    ]

    /// Row-level iCloud sync (`Sync/`). Each synced row becomes one CloudKit record named
    /// `Type:key`; a transaction's entries and AI mark, and a feed's rates, travel inside their
    /// parent's record so a transaction always arrives balanced. Triggers stamp `modified_at` (for
    /// last-writer-wins) and queue the record name in `sync_pending`, except while remote changes are
    /// being applied (`sync_meta.applying`). Existing rows are all queued, so the first sync uploads them.
    /// Written out once here, so later changes to the sync code can't alter this migration.
    private static let iCloudSync: String = {
        let synced: [(table: String, type: String, key: [String])] = [
            ("account_groups", "AccountGroup", ["id"]),
            ("accounts", "Account", ["id"]),
            ("shortcuts", "Shortcut", ["id"]),
            ("interest_terms", "InterestTerm", ["id"]),
            ("bank_feeds", "BankFeed", ["remote_id"]),
            ("transactions", "Transaction", ["id"]),
            ("attachments", "Attachment", ["id"]),
            ("transfers", "Transfer", ["out_id"]),
            ("transfer_rejections", "TransferRejection", ["out_id", "in_id"]),
        ]
        // Child rows stamp and queue their parent instead.
        let children: [(table: String, parent: String, parentKey: String, column: String)] = [
            ("entries", "transactions", "id", "transaction_id"),
            ("ai_categorisations", "transactions", "id", "transaction_id"),
            ("bank_feed_rates", "bank_feeds", "remote_id", "remote_id"),
        ]
        let now = "strftime('%Y-%m-%dT%H:%M:%fZ', 'now')"
        let local = "NOT EXISTS (SELECT 1 FROM sync_meta WHERE key = 'applying')"
        func name(_ type: String, _ key: [String], _ row: String) -> String {
            "'\(type):' || " + key.map { "\(row).\($0)" }.joined(separator: " || ':' || ")
        }

        var sql = """
            -- Record names waiting to go up. AUTOINCREMENT so a re-queued name always sorts after
            -- what's already been handed to the sync engine.
            CREATE TABLE sync_pending (
                seq  INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE
            );
            -- CloudKit's system fields (change tag) for each record we've seen, to save over it.
            CREATE TABLE sync_records (
                name          TEXT PRIMARY KEY,
                system_fields BLOB NOT NULL
            );
            -- Incoming records that can't apply yet, usually because a parent hasn't arrived.
            CREATE TABLE sync_deferred (
                name   TEXT PRIMARY KEY,
                record TEXT NOT NULL
            );
            -- The sync engine's saved state, and the `applying` flag the triggers check.
            CREATE TABLE sync_meta (
                key   TEXT PRIMARY KEY,
                value BLOB
            );

            """
        for (table, type, key) in synced {
            sql += """
                ALTER TABLE \(table) ADD COLUMN modified_at TEXT;
                UPDATE \(table) SET modified_at = \(now);
                INSERT INTO sync_pending (name) SELECT \(name(type, key, table)) FROM \(table);
                CREATE TRIGGER \(table)_sync_insert AFTER INSERT ON \(table) WHEN \(local) BEGIN
                    UPDATE \(table) SET modified_at = \(now) WHERE rowid = NEW.rowid;
                    INSERT OR REPLACE INTO sync_pending (name) VALUES (\(name(type, key, "NEW")));
                END;
                CREATE TRIGGER \(table)_sync_update AFTER UPDATE ON \(table) WHEN \(local) BEGIN
                    UPDATE \(table) SET modified_at = \(now) WHERE rowid = NEW.rowid;
                    INSERT OR REPLACE INTO sync_pending (name) VALUES (\(name(type, key, "NEW")));
                END;
                CREATE TRIGGER \(table)_sync_delete AFTER DELETE ON \(table) WHEN \(local) BEGIN
                    INSERT OR REPLACE INTO sync_pending (name) VALUES (\(name(type, key, "OLD")));
                END;

                """
        }
        for (table, parent, parentKey, column) in children {
            for (event, row) in [("insert", "NEW"), ("update", "NEW"), ("delete", "OLD")] {
                sql += """
                    CREATE TRIGGER \(table)_sync_\(event) AFTER \(event.uppercased()) ON \(table) WHEN \(local) BEGIN
                        UPDATE \(parent) SET modified_at = \(now) WHERE \(parentKey) = \(row).\(column);
                    END;

                    """
            }
        }
        return sql
    }()

    static func migrate(_ db: Database) throws {
        let current = db.userVersion
        for (index, sql) in migrations.enumerated() where index >= current {
            try db.transaction {
                try db.execute(sql)
                try db.execute("PRAGMA user_version = \(index + 1)")
            }
        }
    }
}
