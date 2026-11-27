import Foundation
import Testing
@testable import Layouts

@Test func reduceMotionDisablesTheSpring() {
    let spring = Theme.default.spring
    #expect(spring.animation(reduceMotion: true) == nil)
    #expect(spring.caAnimation(keyPath: "position", reduceMotion: true) == nil)
    #expect(spring.animation(reduceMotion: false) != nil)
}

@Test func bundledDefaultLayoutDecodes() throws {
    struct File: Decodable { let root: LayoutNode }
    let url = try #require(Bundle.module.url(forResource: "default-layout", withExtension: "json"))
    let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
    #expect(file.root == .component(ComponentID(rawValue: "sessionList")))
}
