import Foundation
import X50Core
let spec = Spec.shared
for t in TableName.allCases { print(t.rawValue, spec.table(t).size, spec.table(t).params.count) }
