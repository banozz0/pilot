import SwiftUI

/// Pilot's ForEach start-up again (Sources/Pilot/UI/SharedForEach.swift): the tests see SwiftUI's and Pilot's, and one of their
/// own settles which is meant.
extension ForEach {
    init(_ data: Data, id: KeyPath<Data.Element, ID>, @ContentBuilder content: @escaping (Data.Element) -> Content) {
        self.SwiftUICore::init(data, id: id, content: content)
    }
}

extension ForEach where ID == Data.Element.ID, Data.Element: Identifiable {
    init(_ data: Data, @ContentBuilder content: @escaping (Data.Element) -> Content) {
        self.SwiftUICore::init(data, content: content)
    }
}
