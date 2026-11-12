import Foundation
import Testing
@testable import Sunummodu

@Suite struct PresentationControllerTests {
    let temp: TemporaryDirectory
    let store: DeckStore
    let settings = InMemorySettings()
    let presentation: PresentationController

    /// Deste: resim "a", resim "b", bir saniyelik video "klip".
    init() async throws {
        temp = try TemporaryDirectory()
        store = DeckStore(draftURL: temp.file("Taslak.sunum"))
        let screens = ScreenManager()
        // Testte çıkış harici ekrana tam ekran açılmasın.
        screens.target = .window
        presentation = PresentationController(
            store: store, playback: PlaybackController(settings: settings), screens: screens, images: ImageStore(),
            settings: settings
        )

        let a = temp.file("a.png")
        let b = temp.file("b.png")
        let clip = temp.file("klip.mov")
        try TestMedia.writePNG(to: a)
        try TestMedia.writePNG(to: b)
        try await TestMedia.writeVideo(to: clip)
        await store.importFiles([a, b, clip])
        presentation.slidesDidChange()
    }

    private var titles: [String] { store.slides.map(\.title) }

    @Test func selectsFirstSlide() {
        #expect(titles == ["a", "b", "klip"])
        #expect(presentation.currentSlide?.title == "a")
        #expect(presentation.nextSlide?.title == "b")
        #expect(!presentation.canGoPrevious)
        #expect(presentation.canGoNext)
    }

    @Test func navigationStopsAtBothEnds() {
        presentation.previous()
        #expect(presentation.currentIndex == 0)

        presentation.next()
        presentation.next()
        #expect(presentation.currentIndex == 2)
        #expect(presentation.nextSlide == nil)
        #expect(!presentation.canGoNext)

        presentation.next()
        #expect(presentation.currentIndex == 2)

        presentation.goToFirst()
        #expect(presentation.currentIndex == 0)
        presentation.goToLast()
        #expect(presentation.currentIndex == 2)
    }

    @Test func deletingCurrentSlideMovesToNeighbor() throws {
        presentation.go(toIndex: 1)
        presentation.delete(try #require(presentation.currentID))
        #expect(titles == ["a", "klip"])
        #expect(presentation.currentSlide?.title == "klip")

        presentation.delete(try #require(presentation.currentID))
        #expect(presentation.currentSlide?.title == "a")

        presentation.delete(try #require(presentation.currentID))
        #expect(store.slides.isEmpty)
        #expect(presentation.currentSlide == nil)
        #expect(!presentation.playback.hasMedia)
    }

    @Test func deletingAnotherSlideKeepsCurrent() {
        presentation.go(toIndex: 1)
        presentation.delete(store.slides[0].id)
        #expect(presentation.currentSlide?.title == "b")
        #expect(presentation.currentIndex == 0)
    }

    @Test func videoIsLoadedPausedWhileNotPresenting() async {
        let playback = presentation.playback
        #expect(!playback.hasMedia)

        presentation.goToLast()
        #expect(playback.hasMedia)
        #expect(abs(playback.duration - 1) < 0.2)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!playback.isPlaying)
        #expect(playback.currentTime == 0)

        presentation.goToFirst()
        #expect(!playback.hasMedia)
    }

    @Test func videoAutoplaysWhenPresentingAndHoldsLastFrame() async {
        let playback = presentation.playback
        presentation.start()
        #expect(presentation.isPresenting)
        #expect(presentation.startedAt != nil)
        #expect(!playback.isPlaying)

        presentation.goToLast()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.2 })

        // Bitince durur ve son karede kalır.
        #expect(await waitUntil { !playback.isPlaying })
        #expect(playback.currentTime > playback.duration - 0.2)

        // Sondayken Başlat baştan oynatır.
        playback.togglePlayPause()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime < 0.6 })

        playback.togglePlayPause()
        #expect(await waitUntil { !playback.isPlaying })

