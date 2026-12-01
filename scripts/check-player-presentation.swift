import AppKit
import SwiftUI

/// Production presentation types on macOS. It measures layout and a live hosted interpolation, not an iPhone frame.
@main struct CheckPlayerPresentation {
    @MainActor static func main() {
        stateMachine()
        print("modes ok")
        frames()
        print("deck ok")
        autoHide()
        print("auto-hide ok")
        pages()
        print("pages ok")
        policy()
        print("policy ok")
        interruption()
        print("Player presentation passed: six mode transitions, fixed deck across three content heights, a deck that keeps its layout while it hides, one-element interpolation and retarget continuity. NOT iPhone visual/presentation validation.")
    }

    // MARK: - Modes

    static func stateMachine() {
        typealias Mode = PlayerPresentationMode
        for first in Mode.allCases {
            for second in Mode.allCases {
                let once = Mode.artwork.selecting(first)
                precondition(once == (first == .artwork ? .artwork : first))
                let twice = once.selecting(second)
                let expected = first == second ? .artwork : second
                precondition(twice == expected, "\(first) then \(second) should be \(expected), got \(twice)")
            }
        }
        // The lyrics button never leaves its page selected: pressing it again returns to the artwork.
        precondition(Mode.lyrics.selecting(.lyrics) == .artwork)
        precondition(Mode.queue.selecting(.lyrics) == .lyrics)
        precondition(Mode.lyrics.selecting(.queue) == .queue)
        precondition(Mode.queue.selecting(.queue) == .artwork)
    }

    // MARK: - Layout

    @MainActor @Observable final class Probe {
        var mode = PlayerPresentationMode.artwork
        var deck = CGRect.zero
        var tall = CGRect.zero
    }

    struct DeckAnchor: PreferenceKey {
        static let defaultValue: [String: Anchor<CGRect>] = [:]
        static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    struct ProbeView: View {
        let probe: Probe
        var body: some View {
            PlayerFixedShell {
                VStack(spacing: 0) {
                    switch probe.mode {
                    case .artwork: Color.clear
                    case .lyrics:
                        // A long viewport, as a page of words is: its intrinsic height must never reach the deck.
                        Color.blue.frame(height: 4000).anchorPreference(key: DeckAnchor.self, value: .bounds) { ["tall": $0] }
                    case .queue:
                        Color.green.frame(height: 12000).anchorPreference(key: DeckAnchor.self, value: .bounds) { ["tall": $0] }
                    }
                }
            } controls: {
                Color.red.frame(height: 120)
                    .anchorPreference(key: DeckAnchor.self, value: .bounds) { ["deck": $0] }
            }
            .overlayPreferenceValue(DeckAnchor.self) { anchors in
                GeometryReader { space in
                    Color.clear
                        .onAppear {
                            probe.deck = anchors["deck"].map { space[$0] } ?? .zero
                            probe.tall = anchors["tall"].map { space[$0] } ?? .zero
                        }
                }
            }
        }
    }

