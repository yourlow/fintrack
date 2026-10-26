import SwiftUI

struct DeductionType: Identifiable, Hashable {
    var code: String
    var name: String
    var id: String { code }
    var label: String { code.hasPrefix("D") ? "\(code) · \(name)" : name }
}
