import SwiftUI

/// One start-up for every `ForEach` in Pilot. SwiftUI hands its initialisers out as source, so Swift wrote them again for each
/// kind of row (660 copies, about 150 KB of the main program on 2027-01-01). These stand in front of SwiftUI's own, by name, and are
/// there once for all rows: the same `ForEach` comes out, so a page draws and updates as before.
/// The signatures are SwiftUI's to the word, as SharedSort's are Swift's. A target that imports Pilot with @testable sees both and
/// settles it with its own copy (Tests/PilotTests/SharedForEach.swift, Tests/KeyTest/KeyTestApp.swift).
extension ForEach {
    @inline(never) @_semantics("optimize.sil.specialize.generic.never")
    init(_ data: Data, id: KeyPath<Data.Element, ID>, @ContentBuilder content: @escaping (Data.Element) -> Content) {
        self.SwiftUICore::init(data, id: id, content: content)
    }
}

extension ForEach where ID == Data.Element.ID, Data.Element: Identifiable {
    @inline(never) @_semantics("optimize.sil.specialize.generic.never")
    init(_ data: Data, @ContentBuilder content: @escaping (Data.Element) -> Content) {
        self.SwiftUICore::init(data, content: content)
    }
}
