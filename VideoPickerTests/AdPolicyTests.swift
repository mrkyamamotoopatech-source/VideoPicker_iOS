//
//  AdPolicyTests.swift
//  VideoPickerTests
//

import Testing
@testable import VideoPicker

struct AdPolicyTests {

    @Test func distributedBuildShowsAds() {
        #expect(AdPolicy.decide(isDeveloperBuild: false))
    }

    @Test func developerBuildHidesAds() {
        #expect(!AdPolicy.decide(isDeveloperBuild: true))
    }
}
