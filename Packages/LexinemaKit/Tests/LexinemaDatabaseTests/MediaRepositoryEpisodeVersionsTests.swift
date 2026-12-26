import XCTest
@testable import LexinemaDatabase
import LexinemaCore

final class MediaRepositoryEpisodeVersionsTests: XCTestCase {
    private var dir: URL!
    private var db: LexinemaDatabase!
    private var sourceId: Int!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_ep_versions_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(dir.appendingPathComponent("lexinema.sqlite").path)
        sourceId = SourcesRepository(db).insert(SourceRow(
            type: "local",
            name: "Local",
            baseUrl: ""
        ))
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: dir)
    }

    func testEpisodePrimaryVersionsOfReturnsEarliestVersionPerEpisodeAndConvertsToTechSpecs() {
        let repo = MediaRepository(db)
        let seriesId = repo.insertEntry(EntryRow(kind: "series", title: "Test Series"))
        let seasonId = repo.insertEntry(EntryRow(kind: "season", title: "Season 1", parentEntryId: seriesId, indexNumber: 1))
        let ep1Id = repo.insertEntry(EntryRow(kind: "episode", title: "Ep 1", parentEntryId: seasonId, indexNumber: 1))
        let ep2Id = repo.insertEntry(EntryRow(kind: "episode", title: "Ep 2", parentEntryId: seasonId, indexNumber: 2))

        // Insert two versions for ep1 to verify earliest version.id wins deterministically.
        repo.insertVersion(VersionRow(
            entryId: ep1Id,
            sourceId: sourceId,
            remoteKey: "https://user:pw@cdn.example.com/s01e01.mkv?token=secret&dl=1",
            container: "mkv",
            width: 3840,
            height: 2160,
            fileSize: 4_500_000_000
        ))
        repo.insertVersion(VersionRow(
            entryId: ep1Id,
            sourceId: sourceId,
            remoteKey: "/media/s01e01-1080p.mp4",
            container: "mp4",
            width: 1920,
            height: 1080,
            fileSize: 1_200_000_000
        ))
        repo.insertVersion(VersionRow(
            entryId: ep2Id,
            sourceId: sourceId,
            remoteKey: "/media/s01e02.mkv",
            container: "mkv",
            width: 1920,
            height: 1080,
            fileSize: 1_500_000_000
        ))

        let primaries = repo.episodePrimaryVersionsOf(seriesId)
        XCTAssertEqual(primaries.count, 2)

        let ep1 = primaries[ep1Id]
        XCTAssertEqual(ep1?.width, 3840)
        XCTAssertEqual(ep1?.height, 2160)
        XCTAssertEqual(ep1?.container, "mkv")
        XCTAssertEqual(ep1?.fileSize, 4_500_000_000)

        let ep1Specs = ep1?.toTechSpecs(sourceLabel: "本地库")
        XCTAssertEqual(ep1Specs?.filePath, "https://cdn.example.com/s01e01.mkv?dl=1")
        XCTAssertEqual(ep1Specs?.heroBadges, ["4K", "MKV", "4.2 GB"])
        XCTAssertEqual(ep1Specs?.compactEpisodeLine, "4K · 4.2 GB")
        XCTAssertEqual(ep1Specs?.sourceLabel, "本地库")

        let ep2 = primaries[ep2Id]
        XCTAssertEqual(ep2?.toTechSpecs().compactEpisodeLine, "1080p · 1.4 GB")
    }
}
