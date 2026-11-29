import XCTest
@testable import SidraHackerTab

/// The replies feed against HN's search answers (shape copied from hn.algolia.com, 2026-11-29; names and texts made up).
final class RepliesTests: XCTestCase {
    func testRepliesComeFromASearchAnswerWithoutYourOwn() throws {
        let json = #"""
        {"hits":[
          {"objectID":"105","author":"alice","comment_text":"That is not how <i>tail</i> works on macOS.","created_at_i":1795976107,"parent_id":100,"story_id":90,"story_title":"Reading large files fast","_tags":["comment"]},
          {"objectID":"104","author":"Me_2","comment_text":"my own follow-up","created_at_i":1795976000,"parent_id":100,"story_id":90,"story_title":"Reading large files fast"},
          {"objectID":"103","author":"bob","comment_text":"A top-level comment","created_at_i":1795975000,"parent_id":90,"story_id":90,"story_title":"Reading large files fast"},
          {"objectID":"x","author":"broken","parent_id":1},
          {"objectID":"102","comment_text":"no author","parent_id":100}
        ]}
        """#
        let r = try HN.replies(in: Data(json.utf8), yours: [100: "I measured it: <p>tail takes 0.6 s for 30 MB &amp; perl takes 0.03 s, on the same file, three runs each, warm cache."], user: "me_2")
        XCTAssertEqual(r.map(\.id), [105, 103], "your own reply, a row with no id and one with no author are left out")
        XCTAssertEqual(r[0].by, "alice"); XCTAssertEqual(r[0].story, 90); XCTAssertEqual(r[0].storyTitle, "Reading large files fast")
        XCTAssertEqual(r[0].yours, "I measured it: tail takes 0.6 s for 30 MB & perl takes 0.03 s, on the same file, three run…", "your comment as plain words, cut")
        XCTAssertNil(r[1].yours, "a comment under a followed thread answers nobody of yours")
    }

    func testOneRequestAsksForAllParents() {
        XCTAssertEqual(HN.repliesURL(to: [100, 90]), "https://hn.algolia.com/api/v1/search_by_date?tags=comment&hitsPerPage=100&numericFilters=(parent_id=100,parent_id=90)")
        XCTAssertNotNil(URL(string: HN.repliesURL(to: Array(1...45))), "forty comments and five threads still make a URL")
        XCTAssertEqual(HN.commentsURL(by: "me_2"), "https://hn.algolia.com/api/v1/search_by_date?tags=comment,author_me_2&hitsPerPage=40")
    }

    func testANameGoesIntoAURLAsItIs() {
        XCTAssertEqual(HN.userName("  pg "), "pg")
        XCTAssertEqual(HN.userName("me_2-x"), "me_2-x")
        XCTAssertEqual(HN.userName("a&tags=story,b"), "atagsstoryb", "nothing that changes the query gets through")
        XCTAssertEqual(HN.userName(""), "")
    }

    func testAPastedLinkOrNumberNamesAnItem() {
        XCTAssertEqual(HN.itemID("https://news.ycombinator.com/item?id=50690685"), 50690685)
        XCTAssertEqual(HN.itemID(" https://news.ycombinator.com/reply?id=123456&goto=x "), 123456)
        XCTAssertEqual(HN.itemID("50690685"), 50690685)
        XCTAssertNil(HN.itemID("2024"), "a year is a search, not an item")
        XCTAssertNil(HN.itemID("https://example.com/item?id=5"))
        XCTAssertNil(HN.itemID("rust async"))
    }

    @MainActor func testNewRepliesAreTheOnesAboveTheNewestSeen() {
        let m = AppModel()
        m.replies = [105, 103, 99].map { Reply(id: $0, by: "a", time: 0, text: "", parent: 1, story: 1, storyTitle: "") }
        m.repliesSeen = 100
        XCTAssertEqual(m.newReplies, 2)
        XCTAssertTrue(m.isNew(m.replies[0])); XCTAssertFalse(m.isNew(m.replies[2]))
        m.markRepliesSeen()
        XCTAssertEqual(m.newReplies, 0); XCTAssertEqual(m.repliesSeen, 105)
        m.replies = []; m.markRepliesSeen()
        XCTAssertEqual(m.repliesSeen, 105, "an empty answer does not forget what was seen")
        // Following a thread by number or link.
        m.followed = []
        XCTAssertTrue(m.follow("https://news.ycombinator.com/item?id=50690685")); XCTAssertTrue(m.follow("50690685")); XCTAssertTrue(m.follow("77"))
        XCTAssertEqual(m.followed, [77, 50690685], "once each, newest first")
        XCTAssertFalse(m.follow("not a number"))
        m.followed = []; m.replies = []; m.repliesSeen = 0
    }
}
