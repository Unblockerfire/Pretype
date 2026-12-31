import XCTest
@testable import Pretype

@MainActor
final class PersonalTests: XCTestCase {
    func testAllExampleTyposAndDictionaryGeneralization() {
        let dictionary = PersonalSpelling.Dictionary()
        let pairs = [
            "teh": "the", "modle": "model", "pricxing": "pricing", "priocing": "pricing",
            "schdeuling": "scheduling", "applacation": "application", "wactualyt": "actually",
            "coustmor": "customer", "yoou": "you", "annd": "and", "mispell": "misspell",
            "dtaa": "data", "scedule": "schedule"
        ]
        for _ in 0..<3 {
            for (wrong, right) in pairs {
                XCTAssertEqual(dictionary.correct(wrong, before: "", strength: .aggressive, kept: []),
                               .replace(right), wrong)
            }
        }
    }

    func testStrengthAndPreservation() {
        let dictionary = PersonalSpelling.Dictionary()
        XCTAssertEqual(dictionary.correct("teh", before: "", strength: .conservative, kept: []), .replace("the"))
        XCTAssertEqual(dictionary.correct("wactualyt", before: "", strength: .balanced, kept: []), .unchanged)
        XCTAssertEqual(dictionary.correct("wactualyt", before: "", strength: .aggressive, kept: []), .replace("actually"))
        for wanted in ["lmfao", "wip", "Carson", "macOS", "api", "JWT", "modle"] {
            XCTAssertEqual(dictionary.correct(wanted, before: "", strength: .aggressive, kept: ["modle"]), .unchanged)
        }
        XCTAssertEqual(dictionary.correct("teh", before: "https://", strength: .aggressive, kept: []), .unchanged)
        XCTAssertEqual(dictionary.correct("teh", before: "is_", strength: .aggressive, kept: []), .unchanged)
    }

    func testContractionsPrecedeSuggestionsAndRespectCaseAndContext() {
        let dictionary = PersonalSpelling.Dictionary()
        let pairs = ["im": "I'm", "dont": "don't", "cant": "can't", "didnt": "didn't",
                     "wasnt": "wasn't", "doesnt": "doesn't", "wouldnt": "wouldn't",
                     "youre": "you're", "ive": "I've", "nwe": "new"]
        for strength in CorrectionStrength.allCases {
            for (input, expected) in pairs {
                XCTAssertEqual(dictionary.correct(input, before: "", strength: strength, kept: []),
                               .replace(expected), input)
            }
        }
        XCTAssertEqual(dictionary.correct("Youre", before: "Hi! ", strength: .balanced, kept: []), .replace("You're"))
        for word in ["IM", "IVE", "DONT", "idk", "in", "its", "were", "well", "ill"] {
            XCTAssertEqual(dictionary.correct(word, before: "", strength: .aggressive, kept: []), .unchanged, word)
        }
        for (word, before) in [("im", "send an "), ("cant", "measure the "), ("wont", "as is her ")] {
            XCTAssertEqual(dictionary.correct(word, before: before, strength: .aggressive, kept: []), .unchanged)
        }
        XCTAssertEqual(dictionary.correct("im", before: "", strength: .aggressive, kept: ["im"]), .unchanged)
        XCTAssertEqual(dictionary.correct("cant", before: "", after: " angle", strength: .aggressive, kept: []), .unchanged)
    }

    func testChromiumBlockOffsetsPreserveTextAndUseUTF16() {
        let text = "🌊 first\nim here\nthird"
        let offsets = PersonalFieldOffsets(blockText: text)
        XCTAssertEqual(offsets.axString(text), "🌊 firstim herethird")
        XCTAssertEqual(offsets.axRange(NSRange(location: 9, length: 7)), NSRange(location: 8, length: 7))
        XCTAssertEqual(offsets.textRange(NSRange(location: 8, length: 7)), NSRange(location: 9, length: 7))
        XCTAssertEqual(offsets.textRange(NSRange(location: 0, length: 8)), NSRange(location: 0, length: 8))
        XCTAssertEqual(offsets.textRange(NSRange(location: 15, length: 5)), NSRange(location: 17, length: 5))
    }

    func testBoundaryPositionsAcrossRapidTypingAndPunctuation() {
        var keys = PersonalBoundaries()
        let text = "teh, modle yoou! coustmor"
        for char in text {
            if char.isLetter { keys.letter() } else { keys.boundary(char) }
        }
        let words = keys.takeMarks().compactMap {
            PersonalBoundaries.word(at: $0, position: keys.position, in: text, caret: text.utf16.count)
        }
        XCTAssertEqual(words.map(\.text), ["teh", "modle", "yoou"])
        XCTAssertTrue(keys.takeMarks().isEmpty)
        let wrongPosition = PersonalBoundaries.Mark(position: 4, precedingKeys: 3, delimiter: " ")
        XCTAssertNil(PersonalBoundaries.word(at: wrongPosition, position: 4, in: "teh,", caret: 4))
        let dot = PersonalBoundaries.Mark(position: 4, precedingKeys: 3, delimiter: ".")
        XCTAssertNil(PersonalBoundaries.word(at: dot, position: 7, in: "teh.com", caret: 7))
    }

    func testProofreadingPreservesVoiceAndRejectsRewrites() {
        let dictionary = PersonalSpelling.Dictionary()
        let original = "okay so i want to chnage the pricxing but i dont know how to do it lmfao"
        let proof = PersonalProofreading.local(original, dictionary: dictionary, kept: [])
        XCTAssertEqual(proof, "Okay, so I want to change the pricing, but I don't know how to do it lmfao.")
        XCTAssertEqual(PersonalProofreading.local("im here but i cant chnage it", dictionary: dictionary, kept: []),
                       "I'm here, but I can't change it.")
        XCTAssertEqual(PersonalProofreading.local("they is waiting for me", dictionary: dictionary, kept: []),
                       "They are waiting for me.")
        XCTAssertFalse(PersonalProofreading.accepts("I'd like to revise our prices.", comparedWith: proof, kept: []))
        XCTAssertFalse(PersonalProofreading.accepts(proof.replacingOccurrences(of: "lmfao", with: "Lmfao"),
                                                   comparedWith: proof, kept: []))
        XCTAssertTrue(PersonalProofreading.accepts("We were here!", comparedWith: "We was here.", kept: []))
        XCTAssertTrue(PersonalProofreading.containsSensitiveText("password = fake-validation-only"))
        XCTAssertTrue(PersonalProofreading.containsSensitiveText("API key: sample-test-only"))
        XCTAssertFalse(PersonalProofreading.containsSensitiveText(original))
    }

    func testCloudURLRules() throws {
        var config = APIConfig(provider: .custom, kind: .text, enabled: true)
        config.model = "test-model"
        for url in ["https://gateway.example/v1", "http://127.0.0.1:8547/v1"] {
            config.baseURL = url
            XCTAssertNoThrow(try PersonalInference.endpoint(config))
        }
        for url in ["http://gateway.example/v1", "https://user:pw@gateway.example/v1", "https://example.com/v1?key=x"] {
            config.baseURL = url
            XCTAssertThrowsError(try PersonalInference.endpoint(config))
        }
    }
}
