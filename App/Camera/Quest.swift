import ManualKit
import PieceFinder
import SwiftUI

/// A piece that is to be lit up on the table, and how far that has come.
@Observable
final class Quest {
    /// What it is. If the manual does not tell for sure, it is one of several.
    let elements: [ManualIndex.Element]
    let step: Int?
    /// How many of it the step needs.
    let count: Int
    /// Somebody clicked it, and it stays lit until it is put away. Otherwise the pointer just rests on it, and nothing is done for it that would
    /// disturb anybody.
    var isPicked: Bool

    /// How the search for it is going: `looking`, `flashing` or `done`.
    var phase = Spotter.Phase.looking
    var lights: [Spotter.Light] = []
    /// Whether the part library knows what it looks like.
    var isKnown = true

    /// The user was not happy with what room light showed.
    @ObservationIgnored var insistsOnFlash = false
    /// Photos with flash that were taken for it, and what the table looked like at the last one.
    @ObservationIgnored var flashes: (count: Int, last: Glance?) = (0, nil)

    init(_ elements: [ManualIndex.Element], step: Int?, count: Int, isPicked: Bool) {
        self.elements = elements
        self.step = step
        self.count = count
        self.isPicked = isPicked
    }

    /// The only part it can be.
    var element: ManualIndex.Element? { elements.count == 1 ? elements[0] : nil }

    #if RELEASE
    /// A lit piece has been taken since. Nobody counts them, so there is no telling how many are still needed.
    var isTouched = false
    /// How many are to be found.
    var left: Int { count }
    #else
    /// Pieces that disappeared from where they were lit up.
    var takenCount = 0
    /// How many are still to be found.
    var left: Int { count - takenCount }
    #endif

    func isAbout(_ elements: [ManualIndex.Element], step: Int?) -> Bool { self.step == step && self.elements.map(\.id) == elements.map(\.id) }

    /// The table is another one.
    func startAnew() {
        lights = []
        #if RELEASE
        isTouched = false
        #else
        takenCount = 0
        #endif
        flashes = (0, nil)
        phase = .looking
    }
}
