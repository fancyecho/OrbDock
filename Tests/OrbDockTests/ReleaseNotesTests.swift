import XCTest
@testable import OrbDock

final class ReleaseNotesTests: XCTestCase {
    func testNotesReadAsWrittenForARelease() {
        // The shape every OrbDock release has.
        let notes = ReleaseNotes(markdown: """
        ## ✋ 拖动更跟手
        - 图标现在紧贴光标移动。
        - 触感只震一次。

        ## 🖱 右键菜单
        - 菜单从图标旁边弹出。

        > 校验文件 `OrbDock-1.4.1.dmg.sha256` 已同步发布。
        """)
        XCTAssertEqual(notes.sections, [
            .init(emoji: "✋", title: "拖动更跟手", blocks: [
                .item("图标现在紧贴光标移动。", marker: nil, level: 0),
                .item("触感只震一次。", marker: nil, level: 0),
            ]),
            .init(emoji: "🖱", title: "右键菜单", blocks: [
                .item("菜单从图标旁边弹出。", marker: nil, level: 0),
                .remark("校验文件 `OrbDock-1.4.1.dmg.sha256` 已同步发布。"),
            ]),
        ])
    }

    func testNoMarkIsLeftInWhatIsRead() {
        let text = ReleaseNotes.inline("**彻底消除闪烁**：拆分 `isExpanded`，详见 [说明](https://example.com)。")
        XCTAssertEqual(String(text.characters), "彻底消除闪烁：拆分 isExpanded，详见 说明。")
        XCTAssertEqual(text.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testListsNestAndCount() {
        let notes = ReleaseNotes(markdown: """
        1. 第一
        2) 第二
          - 细节
            * 更细
        - [x] 已完成
        + 加号
        """)
        XCTAssertEqual(notes.sections, [.init(blocks: [
            .item("第一", marker: "1", level: 0),
            .item("第二", marker: "2", level: 0),
            .item("细节", marker: nil, level: 1),
            .item("更细", marker: nil, level: 2),
            .item("已完成", marker: nil, level: 0),
            .item("加号", marker: nil, level: 0),
        ])])
    }

    func testLinesThatBelongTogetherStayTogether() {
        let notes = ReleaseNotes(markdown: "第一行\n第二行\n\n另一段\n- 一条\n  接着说\n\n> 旁注\n> 还是旁注")
        XCTAssertEqual(notes.sections, [.init(blocks: [
            .paragraph("第一行\n第二行"),
            .paragraph("另一段"),
            .item("一条\n接着说", marker: nil, level: 0),
            .remark("旁注\n还是旁注"),
        ])])
    }

    func testWhatCannotBeShownIsLeftOut() {
        let notes = ReleaseNotes(markdown: "<!-- 模板\n说明 -->\n![截图](https://example.com/a.png)\n---\n### 修复 ###\n```\nlet a = 1\n  - 不是列表\n```")
        XCTAssertEqual(notes.sections, [.init(title: "修复", blocks: [.code("let a = 1\n  - 不是列表")])])
    }

    func testHashtagsAndNumbersAreNotMarkup() {
        let notes = ReleaseNotes(markdown: "#5 号问题\n1.5 倍放大\n-不是列表")
        XCTAssertEqual(notes.sections, [.init(blocks: [.paragraph("#5 号问题\n1.5 倍放大\n-不是列表")])])
    }

    func testOnlyPicturesCountAsAHeadingsIcon() {
        XCTAssertEqual(ReleaseNotes.splitEmoji(from: "🛠 修复").emoji, "🛠")
        XCTAssertEqual(ReleaseNotes.splitEmoji(from: "🖱️ 菜单").title, "菜单")
        XCTAssertNil(ReleaseNotes.splitEmoji(from: "2 处修复").emoji)
        XCTAssertNil(ReleaseNotes.splitEmoji(from: "© 版权").emoji)
    }

    func testEmptyNotes() {
        XCTAssertTrue(ReleaseNotes(markdown: "").isEmpty)
        XCTAssertTrue(ReleaseNotes(markdown: "\n<!-- 空 -->\n\n").isEmpty)
    }
}

final class UpdateCheckTests: XCTestCase {
    private func response(_ status: Int) -> URLResponse {
        HTTPURLResponse(url: UpdateManager.latestReleaseAPIURL, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    private let published = Data("""
    {"tag_name":"v1.5.0","name":"OrbDock v1.5.0","body":"\\n## 新\\n- 一\\n","published_at":"2026-12-24T16:31:12Z",
     "html_url":"https://github.com/fancyecho/OrbDock/releases/tag/v1.5.0","assets":[
       {"name":"OrbDock-1.5.0.zip","browser_download_url":"https://example.com/a.zip","size":1},
       {"name":"OrbDock-1.5.0.dmg","browser_download_url":"https://example.com/a.dmg","size":42},
       {"name":"OrbDock-1.5.0.dmg.sha256","browser_download_url":"https://example.com/a.dmg.sha256","size":2}]}
    """.utf8)

    func testAReleaseIsReadWithItsDiskImageAndChecksum() throws {
        guard case .release(let release) = UpdateManager.interpret(data: published, response: response(200), error: nil) else {
            return XCTFail("a release was published")
        }
        XCTAssertEqual(release.version, "1.5.0")
        XCTAssertEqual(release.notes, "## 新\n- 一")
        XCTAssertEqual(release.assetName, "OrbDock-1.5.0.dmg")
        XCTAssertEqual(release.size, 42)
        XCTAssertEqual(release.checksumURL?.lastPathComponent, "a.dmg.sha256")
        XCTAssertTrue(release.isDiskImage)
        XCTAssertEqual(try XCTUnwrap(release.publishedAt).timeIntervalSince1970, 1_798_129_872, accuracy: 1)
    }

    func testEveryOtherAnswerSaysWhatHappened() {
        XCTAssertEqual(UpdateManager.interpret(data: nil, response: response(404), error: nil), .noneYet)
        XCTAssertEqual(UpdateManager.interpret(data: nil, response: response(403), error: nil), .failed("查询太频繁了，请过一会儿再试。"))
        XCTAssertEqual(UpdateManager.interpret(data: nil, response: response(502), error: nil), .failed("GitHub 暂时没有正常响应（502）。"))
        XCTAssertEqual(UpdateManager.interpret(data: Data("{}".utf8), response: response(200), error: nil), .failed("没有读懂 GitHub 返回的版本信息。"))
        guard case .failed = UpdateManager.interpret(data: nil, response: nil, error: URLError(.notConnectedToInternet)) else {
            return XCTFail("there is no network")
        }
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(AppVersion.isVersion("1.10.0", newerThan: "1.9.9"))
        XCTAssertTrue(AppVersion.isVersion("1.4.1.1", newerThan: "1.4.1"))
        XCTAssertFalse(AppVersion.isVersion("1.4", newerThan: "1.4.0"))
        XCTAssertFalse(AppVersion.isVersion("1.4.0", newerThan: "1.4.1"))
        XCTAssertEqual(AppVersion.normalized(" v1.5.0\n"), "1.5.0")
    }

    func testOnlyAnUpdateCanBeInstalled() {
        // What is already in use is never downloaded again, whatever asks for it.
        let release = AppRelease(
            version: "1.4.1", notes: "", publishedAt: nil, pageURL: UpdateManager.releasesPageURL,
            downloadURL: URL(string: "https://example.invalid/a.dmg"), assetName: nil, size: 0
        )
        let updater = UpdateManager(state: .upToDate(latest: release))
        updater.startDownloadAndInstall()
        XCTAssertEqual(updater.state, .upToDate(latest: release))
    }

    func testCancellingADownloadOffersTheUpdateAgain() {
        let release = AppRelease(
            version: "9.0.0", notes: "", publishedAt: nil, pageURL: UpdateManager.releasesPageURL,
            downloadURL: URL(string: "https://example.invalid/a.dmg"), assetName: nil, size: 0
        )
        let updater = UpdateManager(state: .downloading(release, progress: 0.4))
        updater.cancelDownload()
        XCTAssertEqual(updater.state, .available(release))
    }
}
