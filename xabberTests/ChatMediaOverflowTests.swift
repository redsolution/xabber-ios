import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatMediaOverflowTests: XCTestCase {
    func testSixthItemStartsOnVideoAndSwipesInMessageOrder() throws {
        let viewer = makeViewer()
        let pager = try XCTUnwrap(viewer.viewControllers.first as? UIPageViewController)
        let sixth = try XCTUnwrap(pager.viewControllers?.first)
        let previous = try XCTUnwrap(pager.dataSource?.pageViewController(pager, viewControllerBefore: sixth))
        let next = try XCTUnwrap(pager.dataSource?.pageViewController(pager, viewControllerAfter: sixth))

        XCTAssertEqual(pager.title, countTitle(6))
        let video = try grid(InlineVideosGridView.self, in: sixth)
        XCTAssertEqual(video.views.first?.primary, "video-6")
        XCTAssertTrue(try XCTUnwrap(video.views.first).hasSensitiveOverlay)
        XCTAssertEqual(try grid(InlineImagesGridView.self, in: previous).views.first?.primary, "image-5")
        let photo = try grid(InlineImagesGridView.self, in: next)
        XCTAssertEqual(photo.views.first?.primary, "image-7")
        XCTAssertEqual(photo.views.first?.representedRequest.containerPrimary, "forward")
        XCTAssertFalse(photo.allowsAutomaticPhotos)
        XCTAssertNil(pager.dataSource?.pageViewController(pager, viewControllerAfter: next))
    }

    func testCounterAdvancesOnlyForCompletedSwipes() throws {
        let viewer = makeViewer()
        let pager = try XCTUnwrap(viewer.viewControllers.first as? UIPageViewController)
        let sixth = try XCTUnwrap(pager.viewControllers?.first)
        let next = try XCTUnwrap(pager.dataSource?.pageViewController(pager, viewControllerAfter: sixth))

        pager.setViewControllers([next], direction: .forward, animated: false, completion: nil)
        viewer.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [sixth], transitionCompleted: false)
        XCTAssertEqual(pager.title, countTitle(6))
        viewer.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [sixth], transitionCompleted: true)
        XCTAssertEqual(pager.title, countTitle(7))
    }

    func testVideoFitsPortraitAndLandscapeWithoutCroppingOrDuplicateTiles() throws {
        let viewer = makeViewer()
        let pager = try XCTUnwrap(viewer.viewControllers.first as? UIPageViewController)
        let page = try XCTUnwrap(pager.viewControllers?.first)
        for size in [CGSize(width: 320, height: 640), CGSize(width: 640, height: 320)] {
            let video = try grid(InlineVideosGridView.self, in: page, size: size)
            XCTAssertEqual(video.views.count, 1)
            XCTAssertEqual(video.bounds.width / video.bounds.height, 16 / 9, accuracy: 0.01)
            XCTAssertEqual(video.views.first?.frame, video.bounds)
            XCTAssertTrue(page.view.bounds.contains(video.frame))
        }
    }

    private func makeViewer() -> ChatMediaOverflowViewController {
        let items: [ChatMediaGridItem] = (1...7).map { number in
            let size = CGSize(width: 1920, height: 1080)
            if number == 6 {
                return .video(VideoAttachment(primary: "video-6", url: nil, size: size,
                                              duration: 12, downloaded: false, isSensitive: true))
            }
            return .image(ImageAttachment(primary: "image-\(number)", size: size))
        }
        return ChatMediaOverflowViewController(items: items, initialIndex: 5, messagePrimary: "forward",
                                               owner: "owner@example.test", allowsAutomaticPhotos: false, delegate: nil)
    }

    private func grid<T: UIView>(_ type: T.Type, in page: UIViewController,
                                 size: CGSize = CGSize(width: 320, height: 640)) throws -> T {
        page.view.frame = CGRect(origin: .zero, size: size)
        page.view.setNeedsLayout()
        page.view.layoutIfNeeded()
        return try XCTUnwrap(page.view.subviews.compactMap { $0 as? T }.first)
    }

    private func countTitle(_ current: Int) -> String {
        L10n.format("photo_gallery__page_count_format", fallback: "%1$lld of %2$lld", arguments: [current, 7])
    }
}