        presentation.stop()
        #expect(!presentation.isPresenting)
        #expect(presentation.startedAt == nil)
    }

    @Test func blackoutOnlyWhilePresentingAndClearsOnNavigation() {
        presentation.toggleBlackout()
        #expect(!presentation.isBlackedOut)

        presentation.start()
        presentation.toggleBlackout()
        #expect(presentation.isBlackedOut)
        presentation.next()
        #expect(!presentation.isBlackedOut)
        presentation.stop()
    }

    @Test func volumeStepsClampPersistAndUnmute() {
        let playback = presentation.playback
        #expect(playback.volume == 1)

        playback.adjustVolume(by: PlaybackController.volumeStep)
        #expect(playback.volume == 1)

        playback.adjustVolume(by: -PlaybackController.volumeStep)
        playback.adjustVolume(by: -PlaybackController.volumeStep)
        #expect(abs(playback.volume - 0.8) < 0.001)
        #expect(abs(playback.player.volume - 0.8) < 0.001)
        #expect(abs(PlaybackController(settings: settings).volume - 0.8) < 0.001)

        playback.toggleMute()
        #expect(playback.isMuted)
        #expect(playback.player.isMuted)
        playback.adjustVolume(by: PlaybackController.volumeStep)
        #expect(!playback.isMuted)

        playback.setVolume(-3)
        #expect(playback.volume == 0)
    }

    @Test func switchingDeckSelectsItsFirstSlideAndEndsPresentation() async throws {
        let other = temp.file("Diğer.sunum")
        let otherStore = DeckStore(draftURL: other)
        let image = temp.file("z.png")
        try TestMedia.writePNG(to: image)
        await otherStore.importFiles([image])
        otherStore.flush()

        presentation.goToLast()
        presentation.start()
        try store.open(other)
        presentation.deckDidChange()

        #expect(!presentation.isPresenting)
        #expect(presentation.currentSlide?.title == "z")
        #expect(!presentation.playback.hasMedia)
    }

    @Test func multiSelectionDoesNotChangeShownSlide() {
        let ids = store.slides.map(\.id)
        presentation.select([ids[1]])
        #expect(presentation.currentID == ids[1])
        #expect(presentation.selection == [ids[1]])

        presentation.select([ids[0], ids[1], ids[2]])
        #expect(presentation.currentID == ids[1])
        #expect(presentation.selection.count == 3)

        presentation.select([])
        #expect(presentation.selection.count == 3)

        presentation.next()
        #expect(presentation.currentID == ids[2])
        #expect(presentation.selection == [ids[2]])
    }

    @Test func deletingSelectionIncludingShownSlideMovesToNextSurvivor() {
        let ids = store.slides.map(\.id)
        presentation.select([ids[0]])
        presentation.select([ids[0], ids[1]])

        presentation.delete(presentation.selection)

        #expect(titles == ["klip"])
        #expect(presentation.currentID == ids[2])
        #expect(presentation.selection == [ids[2]])
        #expect(presentation.playback.hasMedia)
    }

    @Test func undoAndRedoKeepAValidShownSlide() {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
        presentation.goToLast()
        let clip = presentation.currentID

        presentation.delete(presentation.selection)
        #expect(presentation.currentSlide?.title == "b")

        undoManager.undo()
        presentation.slidesDidChange()
        #expect(titles == ["a", "b", "klip"])
        #expect(presentation.currentSlide?.title == "b")

        presentation.go(to: clip)
        undoManager.redo()
        presentation.slidesDidChange()
        #expect(titles == ["a", "b"])
        #expect(presentation.currentSlide?.title == "b")
        #expect(presentation.selection == [store.slides[1].id])
    }

    @Test func audioSlidePlaysLikeVideo() async throws {
        let music = temp.file("müzik.wav")
        try TestMedia.writeAudio(to: music, seconds: 1)
        await store.importFiles([music])
        let playback = presentation.playback

        presentation.goToLast()
        #expect(presentation.currentSlide?.kind == .audio)
        #expect(playback.hasMedia)
        #expect(abs(playback.duration - 1) < 0.1)

        presentation.start()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.2 })
        #expect(await waitUntil { !playback.isPlaying })
        presentation.stop()
    }

    @Test func transitionDefaultsToHalfSecondAndIsRemembered() {
        #expect(presentation.transitionDuration == 0.5)
        #expect(presentation.activeTransitionDuration == 0)

        presentation.transitionDuration = 1
        presentation.start()
        #expect(presentation.activeTransitionDuration == 1)
        presentation.stop()

        let reloaded = PresentationController(
            store: store, playback: PlaybackController(settings: settings), screens: ScreenManager(),
            images: ImageStore(), settings: settings
        )
        #expect(reloaded.transitionDuration == 1)
    }

    @Test func outgoingVideoKeepsItsPlayerAndFadesOutDuringTransition() async {
        let playback = presentation.playback
        presentation.transitionDuration = 0.4
        presentation.start()
        presentation.goToLast()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.1 })
        let videoPlayer = playback.player
        let generation = presentation.transitionGeneration

        presentation.goToFirst()

        // Yeni slayt öbür oynatıcıda; giden video geçiş boyunca kendi oynatıcısında oynamayı sürdürür.
        #expect(presentation.transitionGeneration == generation + 1)
        #expect(playback.player !== videoPlayer)
        #expect(!playback.hasMedia)
        #expect(!playback.isPlaying)
        #expect(videoPlayer.currentItem != nil)
        #expect(videoPlayer.timeControlStatus != .paused)

        #expect(await waitUntil { videoPlayer.timeControlStatus == .paused })
        #expect(videoPlayer.volume == playback.volume)
        presentation.stop()
    }

    @Test func returningToVideoMidFadeDoesNotPauseIt() async throws {
        let playback = presentation.playback
        presentation.transitionDuration = 0.4
        presentation.start()
        presentation.goToLast()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.1 })

        presentation.go(toIndex: 1)
        presentation.goToLast()

        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.1 })
        // İlk geçişin kısılma süresi dolduktan sonra da oynuyor ve sesi tam olmalı.
        try await Task.sleep(for: .milliseconds(500))
        #expect(playback.isPlaying)
        #expect(playback.player.volume == playback.volume)
        presentation.stop()
    }

    @Test func withoutTransitionOutgoingVideoStopsImmediately() async {
        let playback = presentation.playback
        presentation.transitionDuration = 0
        presentation.start()
        presentation.goToLast()
        #expect(await waitUntil { playback.isPlaying })
        let videoPlayer = playback.player

        presentation.goToFirst()

        #expect(await waitUntil { videoPlayer.timeControlStatus == .paused })
        presentation.stop()
    }

    // MARK: Arka plan müziği

    /// "a" ve "b" resimlerine aynı müziği atar.
    private func addSharedMusic(seconds: Double = 4) async throws {
        let music = temp.file("fon.wav")
        try TestMedia.writeAudio(to: music, seconds: seconds)
        try await store.setBackgroundAudio(from: music, for: [store.slides[0].id, store.slides[1].id])
        presentation.backgroundAudioDidChange()
    }

    @Test func backgroundMusicDoesNotPlayWhileEditing() async throws {
        try await addSharedMusic()
        let playback = presentation.playback

        #expect(playback.isMusicActive)
        #expect(playback.hasMedia)
        #expect(await waitUntil { playback.duration > 3.5 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!playback.isPlaying)
    }

    @Test func backgroundMusicContinuesAcrossSlidesThatShareItAndResumesAfterVideo() async throws {
        try await addSharedMusic()
        let playback = presentation.playback
        presentation.transitionDuration = 0
        presentation.start()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.3 })
        let onFirst = playback.currentTime

        presentation.next()
        // Aynı müzik: kesilmeden, baştan başlamadan sürer.
        #expect(playback.isMusicActive)
        #expect(playback.isPlaying)
        #expect(playback.currentTime >= onFirst)
        #expect(await waitUntil { playback.currentTime > onFirst + 0.3 })
        let leftAt = playback.currentTime

        presentation.next()
        // Video: müzik susar, kontroller videoyu yönetir.
        #expect(presentation.currentSlide?.kind == .video)
        #expect(!playback.isMusicActive)
        #expect(playback.hasMedia)
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.2 && playback.currentTime < leftAt })

        presentation.previous()
        // Müziğe dönüş: kaldığı yerden.
        #expect(playback.isMusicActive)
        #expect(await waitUntil { playback.isPlaying })
        #expect(playback.currentTime >= leftAt - 0.1)
        presentation.stop()
        #expect(await waitUntil { !playback.isPlaying })
    }

    @Test func musicAssignedToAVideoKeepsPlayingUnderItAndPausesWithIt() async throws {
        let music = temp.file("fon.wav")
        try TestMedia.writeAudio(to: music, seconds: 6)
        try await store.setBackgroundAudio(from: music, for: Set(store.slides.map(\.id)))
        let playback = presentation.playback
        let musicPlayers = playback.musicPlayers
        presentation.transitionDuration = 0
        presentation.go(toIndex: 1)
        presentation.start()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.3 })
        let playing = try #require(musicPlayers.first { $0.timeControlStatus != .paused })
        let musicBeforeVideo = playing.currentTime().seconds

        presentation.next()
        // Video: kontroller videoyu yönetir, müzik aynı oynatıcıda kesilmeden sürer.
        #expect(presentation.currentSlide?.kind == .video)
        #expect(!playback.isMusicActive)
        #expect(playback.duration < 2)
        #expect(playing.timeControlStatus != .paused)
        #expect(playing.currentTime().seconds >= musicBeforeVideo)
        #expect(musicPlayers.filter { $0.timeControlStatus != .paused }.count == 1)
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.2 })

        // Durdur ikisini birden susturur, Başlat ikisini birden sürdürür.
        playback.togglePlayPause()
        #expect(await waitUntil { !playback.isPlaying })
        #expect(musicPlayers.allSatisfy { $0.timeControlStatus == .paused })
        playback.togglePlayPause()
        #expect(await waitUntil { playing.timeControlStatus != .paused && playback.player.timeControlStatus != .paused })

        // Video bitince son karede durur ama müzik sürer ve "çalıyor" sayılır.
        #expect(await waitUntil { playback.player.timeControlStatus == .paused })
        #expect(playing.timeControlStatus != .paused)
        #expect(playback.isPlaying)
        playback.togglePlayPause()
        #expect(await waitUntil { playing.timeControlStatus == .paused && !playback.isPlaying })
        presentation.stop()
    }

    @Test func mutedVideoIsSilentButItsMusicIsNot() async throws {
        let music = temp.file("fon.wav")
        try TestMedia.writeAudio(to: music, seconds: 6)
        let video = try #require(store.slides.last?.id)
        try await store.setBackgroundAudio(from: music, for: [video])
        store.setVideoMuted(true, for: [video])
        let playback = presentation.playback
        presentation.transitionDuration = 0
        presentation.start()
        presentation.goToLast()

        #expect(playback.player.isMuted)
        #expect(await waitUntil { playback.musicPlayers.contains { $0.timeControlStatus != .paused && !$0.isMuted } })

        // Gösterilirken açılınca hemen duyulur; genel sessiz düğmesi ayrıca çalışır.
        store.setVideoMuted(false, for: [video])
        presentation.videoMuteDidChange()
        #expect(!playback.player.isMuted)
        playback.toggleMute()
        #expect(playback.player.isMuted)
        playback.toggleMute()
        #expect(!playback.player.isMuted)

        // Sessiz video, sesli resme geçince oynatıcıyı sessiz bırakmaz.
        store.setVideoMuted(true, for: [video])
        presentation.videoMuteDidChange()
        #expect(playback.player.isMuted)
        presentation.goToFirst()
        #expect(!playback.player.isMuted)
        presentation.goToLast()
        #expect(playback.player.isMuted)
        presentation.stop()
    }

    @Test func musicPausedByHandStaysPausedOnNextSlideWithSameMusic() async throws {
        try await addSharedMusic()
        let playback = presentation.playback
        presentation.transitionDuration = 0
        presentation.start()
        #expect(await waitUntil { playback.isPlaying })

        playback.togglePlayPause()
        #expect(await waitUntil { !playback.isPlaying })
        presentation.next()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!playback.isPlaying)

        playback.togglePlayPause()
        #expect(await waitUntil { playback.isPlaying })
        presentation.stop()
    }

    @Test func shortBackgroundMusicLoops() async throws {
        try await addSharedMusic(seconds: 1)
        let playback = presentation.playback
        presentation.start()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.5 })

        // Bitince başa sarar: zaman geriye düşer ve çalmaya devam eder.
        #expect(await waitUntil { playback.currentTime < 0.4 })
        #expect(playback.isPlaying)
        presentation.stop()
    }

    @Test func differentMusicCrossfadesAndTheFirstResumesWhereItLeft() async throws {
        let first = temp.file("fon1.wav")
        let second = temp.file("fon2.wav")
        try TestMedia.writeAudio(to: first, seconds: 6)
        try TestMedia.writeAudio(to: second, seconds: 6)
        try await store.setBackgroundAudio(from: first, for: [store.slides[0].id])
        try await store.setBackgroundAudio(from: second, for: [store.slides[1].id])
        let playback = presentation.playback
        playback.musicCrossfade = 0.6
        presentation.transitionDuration = 0
        presentation.start()

        // İlk müzik sessizden açılır.
        #expect(await waitUntil { playback.isPlaying })
        let outgoing = try #require(playback.musicPlayers.first { $0.timeControlStatus != .paused })
        #expect(outgoing.volume < playback.volume)
        #expect(await waitUntil { outgoing.volume == playback.volume && playback.currentTime > 0.8 })

        presentation.next()
        // Yeni müzik baştan ve kısık başlar; eskisi bir süre daha kısılarak çalar, sonra durur.
        let incoming = try #require(playback.musicPlayers.first { $0 !== outgoing })
        #expect(playback.currentTime < 0.3)
        #expect(incoming.volume < playback.volume)
        #expect(outgoing.timeControlStatus != .paused)
        #expect(await waitUntil { outgoing.timeControlStatus == .paused })
        #expect(await waitUntil { incoming.volume == playback.volume })
        let leftAt = outgoing.currentTime().seconds

        presentation.previous()
        // İlk müziğe dönüş: kaldığı yerden.
        #expect(await waitUntil { playback.isPlaying })
        #expect(playback.currentTime >= leftAt - 0.1)
        presentation.stop()
        #expect(await waitUntil { playback.musicPlayers.allSatisfy { $0.timeControlStatus == .paused } })
    }

    @Test func musicTakenOutOfItsPlayerResumesWhereItLeft() async throws {
        let urls = try ["fon1.wav", "fon2.wav", "fon3.wav"].map { name in
            let url = temp.file(name)
            try TestMedia.writeAudio(to: url, seconds: 6)
            return url
        }
        let playback = presentation.playback
        playback.musicCrossfade = 0
        playback.setMusic(urls[0], autoplay: true)
        #expect(await waitUntil { playback.currentTime > 0.8 })

        // Üç müzik iki oynatıcıya sığmaz: ilk müzik oynatıcısından çıkarılır.
        playback.setMusic(urls[1], autoplay: true)
        let leftAt = try #require(playback.musicPlayers.first { $0.timeControlStatus == .paused }).currentTime().seconds
        playback.setMusic(urls[2], autoplay: true)
        playback.setMusic(urls[0], autoplay: true)

        #expect(await waitUntil { playback.isPlaying })
        #expect(playback.currentTime >= leftAt - 0.1)
        #expect(playback.currentTime < leftAt + 1)
        playback.stopAll()
    }

    @Test func assigningAndRemovingMusicOnShownSlideTakesEffectImmediately() async throws {
        let playback = presentation.playback
        presentation.start()
        #expect(!playback.hasMedia)

        try await addSharedMusic()
        #expect(playback.isMusicActive)
        #expect(await waitUntil { playback.isPlaying })

        store.removeBackgroundAudio(for: [store.slides[0].id])
        presentation.backgroundAudioDidChange()
        #expect(!playback.isMusicActive)
        #expect(!playback.hasMedia)
        #expect(await waitUntil { !playback.isPlaying })
        presentation.stop()
    }

    // MARK: Tekrar ve otomatik ilerleme

    @Test func loopWrapsAroundOnlyWhilePresenting() {
        store.setLoops(true)
        presentation.transitionDuration = 0
        presentation.goToLast()

        // Düzenlerken liste başa sarmaz.
        presentation.next()
        #expect(presentation.currentIndex == 2)
        #expect(presentation.nextSlide == nil)
        #expect(!presentation.canGoNext)

        presentation.start()
        #expect(presentation.nextSlide?.title == "a")
        #expect(presentation.canGoNext)
        presentation.next()
        #expect(presentation.currentIndex == 0)
        #expect(presentation.canGoPrevious)
        presentation.previous()
        #expect(presentation.currentIndex == 2)
        presentation.stop()
    }

    @Test func withoutLoopPresentationStaysOnLastSlide() {
        presentation.transitionDuration = 0
        presentation.start()
        presentation.goToLast()
        presentation.next()
        #expect(presentation.currentIndex == 2)
        presentation.goToFirst()
        presentation.previous()
        #expect(presentation.currentIndex == 0)
        presentation.stop()
    }

    @Test func autoAdvanceWalksThroughTheDeckAndStopsAtTheEndWithoutLoop() async throws {
        store.setAutoAdvance(seconds: 0.3)
        presentation.transitionDuration = 0
        presentation.start()

        // Resimler süreyle, video bitince ilerler.
        #expect(await waitUntil { presentation.currentIndex == 1 })
        #expect(await waitUntil { presentation.currentIndex == 2 })
        let playback = presentation.playback
        #expect(await waitUntil { playback.currentTime > 0.8 && !playback.isPlaying })
        try await Task.sleep(for: .milliseconds(600))
        #expect(presentation.currentIndex == 2)
        presentation.stop()
    }

    @Test func autoAdvanceWithLoopStartsOverAfterTheLastSlide() async {
        store.setLoops(true)
        store.setAutoAdvance(seconds: 0.3)
        presentation.transitionDuration = 0
        presentation.goToLast()
        presentation.start()

        // Son slayttaki video bitince baştan başlar ve ilerlemeyi sürdürür.
        #expect(await waitUntil { presentation.currentIndex == 0 })
        #expect(await waitUntil { presentation.currentIndex == 1 })
        presentation.stop()
    }

    @Test func autoAdvanceOnlyRunsWhilePresenting() async throws {
        store.setAutoAdvance(seconds: 0.2)
        presentation.showSettingsDidChange()
        try await Task.sleep(for: .milliseconds(500))
        #expect(presentation.currentIndex == 0)

        presentation.start()
        presentation.stop()
        try await Task.sleep(for: .milliseconds(500))
        #expect(presentation.currentIndex == 0)
    }

    @Test func turningAutoAdvanceOnDuringPresentationTakesEffect() async {
        presentation.transitionDuration = 0
        presentation.start()
        store.setAutoAdvance(seconds: 0.2)
        presentation.showSettingsDidChange()
        #expect(await waitUntil { presentation.currentIndex == 1 })

        store.setAutoAdvance(seconds: 0)
        presentation.showSettingsDidChange()
        try? await Task.sleep(for: .milliseconds(500))
        #expect(presentation.currentIndex == 1)
        presentation.stop()
    }

    @Test func blackoutHoldsAutoAdvance() async throws {
        store.setAutoAdvance(seconds: 0.3)
        presentation.transitionDuration = 0
        presentation.start()
        presentation.toggleBlackout()
        try await Task.sleep(for: .milliseconds(700))
        #expect(presentation.currentIndex == 0)

        presentation.toggleBlackout()
        #expect(await waitUntil { presentation.currentIndex == 1 })
        presentation.stop()
    }

    @Test func singleVideoDeckReplaysWhenLoopingAutomatically() async {
        presentation.delete([store.slides[0].id, store.slides[1].id])
        #expect(titles == ["klip"])
        store.setLoops(true)
        store.setAutoAdvance(seconds: 0.3)
        presentation.transitionDuration = 0
        let playback = presentation.playback
        presentation.start()
        #expect(await waitUntil { playback.isPlaying && playback.currentTime > 0.6 })

        // Bitince aynı video baştan oynar.
        #expect(await waitUntil { playback.isPlaying && playback.currentTime < 0.4 })
        #expect(presentation.currentSlide?.title == "klip")
        presentation.stop()
    }
}
