import Foundation
import Testing
@testable import KumoneCore

@Suite("Profile fields cleaning")
struct ProfileFieldsTests {
    @Test func rawJSONNicknameIsRejected() {
        // 2026-12-12 真机：QQ 昵称显示 {"int10":"2","str1":"lz",...}
        #expect(PlatformLoginService.cleanProfileText(
            #"{"int10":"2","str1":"lz","str2":"x"}"#, maxLength: 60) == nil)
        #expect(PlatformLoginService.cleanProfileText("  真实昵称  ", maxLength: 60) == "真实昵称")
        #expect(PlatformLoginService.cleanProfileText("", maxLength: 60) == nil)
        #expect(PlatformLoginService.cleanProfileText(nil, maxLength: 60) == nil)
    }

    @Test func qqHomepagePrefersCreatorNickOverNestedJSON() {
        let object: [String: Any] = [
            "code": 0,
            "data": [
                "creator": [
                    "nick": "真实QQ昵称",
                    "headpic": "https://example.invalid/avatar.jpg",
                    "desc": "签名一句",
                    "isVip": 1,
                ],
                "mymusic": [["name": #"{"int10":"2","str1":"lz"}"#]],
                "other": ["name": "无关名字"],
            ],
        ]
        let fields = PlatformLoginService.profileFields(from: object)
        #expect(fields.nickname == "真实QQ昵称")
        #expect(fields.avatar == "https://example.invalid/avatar.jpg")
        #expect(fields.signature == "签名一句")
        #expect(fields.vip == true)
    }

    @Test func onlyJSONNicknameYieldsNilForFallback() {
        let object: [String: Any] = ["data": ["name": #"{"int10":"2"}"#]]
        #expect(PlatformLoginService.profileFields(from: object).nickname == nil)
    }
}
