import Testing
import Foundation
import NexioDomain

/// The Kling studio's pure logic: the config file, the prompt template and Claude's shot list. No network, no video.
struct KlingDirectorTests {
    @Test func theConfigFileKeepsDefaultsForMissingKeysAndBringsBadValuesIntoRange() {
        let json = Data(#"{"finalResolution":"4k","qcMaxRetries":40,"minProductPhotos":0,"shotMaxSeconds":2}"#.utf8)
        let c = KlingStudioConfig.load(json: json, template: "# a comment\n{subject} does {action}. Avoid: {negative}.")
        #expect(c.finalResolution == "4k" && c.draftResolution == "720p")
        #expect(c.qcMaxRetries == 5 && c.minProductPhotos == 1 && c.shotMaxSeconds >= c.shotMinSeconds)
        #expect(c.promptTemplate == "{subject} does {action}. Avoid: {negative}.")
        #expect(c.resolution(.draft) == "720p" && c.resolution(.final) == "4k")
        #expect(KlingStudioConfig.load(json: Data("not json".utf8), template: nil).finalResolution == "1080p")
    }

    @Test func aProductShotIsWrittenFromTheTemplateWithItsReferenceAndTheCameraMoving() {
        let config = KlingStudioConfig()
        let shot = Shot(seconds: 6, uses: ["product"], subject: "", action: "rests on wet black stone", negative: "fingerprints, flicker")
        let text = KlingPrompt.render(shot, config: config, productName: "Band 11", productLook: "A slim band, 2 cm wide.")
        #expect(text.hasPrefix("@product (@product is the Band 11). rests on wet black stone."))
        #expect(text.contains("Camera: slow orbit around the subject, 100mm macro lens."))              // the camera moves, not the product
        #expect(text.contains(config.productMotionRule) && text.contains(config.style))
        #expect(text.contains("Avoid: fingerprints, flicker, deformed product"))                         // own negatives first, each once
        #expect(text.components(separatedBy: "flicker").count == 2)
        #expect(text.hasSuffix("@product exactly: A slim band, 2 cm wide.") && text.count <= 2500)
    }

    @Test func aShotListForAnotherProductIsRefused() {
        let list = #"{"style_bible":"warm","shots":[{"seconds":6,"uses":["product"],"product_id":"OTHER","subject":"@product","action":"turns"}]}"#
        #expect(throws: AiException.self) {
            _ = try KlingDirector.parse(list, totalSeconds: 12, config: KlingStudioConfig(), productId: "P-1", productName: "Band", productLook: nil)
        }
    }

