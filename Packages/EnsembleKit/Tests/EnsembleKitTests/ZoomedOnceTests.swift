import Foundation
import Testing

/// Some shared components multiply the size they are given by the zoom themselves (`Spinner(size:)`,
/// `StatusDot(_:size:)`, `IconButton(size:)`, `LetterAvatar(_:size:)`, `InputField(height:)` and the constellation
/// marks). A caller that also wraps the number in `theme.z(...)` zooms it twice: right at 100%, 2.25 times too large
/// at 150%. Callers pass plain numbers.
@Suite struct ZoomedOnceTests {
    /// The argument each component zooms by itself.
    static let selfZooming: [(component: String, argument: String)] = [
        ("Spinner", "size"), ("ConstellationSpinner", "size"), ("ConstellationMark", "size"), ("Glyph", "size"),
        ("StatusDot", "size"), ("IconButton", "size"), ("LetterAvatar", "size"), ("AgentDot", "size"),
        ("AgentDots", "size"), ("InputField", "height"),
    ]

    /// Sites found on 2026-11-27 in files that other work in the same round owns, by file name. A file may hold at
    /// most this many; take its line out once the file is fixed. Every other file must hold none.
    static let waitingOnOtherOwners: [String: Int] = [
        "ModelPicker.swift": 2,
        "SideQuestionPanel.swift": 1,
        "AccountsSettingsView.swift": 1,
        "AccountComponents.swift": 1,
        "SubscriptionRows.swift": 1,
        "CustomizationsView.swift": 3,
        "CustomizationsRows.swift": 2,
    ]

    /// Line numbers (from 1) of calls in `text` that hand a self-zooming argument a value already zoomed.
    static func zoomedTwice(in text: String) -> [Int] {
        let characters = Array(text)
        var lines: [Int] = []
        for (component, argument) in selfZooming where text.contains(component + "(") {
            let opening = Array(component + "(")
            var index = 0
            while index + opening.count <= characters.count {
                defer { index += 1 }
                guard characters[index] == opening[0], Array(characters[index..<(index + opening.count)]) == opening else { continue }
                // `Spinner(` and not the end of a longer name such as `ConstellationSpinner(`.
                if index > 0, characters[index - 1].isLetter || characters[index - 1].isNumber || characters[index - 1] == "_" { continue }
                // The call's own arguments up to its closing bracket, without spaces and without what is inside
                // nested brackets: a nested call's `size:` belongs to that call.
                var depth = 1
                var cursor = index + opening.count
                var arguments = ""
                while cursor < characters.count {
                    let character = characters[cursor]
                    if character == ")" {
                        depth -= 1
                        if depth == 0 { break }
                    } else if character == "(" {
                        depth += 1
                    } else if depth == 1, !character.isWhitespace {
                        arguments.append(character)
                    }
                    cursor += 1
                }
                let wanted = "\(argument):theme.z"
                guard let match = arguments.range(of: wanted) else { continue }
                // `size:` and not the end of a longer label such as `fontSize:`.
                if match.lowerBound > arguments.startIndex, arguments[arguments.index(before: match.lowerBound)].isLetter { continue }
                lines.append(characters[..<index].reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
            }
        }
        return lines.sorted()
    }

    @Test func theSearchFindsAZoomedArgumentAndNothingElse() {
        #expect(Self.zoomedTwice(in: "Spinner(size: theme.z(11))") == [1])
        #expect(Self.zoomedTwice(in: "a\nIconButton(\"x\", help: \"Close\",\n    size: theme.z(26)) { }") == [2])
        #expect(Self.zoomedTwice(in: "InputField(\"Search\", text: $query, height: theme.z(28))") == [1])
        #expect(Self.zoomedTwice(in: "StatusDot(color, size: theme.z(6))") == [1])
        // Plain numbers, and zoom on something that does not zoom itself.
        #expect(Self.zoomedTwice(in: "Spinner(size: 11)").isEmpty)
        #expect(Self.zoomedTwice(in: "InputField(\"Port\", text: $port).frame(maxWidth: theme.z(120))").isEmpty)
        #expect(Self.zoomedTwice(in: "Circle().frame(width: theme.z(7), height: theme.z(7))").isEmpty)
        // A nested call's argument is not the outer call's.
        #expect(Self.zoomedTwice(in: "LetterAvatar(name(size: theme.z(3)), size: 22)").isEmpty)
        // The end of a longer name is another component.
        #expect(Self.zoomedTwice(in: "MySpinner(size: theme.z(11))").isEmpty)
    }

    @Test func noCallerZoomsASizeTheComponentZoomsItself() throws {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repository = package.deletingLastPathComponent().deletingLastPathComponent()
        let folders = [package.appendingPathComponent("Sources"), repository.appendingPathComponent("Apps")]

        var found: [String] = []
        var filesRead = 0
        for folder in folders {
            guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                filesRead += 1
                guard text.contains("theme.z") else { continue }
                let lines = Self.zoomedTwice(in: text)
                let allowed = Self.waitingOnOtherOwners[file.lastPathComponent] ?? 0
                if lines.count > allowed {
                    found.append("\(file.lastPathComponent):\(lines.map(String.init).joined(separator: ","))")
                }
            }
        }
        #expect(filesRead > 100, "the search read the source folders")
        #expect(found.isEmpty, "these pass theme.z(...) to a component that zooms the value itself: \(found.joined(separator: " "))")
    }
}
