import AVFoundation
import Observation

/// Video ve ses oynatımını yönetir. Çıkış penceresi ve sunucu önizlemesi aynı oynatıcıyı gösterir.
///
/// Slayt medyası için iki oynatıcı sırayla kullanılır: slayt değişince yeni slayt öbür oynatıcıya yüklenir,
/// eskisi kendi oynatıcısında kalır. Böylece yumuşak geçiş sürerken giden videonun görüntüsü kaybolmaz.
///
/// Resim ve video slaytlarının arka plan müziği ayrı oynatıcılarda çalar ve aynı müziği paylaşan slaytlar
/// arasında kesilmeden sürer. Başka bir müziğe geçilince eskisi kısılırken yenisi açılır (iki müzik oynatıcısı
/// sırayla kullanılır); bırakılan müziğe dönülünce kaldığı yerden sürer. Müzikli bir resim gösterilirken
/// başlat / durdur ve ilerleme çubuğu müziği yönetir; müzikli bir videoda ilerleme çubuğu videoyu sarar,
/// başlat / durdur ikisini birlikte yönetir.
@Observable
final class PlaybackController {
    static let volumeStep: Float = 0.1
    private static let volumeKey = "volume"

    @ObservationIgnored private let players = [AVPlayer(), AVPlayer()]
    private var activeIndex = 0
    /// Gösterilen slaytın (video ya da ses) oynatıcısı.
    var player: AVPlayer { players[activeIndex] }

    /// Gösterilen resim slaytı arka plan müziği kullanıyor; oynatma kontrolleri müziği yönetir.
    private(set) var isMusicActive = false
    /// Gösterilen slaytın (resim ya da video) arka plan müziği var.
    private var hasMusic = false
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var volume: Float
    private(set) var isMuted = false
    private var slideHasMedia = false
    /// Gösterilen videonun kendi sesi kapalı (genel sessiz düğmesinden bağımsız).
    @ObservationIgnored private var slideMuted = false
    private var slideDuration: Double = 0
    private var musicDurations: [Double] = [0, 0]

    /// Oynatılabilecek bir şey var mı: slaytın kendi medyası ya da arka plan müziği.
    var hasMedia: Bool { isMusicActive || slideHasMedia }
    var duration: Double { isMusicActive ? musicDurations[activeMusicIndex] : slideDuration }

    /// Sunum sırasında müzik değişirken eskisinin kısılıp yenisinin açılma süresi; videodan müziğe
    /// dönerken de müzik bu sürede açılır (saniye).
    @ObservationIgnored var musicCrossfade: Double = 2

    /// Slaytın kendi medyası (video ya da ses) sonuna kadar oynadığında çağrılır.
    @ObservationIgnored var onMediaEnded: (() -> Void)?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var slideEndObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObservers: [Any] = []
    @ObservationIgnored private var statusObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var resumeAfterScrub = false
    /// Sesi kısılarak kapanmakta olan (giden) oynatıcı.
    @ObservationIgnored private var fadingPlayer: AVPlayer?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?

    /// Testler müzik geçişini gözleyebilsin diye modül içinde görünür.
    @ObservationIgnored let musicPlayers = [AVPlayer(), AVPlayer()]
    private var activeMusicIndex = 0
    /// Çalan (ya da gösterilen slaytın) arka plan müziğinin oynatıcısı.
    private var musicPlayer: AVPlayer { musicPlayers[activeMusicIndex] }
    @ObservationIgnored private var musicURLs: [URL?] = [nil, nil]
    @ObservationIgnored private var musicFadeTasks: [Task<Void, Never>?] = [nil, nil]
    @ObservationIgnored private var musicEndObservers: [NSObjectProtocol?] = [nil, nil]
    /// Oynatıcısından çıkarılan müziklerin kaldığı yer; o müziğe dönülünce oradan sürer.
    @ObservationIgnored private var musicPositions: [URL: CMTime] = [:]
    /// Kullanıcı müziği elle durdurduysa aynı müzikli sonraki slayta geçince kendiliğinden başlamaz.
    @ObservationIgnored private var musicPausedByUser = false

