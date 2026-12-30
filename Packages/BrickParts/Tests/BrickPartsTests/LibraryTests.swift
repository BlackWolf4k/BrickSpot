import Foundation
import Testing
import simd
@testable import BrickParts

@Suite struct ArchiveTests {
    private func archive(_ data: Data) throws -> Archive? {
        let file = FileManager.default.temporaryDirectory.appending(path: "BrickPartsTests-\(UUID().uuidString).zip")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return Archive(url: file)
    }

    @Test func filesComeOutAsTheyWentIn() throws {
        let long = String(repeating: "1 16 0 0 0 1 0 0 0 1 0 0 0 1 stud.dat\n", count: 500)
        let a = try #require(try archive(Packing.zip([("a/Long.dat", long, true), ("b/plain.txt", "as it is", false)], comment: "a note at the end")))
        #expect(a.read("a/long.dat").map { String(decoding: $0, as: UTF8.self) } == long)
        #expect(a.read("B/PLAIN.TXT").map { String(decoding: $0, as: UTF8.self) } == "as it is")
        #expect(a.contains("a/long.dat") && !a.contains("long.dat"))
        #expect(a.read("missing") == nil)
    }

    @Test func otherFilesAreRefused() throws {
        #expect(try archive(Data("this is not an archive, whatever its name may say".utf8)) == nil)
        #expect(try archive(Data()) == nil)
        // Cut off in the middle of the table of contents.
        let whole = Packing.zip([("a", "one", false), ("b", "two", false)])
        #expect(try archive(whole.dropLast(30)) == nil)
    }

    @Test func gzipWithAndWithoutName() {
        for name in [nil, "list.csv"] { #expect(Packing.gzip("1,2,3\n4,5,6", name: name).gunzipped == Data("1,2,3\n4,5,6".utf8)) }
        #expect(Data("1,2,3 and some more so that it is long enough".utf8).gunzipped == nil)
    }
}

@Suite struct LibraryTests {
    @Test func elementsLeadToTheirShape() throws {
        let toy = try ToyLibrary()
        defer { toy.remove() }
        let library = try #require(PartLibrary(folder: toy.folder))
        let plain = try #require(library.element("302421"))
        #expect(plain.file == "3024" && plain.color == 72 && !plain.isPrinted)
        // A print does not change the shape, and neither does a newer design number.
        let printed = try #require(library.element("302422"))
        #expect(printed.file == "3024" && printed.isPrinted)
        #expect(library.element("302423")?.file == "30008")
        #expect(library.element("302424") == nil && library.element("1") == nil)
        #expect(library.name(of: "30008") == "plate 1 × 1 with stripe")
    }

    @Test func colours() throws {
        let toy = try ToyLibrary()
        defer { toy.remove() }
        let palette = try #require(PartLibrary(folder: toy.folder)).palette
        #expect(palette[72]?.rgb == SIMD3(100, 100, 100) && palette[72]?.isClear == false)
        // LEGO's own number for clear orange.
        #expect(palette[57]?.isClear == true && palette[182]?.rgb == palette[57]?.rgb)
    }

    @Test func shapesComeInMillimetresWithTheStudsUp() throws {
        let toy = try ToyLibrary()
        defer { toy.remove() }
        let library = try #require(PartLibrary(folder: toy.folder)), mesh = try #require(library.mesh("3024")), (low, high) = mesh.bounds
        #expect(simd_distance(low, SIMD3(-4, -4, -3.6)) < 0.01 && simd_distance(high, SIMD3(4, 4, 1.6)) < 0.01)
        #expect(mesh.studs.count == 1 && simd_distance(mesh.studs[0].foot, .zero) < 1e-4 && simd_distance(mesh.studs[0].up, SIMD3(0, 0, 1)) < 1e-4)
        #expect(mesh.roles.count(where: { $0 == .stud }) == 1 && mesh.triangleCount == 2 * 11 + 1)
        // Colour 16 stands for the colour of the piece, everything else for itself.
        #expect(Set(mesh.colors) == [16, 4] && mesh.colors.count == mesh.triangleCount)
        #expect(mesh.edges.count == 6)
        #expect(library.mesh("nothing") == nil)
    }

