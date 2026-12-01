import XCTest
import Foundation
import LibraryKit
@testable import Recommender

final class HabitRuleTests: XCTestCase {
    private func labels(_ c: SemanticCategory?, removed: Int, kept: Int) -> [(category: SemanticCategory?, isRemove: Bool)] {
        Array(repeating: (category: c, isRemove: true), count: removed)
            + Array(repeating: (category: c, isRemove: false), count: kept)
    }

    func test_habits_needEightRemovesAndLowKeepRatio() {
        XCTAssertEqual(HabitRule.habits(labels(.food, removed: 5, kept: 2)), [.food])
        XCTAssertEqual(HabitRule.habits(labels(.food, removed: 4, kept: 0)), [])
        XCTAssertEqual(HabitRule.habits(labels(.food, removed: 5, kept: 3)), [])
        XCTAssertEqual(HabitRule.habits(labels(nil, removed: 20, kept: 0)), [])
    }

    private func asset(_ id: String, fav: Bool = false, album: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: Date(timeIntervalSince1970: 1000), modificationDate: nil, mediaType: .image,
                  pixelWidth: 100, pixelHeight: 100, fileSize: 1, isFavorite: fav, isScreenshot: false,
                  isInUserAlbum: album, hasAdjustments: false)
    }

    private func maybe(_ id: String, _ kind: ClutterKind = .food, album: Bool = false, ticked: Bool = false,
                       fav: Bool = false) -> Suggestion {
        Suggestion(id: id, asset: asset(id, fav: fav, album: album), groupID: UUID(), keeperID: nil,
                   reason: "Food photo", startsTicked: ticked, kind: .clutter(kind))
    }

    func test_habit_ticksMaybe_notFavouriteAlbumProtected() {
        let input = [maybe("a"), maybe("fav", fav: true), maybe("alb", album: true), maybe("prot")]
        let out = HabitRule.apply(input, categoryOf: { _ in .food }, habits: [.food], protected: ["prot"], hasFaces: { _ in false })
        XCTAssertEqual(out.map(\.startsTicked), [true, false, false, false])
    }

    func test_habit_appendsReason() {
        let out = HabitRule.apply([maybe("a")], categoryOf: { _ in .food }, habits: [.food], protected: [], hasFaces: { _ in false })
        XCTAssertEqual(out[0].reason, "Food photo · you usually remove these")
    }

    func test_habit_otherCategoriesAndKindsUntouched() {
        let input = [maybe("a"), maybe("b", .blurry), maybe("c")]
        let out = HabitRule.apply(input, categoryOf: { $0 == "c" ? .scenery : .food }, habits: [.food], protected: [], hasFaces: { _ in false })
        XCTAssertEqual(out.map(\.startsTicked), [true, false, false])
        XCTAssertEqual(out[1].reason, "Food photo")
    }

    func test_habit_doesNotTickScreenWithFaces() {
        let input = [maybe("face", .screen), maybe("noface", .screen)]
        let out = HabitRule.apply(input, categoryOf: { _ in .screen }, habits: [.screen], protected: [],
                                  hasFaces: { $0 == "face" })
        XCTAssertEqual(out.map(\.startsTicked), [false, true])
        XCTAssertEqual(out[0].reason, "Food photo")
    }

    func test_habit_facesDoNotBlockOtherCategories() {
        let out = HabitRule.apply([maybe("a")], categoryOf: { _ in .food }, habits: [.food], protected: [],
                                  hasFaces: { _ in true })
        XCTAssertTrue(out[0].startsTicked)
    }

    /// Guards the raw-string link `kind.rawValue == category.rawValue` in HabitRule.apply.
    func test_everyClutterCategory_mapsToClutterKindWithSameRawValue() {
        for c in SemanticCategory.allCases where c != .normal && c != .black {
            XCTAssertNotNil(ClutterKind(rawValue: c.rawValue), "\(c)")
        }
    }
}