    init(settings: SettingsStore = UserDefaults.standard) {
        self.settings = settings
        volume = Float(settings.number(forKey: Self.volumeKey) ?? 1)

        for (index, player) in players.enumerated() {
            player.volume = volume
            // Video bitince son karede kalır.
            player.actionAtItemEnd = .pause
            player.allowsExternalPlayback = false
            observe(player) { [weak self] seconds in
                guard let self, index == self.activeIndex, !self.isMusicActive else { return }
                self.playerTimeChanged(seconds)
            }
        }

        for (index, music) in musicPlayers.enumerated() {
            music.volume = volume
            // Müzik bitince başa sarılır (bkz. `loadMusic`); oynatıcı kendiliğinden durmasın.
            music.actionAtItemEnd = .none
            music.allowsExternalPlayback = false
            observe(music) { [weak self] seconds in
                guard let self, self.isMusicActive, index == self.activeMusicIndex else { return }
                self.playerTimeChanged(seconds)
            }
        }
    }

    /// Yeni slaytı yükler. `url` slaytın kendi medyasıdır (video ya da ses); nil ise resim slaytıdır.
    /// Varsa `music` arka planda çalar (videonun kendi sesiyle birlikte; `muted` ise videonun sesi kapalıdır). `fadeOut` sıfırdan büyükse giden slaytın medyası (ve artık
    /// kullanılmayan müzik) bu süre boyunca sesi kısılarak kapanır.
    func load(
        _ url: URL?, duration knownDuration: Double? = nil, music: URL? = nil, muted: Bool = false,
        autoplay: Bool = false, fadeOut: Double = 0
    ) {
        finishFade()
        retire(player, over: fadeOut)
        activeIndex = 1 - activeIndex

        let incoming = player
        incoming.pause()
        incoming.volume = volume
        slideMuted = url != nil && muted
        incoming.isMuted = isMuted || slideMuted
        isScrubbing = false
        if let url {
            let item = AVPlayerItem(url: url)
            incoming.replaceCurrentItem(with: item)
            observeEnd(of: item)
            slideHasMedia = true
            slideDuration = knownDuration ?? 0
            Task { [weak self] in
                guard let seconds = try? await item.asset.load(.duration).seconds, seconds.isFinite else { return }
                guard let self, self.player.currentItem === item else { return }
                self.slideDuration = seconds
            }
            if autoplay {
                incoming.play()
            }
        } else {
            incoming.replaceCurrentItem(with: nil)
            observeEnd(of: nil)
            slideHasMedia = false
            slideDuration = 0
        }
        setMusic(music, autoplay: autoplay, fadeOut: fadeOut)
    }

    /// Gösterilen slaytın arka plan müziğini değiştirir. Aynı müzikse çalmayı kesmeden sürdürür; başka bir
    /// müzikse (sunum sırasında) `musicCrossfade` süresince eskisini kısıp yenisini açar. nil ise müziği
    /// (`fadeOut` süresince kısarak) duraklatır. Bırakılan müziğe dönülünce kaldığı yerden devam eder.
    func setMusic(_ url: URL?, autoplay: Bool, fadeOut: Double = 0) {
        if let url {
            let fade = autoplay ? musicCrossfade : 0
            if url != musicURLs[activeMusicIndex] {
                fadeOutMusic(activeMusicIndex, over: fade)
                activeMusicIndex = 1 - activeMusicIndex
                if url != musicURLs[activeMusicIndex] {
                    loadMusic(url, into: activeMusicIndex)
                }
                musicPausedByUser = false
            }
            hasMusic = true
            isMusicActive = !slideHasMedia
            musicPlayer.isMuted = isMuted
            if autoplay, !musicPausedByUser {
                fadeInMusic(activeMusicIndex, over: fade)
                musicPlayer.play()
            } else {
                cancelMusicFade(activeMusicIndex)
            }
        } else {
            fadeOutMusic(activeMusicIndex, over: fadeOut)
            hasMusic = false
            isMusicActive = false
            musicPausedByUser = false
        }
        isScrubbing = false
        let seconds = controlled.currentTime().seconds
        currentTime = seconds.isFinite ? seconds : 0
        syncPlayingState()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard hasMedia else { return }
        if isMusicActive {
            musicPausedByUser = false
            cancelMusicFade(activeMusicIndex)
            musicPlayer.play()
            return
        }
        if slideDuration > 0, currentTime >= slideDuration - 0.05 {
            // Sondayken Başlat'a basılırsa baştan oynatılır.
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = 0
        }
        player.play()
        if hasMusic {
            // Videonun arkasındaki müzik de sürer.
            musicPausedByUser = false
            cancelMusicFade(activeMusicIndex)
            musicPlayer.play()
        }
    }