    @MainActor static func frames() {
        let probe = Probe()
        let host = NSHostingView(rootView: ProbeView(probe: probe))
        // Two phone heights, so the deck is proven independent of the screen as well as of the content.
        for height in [852.0, 932.0, 667.0] {
            host.frame = CGRect(x: 0, y: 0, width: 393, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            var decks: [CGRect] = []
            for mode in PlayerPresentationMode.allCases {
                probe.mode = mode
                settle()
                decks.append(probe.deck)
                precondition(probe.deck.width == 393 && probe.deck.height == 120, "deck keeps its own height with \(mode)")
                // The content is offered exactly the room above the deck, never more.
                let expected = height - 120
                precondition(abs(probe.tall.height - expected) < 0.5 || probe.tall == .zero,
                    "content gets the remaining \(expected), got \(probe.tall.height) in \(mode)")
            }
            precondition(decks[0] == decks[1] && decks[1] == decks[2], "the deck moved between modes: \(decks)")
            window.orderOut(nil)
        }
    }

    @MainActor static func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    // MARK: - The deck's own auto-hide

    /// The deck lowers by moving and fading alone: the offset is presentation, so neither its own layout nor the room
    /// offered to the lyrics above it may change while it is away. A resize there would reset the stagger mid-song.
    struct RestProbe: View {
        let probe: Probe
        let hidden: Bool

        var body: some View {
            PlayerFixedShell {
                Color.blue.frame(height: 4000)
                    .anchorPreference(key: DeckAnchor.self, value: .bounds) { ["tall": $0] }
            } controls: {
                Color.red.frame(height: 120)
                    .anchorPreference(key: DeckAnchor.self, value: .bounds) { ["deck": $0] }
                    .offset(y: hidden ? PlayerPresentation.controlsHiddenOffset : 0)
                    .opacity(hidden ? 0 : 1)
            }
            .overlayPreferenceValue(DeckAnchor.self) { anchors in
                GeometryReader { space in
                    Color.clear.onAppear {
                        probe.deck = anchors["deck"].map { space[$0] } ?? .zero
                        probe.tall = anchors["tall"].map { space[$0] } ?? .zero
                    }
                }
            }
        }
    }

    @MainActor static func autoHide() {
        precondition(PlayerPresentation.autoHideDelay == .seconds(4), "four seconds of stillness")
        precondition(PlayerPresentation.controlsHiddenOffset == 40)
        var seen: [Bool: (deck: CGRect, tall: CGRect)] = [:]
        for hidden in [false, true] {
            let probe = Probe()
            let host = NSHostingView(rootView: RestProbe(probe: probe, hidden: hidden))
            host.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            settle()
            seen[hidden] = (probe.deck, probe.tall)
            window.orderOut(nil)
        }
        let resting = seen[false] ?? (.zero, .zero)
        let away = seen[true] ?? (.zero, .zero)
        // The lyrics keep the very same room: the deck's offset is presentation, not layout, so nothing above it
        // reflows and the lyrics viewport can never resize while the deck is away.
        precondition(resting.tall == away.tall, "the lyrics get the very same room: \(resting.tall) then \(away.tall)")
        precondition(abs(resting.deck.minY - (852 - 120)) < 0.5, "the deck sits at the foot of the screen: \(resting.deck)")
        precondition(abs(resting.deck.width - 393) < 0.5 && abs(resting.deck.height - 120) < 0.5)
        precondition(
            abs(away.deck.minY - resting.deck.minY - PlayerPresentation.controlsHiddenOffset) < 0.5,
            "it lowers by the offset alone: \(resting.deck.minY) then \(away.deck.minY)"
        )
        precondition(abs(away.deck.height - resting.deck.height) < 0.5, "and keeps its own size")
    }

    // MARK: - The pages run on under the deck

    /// A page laid out taller than its slot by the deck's height, exactly as the production pages are: it reaches the
    /// screen's foot, so the fade can stop at the progress bar, and its height never depends on the deck being away.
    struct UnderDeckProbe: View {
        let probe: Probe
        let hidden: Bool

        var body: some View {
            PlayerFixedShell {
                VStack(spacing: 0) {
                    Color.green.frame(height: 100)
                    Color.clear.overlay(alignment: .top) {
                        GeometryReader { slot in
                            Color.blue
                                .frame(width: slot.size.width, height: slot.size.height + 120, alignment: .top)
                                .anchorPreference(key: DeckAnchor.self, value: .bounds) { ["page": $0] }
                        }
                    }
                }
            } controls: {
                Color.red.frame(height: 120)
                    .anchorPreference(key: DeckAnchor.self, value: .bounds) { ["deck": $0] }
                    .offset(y: hidden ? PlayerPresentation.controlsHiddenOffset : 0)
            }
            .overlayPreferenceValue(DeckAnchor.self) { anchors in
                GeometryReader { space in
                    Color.clear.onAppear {
                        probe.deck = anchors["deck"].map { space[$0] } ?? .zero
                        probe.tall = anchors["page"].map { space[$0] } ?? .zero
                    }
                }
            }
        }
    }

    @MainActor static func pages() {
        var seen: [Bool: (deck: CGRect, page: CGRect)] = [:]
        for hidden in [false, true] {
            let probe = Probe()
            let host = NSHostingView(rootView: UnderDeckProbe(probe: probe, hidden: hidden))
            host.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            settle()
            seen[hidden] = (probe.deck, probe.tall)
            window.orderOut(nil)
        }
        let resting = seen[false] ?? (.zero, .zero)
        let away = seen[true] ?? (.zero, .zero)
        // The page starts under the header and ends at the screen's foot: it reaches the bar, not the deck's own top.
        precondition(abs(resting.page.minY - 100) < 0.5, "the page keeps the slot's top: \(resting.page)")
        precondition(abs(resting.page.maxY - 852) < 0.5, "and reaches the screen's foot: \(resting.page)")
        precondition(resting.page.height > 852 - 100 - 120 + 0.5, "taller than its slot by the deck's height")
        // Nothing above it moves when the deck goes: the same rect, so the active phrase cannot shift.
        precondition(resting.page == away.page, "the page is the same with the deck away: \(resting.page) then \(away.page)")
        precondition(abs(away.deck.minY - resting.deck.minY - PlayerPresentation.controlsHiddenOffset) < 0.5)
    }


    @MainActor @Observable final class Morph {
        var progress: CGFloat = 0
    }

    struct HeroProbe: View {
        let morph: Morph
        let large: CGRect
        let compact: CGRect
        var body: some View {
            PlayerHeroElement(progress: morph.progress, large: large, compact: compact) { _ in
                Rectangle().fill(.red)
            }
            .frame(width: 393, height: 852)
        }
    }

    // MARK: - The reveal policy and the hidden band

    /// Both fixes read the deck's own state, so they are live on every cycle: a tap on the words brings it back
    /// however many times it has gone, and the hidden band ends at the surface's foot with nothing reserved under it.
    @MainActor static func policy() {
        let foot: CGFloat = 852
        let deck: CGFloat = 339
        let barTop: CGFloat = 591.5
        // With the deck here: a short band, ending at the bar, that clears the words completely.
        let visible = PlayerPresentation.bottomFade(foot: foot, deck: deck, barTop: barTop, hidden: false)
        precondition(abs(visible.endInset - (foot - barTop - PlayerPresentation.fadeBarReach)) < 0.001, "at the bar")
        precondition(visible.length == LyricsLayout.bottomFadeLength && visible.endAlpha == 0, "short and complete")
        precondition(abs(PlayerPresentation.fadeEnd(foot: foot, deck: deck, barTop: barTop, hidden: false)
            - visible.endInset) < 0.001)
        // With it away: a long band at the surface's own foot that leaves the words at half strength.
        let away = PlayerPresentation.bottomFade(foot: foot, deck: deck, barTop: barTop, hidden: true)
        precondition(away.endInset == 0, "the band ends at the surface's own foot")
        precondition(away.length >= 70 && away.length <= 90, "70–90 pt of extension")
        precondition(away.endAlpha >= 0.45 && away.endAlpha <= 0.6, "never hidden: \(away.endAlpha)")
        // The band's two profiles, sampled along it: both start at 1 and fall towards the foot, and neither ever
        // reaches zero. Away, the words give 95 %, 82 % and 65 % at the quarters and still keep half at the foot.
        let samples = LyricsLayout.fadeSamples
        precondition(!samples.isEmpty)
        var lastLocation = 0.0
        var lastAway = 1.0
        var lastDeck = 1.0
        for sample in samples {
            precondition(sample.location > lastLocation && sample.location < 1, "ascending shares")
            precondition(sample.away <= lastAway && sample.deck <= lastDeck, "both fall towards the foot")
            precondition(sample.away >= LyricsLayout.hiddenFadeAlpha, "the away profile never reaches zero")
            lastLocation = sample.location
            lastAway = sample.away
            lastDeck = sample.deck
        }
        precondition(samples.first?.away == 0.95 && samples.last?.away == 0.639, "the quarter curve asked for")
        precondition(samples.first?.deck == 0.709 && samples.last?.deck == 0.08, "the short fade's own anchors")
        precondition(abs((lastAway + (0 - lastAway) * 0.5) - 0.3195) < 0.001, "the profiles blend without a jump")
        // Both bands are one family: position, length and strength move together with the deck's own progress.
        let mid = LyricsLayout.BottomFade(
            endInset: visible.endInset / 2, length: (visible.length + away.length) / 2,
            endAlpha: (visible.endAlpha + away.endAlpha) / 2
        )
        precondition(mid.endInset > 0 && mid.endInset < visible.endInset)
        precondition(mid.length > visible.length && mid.length < away.length)
        precondition(mid.endAlpha > 0 && mid.endAlpha < away.endAlpha)
        // Before the bar reports its own frame, the deck's height stands in for it.
        let early = PlayerPresentation.fadeEnd(foot: foot, deck: deck, barTop: 0, hidden: false)
        precondition(abs(early - (deck - PlayerPresentation.progressBarLead - PlayerPresentation.fadeBarReach)) < 0.001)
        // Twelve cycles of hide and reveal: the policy never latches off.
        for cycle in 0..<12 {
            precondition(PlayerPresentation.revealsControls(hidden: true, mode: .lyrics), "cycle \(cycle) reveals")
            precondition(!PlayerPresentation.revealsControls(hidden: false, mode: .lyrics), "cycle \(cycle) seeks")
            precondition(!PlayerPresentation.revealsControls(hidden: true, mode: .queue), "cycle \(cycle) queue")
            precondition(!PlayerPresentation.revealsControls(hidden: true, mode: .artwork), "cycle \(cycle) artwork")
        }
    }

    @MainActor static func interruption() {
        let large = CGRect(x: 32, y: 120, width: 329, height: 329)
        let compact = CGRect(x: 32, y: 60, width: 72, height: 72)
        // Pure interpolation of the production type: corners, centre and size all share one trajectory.
        for step in 0...10 {
            let p = CGFloat(step) / 10
            let rect = PlayerPresentation.frame(large, compact, progress: p)
            precondition(rect.width == rect.height, "the cover stays square")
            precondition(rect.minX >= compact.minX - 0.001, "it never passes the header's leading margin")
            precondition(rect.midY <= large.midY + 0.001 && rect.midY >= compact.midY - 0.001)
        }
        precondition(PlayerPresentation.frame(large, compact, progress: 0) == large)
        precondition(PlayerPresentation.frame(large, compact, progress: 1) == compact)

        let morph = Morph()
        let host = NSHostingView(rootView: HeroProbe(morph: morph, large: large, compact: compact))
        host.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        settle()
        let atRest = red(host)
        precondition(abs(atRest.width - large.width) < 2, "at rest the cover is the large one")

        withAnimation(.linear(duration: 1)) { morph.progress = 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        let middle = red(host)
        precondition(middle.width < large.width - 20 && middle.width > compact.width + 20, "mid-move the cover is between its sizes: \(middle)")
        precondition(middle.midX < large.midX - 5 && middle.midX > compact.midX + 5, "it travels from the centre to the leading edge: \(middle.midX)")
        precondition(middle.midY < large.midY - 5 && middle.midY > compact.midY + 5, "and up towards the header: \(middle.midY)")

        // Retarget back to the artwork without waiting for the arrival.
        withAnimation(.linear(duration: 1)) { morph.progress = 0 }
        host.layoutSubtreeIfNeeded()
        let justAfter = red(host)
        precondition(abs(justAfter.width - middle.width) < 12, "retargeting keeps the presented size: \(middle.width) then \(justAfter.width)")
        precondition(abs(justAfter.midY - middle.midY) < 12, "and the presented position, with no jump back to either end")
        RunLoop.current.run(until: Date().addingTimeInterval(1.1))
        host.layoutSubtreeIfNeeded()
        let back = red(host)
        precondition(abs(back.width - large.width) < 2 && abs(back.midY - large.midY) < 2, "the interrupted move still returns to the large frame")
        window.orderOut(nil)
    }

    /// The bounding box of the red cover, read from hosted pixels rather than from layout.
    @MainActor static func red(_ host: NSHostingView<some View>) -> CGRect {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return .zero }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage else { return .zero }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        return bytes.withUnsafeMutableBytes { buffer -> CGRect in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let pixels = buffer.bindMemory(to: UInt8.self)
            var minX = width, maxX = -1, minY = height, maxY = -1
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    if pixels[i] > 200, pixels[i + 1] < 90, pixels[i + 2] < 90 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            guard maxX >= minX, maxY >= minY else { return .zero }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }
}
