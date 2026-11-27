import Foundation
import SwiftUI
import Testing
@testable import EnsembleKit
#if canImport(AppKit)
import AppKit
#endif

/// `FlowRow` (rows of buttons that wrap) and `HeightBudget` (a scroll-if-long box that decides by its own height).
@Suite struct FlowRowLineTests {
    @Test func childrenWrapOnlyWhenTheNextOneWouldPassTheWidth() {
        let sizes = [CGSize(width: 60, height: 20), CGSize(width: 50, height: 24), CGSize(width: 40, height: 20)]
        let one = FlowRow.lines(sizes: sizes, width: 166, spacing: 8)
        #expect(one.count == 1)
        #expect(one.first?.width == 166)
        #expect(one.first?.height == 24)

        let two = FlowRow.lines(sizes: sizes, width: 165.9, spacing: 8)
        #expect(two.map { $0.items.map(\.index) } == [[0, 1], [2]])
        #expect(two.map(\.width) == [118, 40])

        let none = FlowRow.lines(sizes: sizes, width: nil, spacing: 8)
        #expect(none.count == 1)
        #expect(FlowRow.lines(sizes: [], width: 100, spacing: 8).isEmpty)
    }

    /// The parent hands back the width the row asked for rounded to the screen's pixels. A fraction less must not move
    /// a child onto a line that was never measured (the Reject button drawn under the permission card at 80% zoom).
    @Test func aWidthRoundedDownAFractionKeepsTheLinesAsMeasured() {
        #expect(FlowRow.placementWidth(bounds: 299.5, proposed: 760, measured: 299.6) == 760)
        #expect(FlowRow.placementWidth(bounds: 299.5, proposed: nil, measured: 299.6) == nil)
        #expect(FlowRow.placementWidth(bounds: 400, proposed: 300, measured: 299.6) == 300)
        // A parent that really gives less room than the lines need gets them broken at its width.
        #expect(FlowRow.placementWidth(bounds: 200, proposed: 760, measured: 299.6) == 200)
    }
}

#if canImport(AppKit)
@Suite(.serialized) @MainActor struct NarrowLayoutRenderTests {
    /// Where each child of a hosted view was put.
    @MainActor final class Frames {
        var byIndex: [Int: CGRect] = [:]
        var shown: Set<String> = []
    }

    private func host<V: View>(_ view: V, size: CGSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// Children with fractional widths, as every label has at 80% zoom, in a row that takes the width it asks for:
    /// they stay on one line inside the row's frame.
    @Test func fractionalChildrenStayOnTheLineTheyWereMeasuredOn() async throws {
        let frames = Frames()
        // 203.1 points in all: a width that rounds down to the pixel at one and two pixels per point.
        let widths: [CGFloat] = [62.3, 81.4, 47.3]
        let row = VStack(alignment: .leading, spacing: 0) {
            FlowRow(spacing: 6.05) {
                ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
                    Color.gray
                        .frame(width: width, height: 17.6)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { frames.byIndex[index] = $0 }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(height: 10)
        }
        .coordinateSpace(.named("row"))
        .frame(width: 512.7, alignment: .topLeading)
        let window = host(row.frame(width: 600, height: 200, alignment: .topLeading), size: CGSize(width: 600, height: 200))
        defer { window.close() }
        try await waitUntil("every child placed") { frames.byIndex.count == widths.count }
        let tops = Set(frames.byIndex.values.map { ($0.minY * 100).rounded() })
        #expect(tops.count == 1, "children on more than one line: \(frames.byIndex)")
    }

    /// A command a few lines long in a card squeezed by the rest of a stack is shown as plain text, not handed to the
    /// scroll view branch (which also draws nothing in snapshots), and its box is as tall as the text.
    @Test func aShortCommandIsTextEvenWhenItsStackIsShortOfRoom() async throws {
        let frames = Frames()
        let stack = VStack(spacing: 0) {
            Color.gray.frame(height: 80)
            HeightBudget(height: 240) {
                ViewThatFits(in: .vertical) {
                    Color.blue.frame(height: 50).onAppear { frames.shown.insert("text") }
                    Color.red.onAppear { frames.shown.insert("scroll") }
                }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.byIndex[0] = $0 }
        }
        .frame(width: 300, height: 100, alignment: .top)
        let window = host(stack, size: CGSize(width: 300, height: 100))
        defer { window.close() }
        try await waitUntil("a branch shown and the box placed") { !frames.shown.isEmpty && frames.byIndex[0] != nil }
        #expect(frames.shown == ["text"])
        // Not cut to the 20 points the stack has left under its neighbour.
        #expect(abs((frames.byIndex[0]?.height ?? 0) - 50) < 0.5, "box: \(String(describing: frames.byIndex[0]))")
    }

    /// Taller than the budget: the scroll view branch, at the budget's height.
    @Test func aLongCommandScrollsAtTheBudgetsHeight() async throws {
        let frames = Frames()
        let stack = VStack(spacing: 0) {
            HeightBudget(height: 120) {
                ViewThatFits(in: .vertical) {
                    Color.blue.frame(height: 400).onAppear { frames.shown.insert("text") }
                    Color.red
                        .onAppear { frames.shown.insert("scroll") }
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.byIndex[0] = $0 }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 300, height: 600, alignment: .top)
        let window = host(stack, size: CGSize(width: 300, height: 600))
        defer { window.close() }
        try await waitUntil("the scroll branch placed") { frames.byIndex[0] != nil }
        #expect(frames.shown == ["scroll"])
        #expect(abs((frames.byIndex[0]?.height ?? 0) - 120) < 0.5)
    }
}
#endif