    @Test func missingLibraryIsNoLibrary() { #expect(PartLibrary(folder: URL(fileURLWithPath: "/nowhere")) == nil) }

    @Test(arguments: [
        ("Plate  2 x  4", "plate 2 × 4"),
        ("Slope Brick 45  2 x  1", "slope brick 45° 2 × 1"),
        ("Tile  1 x  2 with Groove", "tile 1 × 2"),
        ("Brick  1 x  2 x  1.667 with  2 Studs on 1 Side with Something Else", "brick 1 × 2 × 1.667 with 2 studs on 1 side"),
        ("Tile  2 x  2 Round with Stud (Obsolete)", "tile 2 × 2 round with stud"),
        ("Technic Axle  3", "Technic axle 3"),
        ("Technic Pin with Friction with Click Rotation Pin", "Technic pin with click rotation pin"),
        ("=Technic Pin Towball with Friction", "Technic pin towball with friction"),
        ("~Slope Plate 45  2 x  1 x 0.667", "slope plate 45° 2 × 1 × ⅔"),
    ])
    func everydayNames(title: String, name: String) { #expect(PartLibrary.name(from: title.split(separator: " ").joined(separator: " ")) == name) }
}

private let real = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../Library").standardizedFileURL

/// Runs on the real part library when it lies in the project's `Library` folder.
@Suite(.enabled(if: FileManager.default.fileExists(atPath: real.appending(path: "LDraw/complete.zip").path))) struct RealLibraryTests {
    static let library = PartLibrary(folder: real)

    @Test(arguments: [("3022", SIMD3<Float>(16, 16, 3.2)), ("3020", SIMD3(32, 16, 3.2)), ("3001", SIMD3(32, 16, 9.6)), ("3068b", SIMD3(16, 16, 3.2)), ("4162", SIMD3(64, 8, 3.2))])
    func partsHaveTheirSize(file: String, size: SIMD3<Float>) throws {
        let mesh = try #require(Self.library?.mesh(file)), (low, high) = mesh.bounds, studs: Float = mesh.studs.isEmpty ? 0 : 1.6
        #expect(simd_reduce_max(simd_abs(high - low - size - SIMD3(0, 0, studs))) < 0.05)
    }

    @Test func platesHaveADentUnderEveryStud() throws {
        let library = try #require(Self.library)
        for (file, dents) in [("3022", 4), ("3020", 8), ("3024", 1), ("3068b", 0)] {
            let mesh = try #require(library.mesh(file)).withDents()
            #expect(mesh.dents.count == dents, "\(file)")
            #expect(mesh.dents.allSatisfy { $0.up.z < -0.99 })
            #expect(mesh.colors.count == mesh.triangleCount && mesh.roles.count == mesh.triangleCount)
        }
    }

    @Test func elementNumbersOfTheSet() throws {
        let library = try #require(Self.library)
        for (number, name, color) in [("4211043", "plate 2 × 3", 72), ("4568734", "tile 1 × 3", 72), ("4211008", "tile 1 × 8", 72)] {
            let e = try #require(library.element(number))
            #expect(library.name(of: e.file) == name && e.color == color)
        }
    }
}

@Suite struct RasterTests {
    @Test func theNearerTriangleIsInFront() {
        var r = Raster(width: 20, height: 20)
        // A far one all over, a near one in the top left corner.
        r.draw([SIMD3(-50, -50, 1), SIMD3(100, -50, 1), SIMD3(-50, 100, 1), SIMD3(0, 0, 5), SIMD3(8, 0, 5), SIMD3(0, 8, 5)])
        #expect(r.triangle[1 * 20 + 1] == 1 && r.nearness[1 * 20 + 1] == 5)
        #expect(r.triangle[10 * 20 + 10] == 0)
        #expect(r.triangle.count(where: { $0 == 1 }) > 25 && r.triangle.count(where: { $0 == 1 }) < 45)
    }

    @Test func outsideOfThePictureNothingHappens() {
        var r = Raster(width: 8, height: 8)
        r.draw([SIMD3(100, 100, 0), SIMD3(120, 100, 0), SIMD3(100, 120, 0), SIMD3(2, 2, 0), SIMD3(2, 2, 0), SIMD3(2, 2, 0)])
        #expect(r.triangle.allSatisfy { $0 == -1 })
    }
}