    /// Gösterileni (slayt medyası ya da arka plan müziği) duraklatır; kapanmakta olan önceki slayt varsa
    /// onu da hemen susturur.
    func pause() {
        finishFade()
        // Kısılmakta olan önceki müzik de hemen susar.
        let outgoingMusic = 1 - activeMusicIndex
        if musicFadeTasks[outgoingMusic] != nil {
            cancelMusicFade(outgoingMusic)
            musicPlayers[outgoingMusic].pause()
        }
        if hasMusic {
            musicPausedByUser = true
            cancelMusicFade(activeMusicIndex)
            musicPlayer.pause()
        }
        controlled.pause()
    }

    /// Sunum bitince: çalan her şeyi durdurur.
    func stopAll() {
        finishFade()
        player.pause()
        for index in musicPlayers.indices {
            cancelMusicFade(index)
            musicPlayers[index].pause()
        }
        musicPausedByUser = false
    }

    // MARK: İlerleme çubuğu

    func beginScrubbing() {
        guard hasMedia, !isScrubbing else { return }
        isScrubbing = true
        resumeAfterScrub = isPlaying
        controlled.pause()
    }

    func scrub(to seconds: Double) {
        guard hasMedia else { return }
        currentTime = min(max(seconds, 0), duration)
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        controlled.seek(to: cmTime(currentTime), toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        controlled.seek(to: cmTime(currentTime), toleranceBefore: .zero, toleranceAfter: .zero)
        if resumeAfterScrub {
            controlled.play()
        }
    }

    // MARK: Ses

    func setVolume(_ value: Float) {
        volume = min(max(value, 0), 1)
        player.volume = volume
        for index in musicPlayers.indices where musicFadeTasks[index] == nil {
            musicPlayers[index].volume = volume
        }
        settings.setNumber(Double(volume), forKey: Self.volumeKey)
        if volume > 0, isMuted {
            toggleMute()
        }
    }

    func adjustVolume(by delta: Float) {
        setVolume(((volume + delta) * 10).rounded() / 10)
    }

    /// Gösterilen videonun kendi sesini kapatır ya da açar; arka plan müziği etkilenmez.
    func setSlideMuted(_ muted: Bool) {
        slideMuted = slideHasMedia && muted
        player.isMuted = isMuted || slideMuted
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted || slideMuted
        musicPlayers.forEach { $0.isMuted = isMuted }
    }

    // MARK: Giden slayt

    /// Giden oynatıcıyı hemen ya da `seconds` içinde sesini kısarak duraklatır. Öğesi, geçiş boyunca
    /// son karesi görünsün diye oynatıcıda kalır; oynatıcı yeniden kullanılınca değişir.
    private func retire(_ outgoing: AVPlayer, over seconds: Double) {
        guard seconds > 0, outgoing.timeControlStatus != .paused else {
            outgoing.pause()
            return
        }
        fadingPlayer = outgoing
        fadeTask = Task { [weak self] in
            guard await Self.rampDown(outgoing, over: seconds) else { return }
            self?.finishFade()
        }
    }

    private func observeEnd(of item: AVPlayerItem?) {
        slideEndObservers.forEach(NotificationCenter.default.removeObserver)
        slideEndObservers = []
        guard let item else { return }
        // Oynatılamayan dosya da "bitti" sayılır; otomatik ilerleyen sunum orada takılmasın.
        let names = [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification]
        slideEndObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.onMediaEnded?()
                }
            }
        }
    }

    private func finishFade() {
        fadeTask?.cancel()
        fadeTask = nil
        fadingPlayer?.pause()
        fadingPlayer?.volume = volume
        fadingPlayer = nil
    }

    // MARK: Arka plan müziği

    /// Müziği oynatıcıya yükler. Oynatıcıdaki önceki müziğin yeri saklanır; bu müzik daha önce çalındıysa
    /// kaldığı yerden başlar.
    private func loadMusic(_ url: URL, into index: Int) {
        let music = musicPlayers[index]
        cancelMusicFade(index)
        music.pause()
        if let previous = musicURLs[index] {
            musicPositions[previous] = music.currentTime()
        }
        if let observer = musicEndObservers[index] {
            NotificationCenter.default.removeObserver(observer)
        }
        let item = AVPlayerItem(url: url)
        music.replaceCurrentItem(with: item)
        if let position = musicPositions[url] {
            music.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        musicURLs[index] = url
        musicDurations[index] = 0
        // Müzik slaytlardan kısa kalırsa baştan çalmayı sürdürür.
        musicEndObservers[index] = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { _ in
            MainActor.assumeIsolated { music.seek(to: .zero) }
        }
        Task { [weak self] in
            guard let seconds = try? await item.asset.load(.duration).seconds, seconds.isFinite else { return }
            guard let self, music.currentItem === item else { return }
            self.musicDurations[index] = seconds
        }
    }

    /// Müziği duraklatır ama yerinde bırakır; aynı müziğe dönülürse kaldığı yerden sürer.
    private func fadeOutMusic(_ index: Int, over seconds: Double) {
        cancelMusicFade(index, restoreVolume: false)
        let music = musicPlayers[index]
        guard seconds > 0, music.timeControlStatus != .paused else {
            music.pause()
            music.volume = volume
            return
        }
        musicFadeTasks[index] = Task { [weak self] in
            guard await Self.ramp(music, to: { 0 }, over: seconds) else { return }
            music.pause()
            self?.cancelMusicFade(index)
        }
    }

    /// Duran ya da kısılmakta olan müziği `seconds` içinde tam sese çıkarır. Zaten tam sesle çalıyorsa dokunmaz.
    private func fadeInMusic(_ index: Int, over seconds: Double) {
        let music = musicPlayers[index]
        let wasFading = musicFadeTasks[index] != nil
        cancelMusicFade(index, restoreVolume: false)
        if music.timeControlStatus == .paused {
            music.volume = seconds > 0 ? 0 : volume
        }
        guard seconds > 0, wasFading || music.volume < volume else {
            music.volume = volume
            return
        }
        musicFadeTasks[index] = Task { [weak self] in
            guard await Self.ramp(music, to: { self?.volume ?? 1 }, over: seconds) else { return }
            self?.musicFadeTasks[index] = nil
        }
    }

    private func cancelMusicFade(_ index: Int, restoreVolume: Bool = true) {
        musicFadeTasks[index]?.cancel()
        musicFadeTasks[index] = nil
        if restoreVolume {
            musicPlayers[index].volume = volume
        }
    }

    /// Sesi adım adım sıfıra indirir. İptal edilirse false döner ve oynatıcıya dokunmayı bırakır
    /// (oynatıcı o sırada yeniden kullanılıyordur).
    private static func rampDown(_ player: AVPlayer, over seconds: Double) async -> Bool {
        await ramp(player, to: { 0 }, over: seconds)
    }

    /// Sesi `seconds` içinde adım adım `target`a götürür; hedef her adımda yeniden okunur (geçiş sırasında
    /// ses ayarı değişebilir). İptal edilirse false döner.
    private static func ramp(
        _ player: AVPlayer, to target: @escaping @MainActor () -> Float, over seconds: Double
    ) async -> Bool {
        let startVolume = player.volume
        let steps = max(12, Int(seconds * 20))
        for step in 1...steps {
            try? await Task.sleep(for: .seconds(seconds / Double(steps)))
            guard !Task.isCancelled else { return false }
            let progress = Float(step) / Float(steps)
            player.volume = startVolume + (target() - startVolume) * progress
        }
        return true
    }

    // MARK: Durum

    /// Oynatma kontrollerinin yönettiği oynatıcı.
    private var controlled: AVPlayer { isMusicActive ? musicPlayer : player }

    private func observe(_ player: AVPlayer, time: @escaping @MainActor (Double) -> Void) {
        timeObservers.append(player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { seconds in
            MainActor.assumeIsolated { time(seconds.seconds) }
        })
        statusObservations.append(player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.syncPlayingState() }
        })
    }

    private func playerTimeChanged(_ seconds: Double) {
        guard !isScrubbing, seconds.isFinite else { return }
        currentTime = seconds
    }

    /// Video bitip durduktan sonra arkasındaki müzik çalmayı sürdürebilir; o da "çalıyor" sayılır ki
    /// Durdur ile susturulabilsin.
    private func syncPlayingState() {
        isPlaying = controlled.timeControlStatus != .paused || (hasMusic && musicPlayer.timeControlStatus != .paused)
    }

    private func cmTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }
}
