import CloudKit

/// `SyncRecord` ⇄ `CKRecord`. Every column is end-to-end encrypted (`encryptedValues`); child rows
/// travel as one JSON field per child table; a receipt's file is a `CKAsset` (also encrypted).
extension SyncRecord {
    static let zoneID = CKRecordZone.ID(zoneName: "FinTrack", ownerName: CKCurrentUserDefaultName)
    static let modifiedKey = "modified_at"
    static let fileKey = "file"

    static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// Writes this row's values over `record`, which is new or rebuilt from saved system fields.
    /// A NULL column clears the field, so an edit that empties a value reaches the other device.
    func fill(_ record: CKRecord, file: URL?) {
        for column in table.columns {
            switch fields[column] {
            case .int(let value)?: record.encryptedValues[column] = value
            case .text(let value)?: record.encryptedValues[column] = value
            case nil: record.encryptedValues[column] = nil
            }
        }
        for child in table.children {
            let json = (try? JSONEncoder().encode(children[child.table] ?? [])) ?? Data("[]".utf8)
            record.encryptedValues[child.table] = String(decoding: json, as: UTF8.self)
        }
        record.encryptedValues[Self.modifiedKey] = modifiedAt
        if let file { record[Self.fileKey] = CKAsset(fileURL: file) }
    }

    func makeRecord(systemFields: Data?, file: URL?) -> CKRecord {
        let record = systemFields.flatMap(Self.record(fromSystemFields:))
            ?? CKRecord(recordType: table.rawValue, recordID: Self.recordID(name))
        fill(record, file: file)
        return record
    }

    init?(_ record: CKRecord) {
        guard let table = SyncTable(rawValue: record.recordType),
              let modifiedAt = record.encryptedValues[Self.modifiedKey] as? String else { return nil }
        self.table = table
        self.modifiedAt = modifiedAt
        fields = [:]
        for column in table.columns {
            switch record.encryptedValues[column] {
            case let value as String: fields[column] = .text(value)
            case let value as NSNumber: fields[column] = .int(value.intValue)
            default: break
            }
        }
        for child in table.children {
            let json = record.encryptedValues[child.table] as? String ?? "[]"
            children[child.table] = (try? JSONDecoder().decode([Fields].self, from: Data(json.utf8))) ?? []
        }
        // The name must match what the fields say, or the row would land under the wrong record.
        guard name == record.recordID.recordName else { return nil }
    }

    static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}