    @Test func theShotListIsReadAndItsLengthsFitTheVideo() throws {
        let list = #"""
        Sure: {"style_bible":"warm amber","voiceover":"Hi","caption":"New","shots":[
          {"seconds":3,"uses":["presenter"],"subject":"@presenter","action":"smiles","continues_previous":true},
          {"seconds":30,"uses":["product"],"product_id":"p-1","subject":"@product","action":"on stone","camera":"push-in","lens":"macro"}]}
        """#
        let plan = try #require(try KlingDirector.parse(list, totalSeconds: 12, config: KlingStudioConfig(), productId: "P-1", productName: "Band", productLook: nil))
        #expect(plan.scenes.map(\.seconds).reduce(0, +) == 12 && plan.scenes.allSatisfy { (3...6).contains($0.seconds) })
        #expect(plan.scenes[0].shot?.continuesPrevious == false)                                   // the first shot never chains
        #expect(plan.scenes[1].shot?.productId == "P-1" && plan.styleBible == "warm amber")
        // No product chosen: a product shot loses its reference instead of inventing one.
        let none = try #require(try KlingDirector.parse(list, totalSeconds: 15, config: KlingStudioConfig(), productId: nil, productName: nil, productLook: nil))
        #expect(none.scenes[1].shot?.hasProduct == false && !none.scenes[1].prompt.contains("@product"))
    }

    @Test func aCheckIsReadAndAnUnreadableOneNeverFailsAClip() {
        #expect(KlingDirector.parseCheck(#"{"pass":false,"issues":["logo warped"]}"#) == ShotCheck(verdict: .failed, issues: ["logo warped"]))
        #expect(KlingDirector.parseCheck("I think it is fine") == nil)
    }

    @Test func aProductKeepsUpToFourPhotosEachOnce() {
        var p = Product(name: "Band")
        for id in [5, 6, 5, 7, 8, 9] as [Int64] { p.addPhoto(id) }
        #expect(p.allPhotoIds == [5, 6, 7, 8] && p.photoMediaId == 5)
    }
    @Test func eachShotsHeadlineAndSubtitleLandOnTheTimeline() throws {
        let list = #"""
        {"shots":[
          {"seconds":4,"subject":"a","action":"b","title":"Noise cancelling","highlight":"Noise","subtitle":"Four microphones silence the street."},
          {"seconds":5,"subject":"c","action":"d","title":"Sony WH-1000XM4C"}]}
        """#
        let plan = try #require(try KlingDirector.parse(list, totalSeconds: 9, config: KlingStudioConfig(), productId: nil, productName: nil, productLook: nil))
        let layers = KlingDirector.overlays(for: plan.scenes, transitionSeconds: 0.35)
        #expect(layers.count == 3)
        #expect(layers[0].look == .headline && layers[0].highlight == "Noise" && layers[1].look == .subtitle)
        // The second shot starts one dissolve before the first one ends.
        #expect(abs(layers[2].start - (4 - 0.35 + 0.15)) < 0.001)
    }
    @Test func theChosenStyleGoesIntoTheTaskAndTheTitleColours() throws {
        for style in VideoStyle.allCases {
            let task = KlingDirector.prompt(brief: "b", totalSeconds: 20, aspect: "9:16", presenter: false, product: nil, config: KlingStudioConfig(),
                                            speak: "Russian", captionLanguage: "Uzbek", style: style)
            #expect(task.contains(style.direction))
        }
        let list = #"{"shots":[{"seconds":4,"subject":"a","action":"b","title":"Soft sound","highlight":"Soft"}]}"#
        let plan = try #require(try KlingDirector.parse(list, totalSeconds: 4, config: KlingStudioConfig(), productId: nil, productName: nil, productLook: nil))
        let minimal = KlingDirector.overlays(for: plan.scenes, transitionSeconds: 0.35, style: .minimal)
        #expect(minimal.first?.textHex == "#111111" && minimal.first?.accentHex == nil && minimal.first?.uppercase == false)
        #expect(VideoStyle(rawValue: "9") == nil && VideoStyle.default == .bluePower)
    }
    @Test func specLabelsAndThePriceBecomeChipsOnlyInTheInfographicStyles() throws {
        let list = #"{"shots":[{"seconds":4,"subject":"a","action":"b","title":"Sound","labels":["4 microphones","QN1 chip","third"],"price":"$235"}]}"#
        let plan = try #require(try KlingDirector.parse(list, totalSeconds: 4, config: KlingStudioConfig(), productId: nil, productName: nil, productLook: nil))
        let blue = KlingDirector.overlays(for: plan.scenes, transitionSeconds: 0.35, style: .infoBlue)
        #expect(blue.filter { $0.look == .chip }.map(\.slot) == [0, 1, 9])
        #expect(KlingDirector.overlays(for: plan.scenes, transitionSeconds: 0.35, style: .minimal).allSatisfy { $0.look != .chip })
        let task = KlingDirector.prompt(brief: "b", totalSeconds: 8, aspect: "9:16", presenter: false, product: nil, config: KlingStudioConfig(), speak: "Russian", captionLanguage: "Uzbek", style: .infoBlue)
        #expect(task.contains("\"labels\""))
    }
}
