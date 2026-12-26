import SwiftUI
import CloudKit
import UIKit

struct TodayScreen: View {
    @Environment(WalkStore.self) private var store
    @Environment(FriendStore.self) private var friends
    @Environment(AccountStore.self) private var account
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showGroupSteps = true
    @State private var rewardFrames: [RewardMetric: CGRect] = [:]
    @State private var habitsCache = HabitsCache()
    @State private var selectedReward: RewardSelection?
    @State private var showFriends = false
    @AppStorage("steps.chart.showWeather") private var showWeather = true
    @State private var weather: WalkForecast.ChartConditions = .loading
    @State private var latestWeatherRequest = UUID()
    @State private var weatherRefreshFailed = false
    @State private var weatherRetry = 0
    @State private var searchX: CGFloat = 0
    @State private var searchOpen = false
    @State private var searchProfile = false
    @State private var pageWidth: CGFloat = 393
    @State private var goal = StepGoal.load()
    @State private var week: [DaySteps] = []
    @State private var showTenKConfetti = false
    @State private var showCongratulations = false
    @State private var confettiID = 0
    @State private var tenKOrigin: CGPoint?
    @State private var congratsTask: Task<Void, Never>?
    @State private var profileSync: Task<Void, Never>?
    @State private var chartSync: Task<Void, Never>?
    @State private var lastStatSync = Date.distantPast
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var pastDay: WalkDay?
    @State private var pastFriends: [FriendCurve] = []
    @State private var pastScrub: Date?
    @State private var weekChartFrame: CGRect = .zero
    @State private var folderSheetID: String?
    @State private var showChartSettings = false
    @AppStorage(ChartBars.coloredKey, store: UserDefaults(suiteName: StepGoal.suite))
    private var coloredWeekBars = false
    @State private var coinCardFrame: CGRect = .zero
    @State private var youPortraitFrame: CGRect = .zero
    @State private var stepCountFrame: CGRect = .zero
    @State private var coinFlights: [CoinFlight] = []
    @State private var stepsGlow = false
    @State private var portraitCatch = false


    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                home
                    .frame(width: geo.size.width, height: geo.size.height)
                PeopleSearchSheet(isActive: searchOpen, onClose: closeSearch, profileOpen: $searchProfile)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .offset(x: searchX)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .background(Color.black.ignoresSafeArea())
            .onAppear { pageWidth = geo.size.width }
            .onChange(of: geo.size.width) { _, width in
                pageWidth = width
                if searchOpen { searchX = -width }
            }
        }
        .clipped()
        .onPreferenceChange(WeekChartFrameKey.self) { weekChartFrame = $0 }
        .background {
            SearchPager(
                enabled: searchOpen && !showFriends && !searchProfile,
                searchOpen: searchOpen,
                ignoredFrame: weekChartFrame,
                onHold: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        searchX = searchOpen ? -pageWidth : 0
                    }
                },
                onMove: { translation in
                    let x: CGFloat
                    if searchOpen {
                        x = -pageWidth + max(0, translation)
                    } else if translation < 0 {
                        x = translation
                    } else {
                        x = 0
                    }
                    if x > 0 {
                        searchX = x * 0.2
                    } else if x < -pageWidth {
                        searchX = -pageWidth + (x + pageWidth) * 0.2
                    } else {
                        searchX = x
                    }
                },
                onEnd: { translation, velocity in
                    if !searchOpen, translation >= 0 {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                            searchX = 0
                        }
                        return
                    }
                    let projected = searchX + velocity * 0.16
                    let open = projected < -pageWidth * 0.32
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        searchOpen = open
                        searchX = open ? -pageWidth : 0
                    }
                }
            )
        }
    }

    private func openSearch() {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            searchOpen = true
            searchX = -pageWidth
        }
    }

    private func closeSearch() {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            searchOpen = false
            searchX = 0
        }
    }

    private var home: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            switch store.loadState {
            case .loading:
                LoadingStateView()
            case .empty:
                EmptyStateView(onShowSample: store.showSampleDay)
            case .failed(let message):
                ErrorStateView(
                    message: message,
                    onRetry: { Task { await store.retry() } },
                    onShowSample: store.showSampleDay
                )
            case .ready:
                if let day = store.day {
                    readyContent(day)
                } else {
                    EmptyStateView(onShowSample: store.showSampleDay)
                }
            }

            if showTenKConfetti, let tenKOrigin {
                TenKConfetti(origin: tenKOrigin) {
                    showTenKConfetti = false
                }
                .id(confettiID)
            }
        }
        .accessibilityHidden(selectedReward != nil)
        .overlay {
            if let selectedReward {
                RewardOverlay(selection: selectedReward, friends: friends, habitsCache: habitsCache, onPage: { metric in
                    guard let frame = rewardFrames[metric] else { return }
                    self.selectedReward = RewardSelection(metric: metric, frame: frame)
                }) {
                    self.selectedReward = nil
                }
            }
        }
        .overlay {
            ForEach(coinFlights) { flight in
                CoinFlightView(flight: flight) {
                    landCoinFlight(flight.id)
                }
            }
            if portraitCatch, youPortraitFrame != .zero {
                CoinToken()
                    .frame(width: 22, height: 22)
                    .position(x: youPortraitFrame.midX, y: youPortraitFrame.minY - 4)
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "stepsScreen")
        .onChange(of: account.userID ?? friends.code) { _, _ in habitsCache = HabitsCache() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            habitsCache = HabitsCache()
        }
        .onPreferenceChange(RewardFramesKey.self) { rewardFrames = $0 }
        .onPreferenceChange(CoinCardFrameKey.self) { coinCardFrame = $0 }
        .onPreferenceChange(YouPortraitFrameKey.self) { youPortraitFrame = $0 }
        .onPreferenceChange(StepCountFrameKey.self) { stepCountFrame = $0 }
        .onPreferenceChange(TenKOriginKey.self) {
            tenKOrigin = $0
            celebrateTenKIfNeeded()
        }
        .task {
            returnToToday()
            await store.load()
            celebrateTenKIfNeeded()
            if let day = store.day { friends.note(day) }
            let revoked = await account.restore()
            await friends.ensureIdentity()
            if revoked {
                await friends.unpublishAccount()
            } else if FriendCode.normalize(friends.code) != nil, !account.didPickPhoto {
                if let image = await friends.assignedPhoto(for: friends.code) {
                    account.adoptCloudPhoto(image)
                } else if account.photo == nil {
                    await friends.loadMemberPhoto(recordName: friends.code)
                    if let image = friends.memberPhotos[friends.code] {
                        account.adoptCloudPhoto(image)
                    }
                }
            }
            await friends.fetchThenUpdateWidget()
            if account.isSignedIn {
                await friends.publishStoredFriendPhotos(editorEmail: account.email)
            }
            friends.start(day: store.day)
            celebrateTenKIfNeeded()
            if account.isSignedIn {
                await syncOfficialProfile(includePhoto: true, force: true)
            }
            if !store.usingSample {
                let curves = await DayCharts.publishRecent(code: friends.code, countAll: StepSource.countsAll())
                await friends.publishChartHistory(curves)
                await reloadFriendCharts()
            }
            await WalkReminder.refresh(ask: true)
        }
        .onChange(of: friends.friends) { _, _ in
            Task { await reloadFriendCharts() }
        }
        .onChange(of: friends.pastDays) { _, _ in
            guard !viewingToday else { return }
            pastFriends = coloredLikeTheList(friends.visibleFriends(from: storedFriends(on: selectedDate)))
        }
        .onChange(of: friends.selectedFolderID) { _, _ in
            guard !viewingToday else { return }
            pastFriends = coloredLikeTheList(friends.visibleFriends(from: storedFriends(on: selectedDate)))
        }
        .onChange(of: account.profileToken) { _, _ in
            guard account.isSignedIn else { return }
            Task {
                await friends.publishStoredFriendPhotos(editorEmail: account.email)
                await syncOfficialProfile(includePhoto: true, force: true)
            }
        }
        .onChange(of: account.name) { _, name in
            guard account.isSignedIn, !account.signingOut else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if friends.displayName != trimmed {
                friends.displayName = trimmed
            }
            scheduleProfileSync()
        }
        .onChange(of: store.day?.points) { _, _ in
            if let day = store.day { friends.note(day) }
        }
        .onChange(of: store.day?.stats.steps) { _, _ in
            celebrateTenKIfNeeded()
            scheduleProfileSync()
            scheduleChartSync()
        }
        .onChange(of: store.usingSample) { _, _ in
            celebrateTenKIfNeeded()
        }
        .onChange(of: scrubSteps) { previous, current in
            guard let previous, let current else { return }
            if previous < TenKCelebration.threshold && current >= TenKCelebration.threshold {
                playConfetti()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if !Calendar.current.isDateInToday(habitsCache.day) { habitsCache = HabitsCache() }
                reopenOnToday()
            case .background:
                store.pauseStepUpdates()
                store.flushToDisk()
                store.pushWidgetOnExit()
                if let day = store.day { friends.publishNow(day) }
            case .inactive:
                store.flushToDisk()
                store.publishToWidget()
            default:
                break
            }
        }
    }

    private func celebrateTenKIfNeeded() {
        guard scenePhase == .active else { return }
        guard !showTenKConfetti else { return }
        guard case .ready = store.loadState, let day = store.day else { return }
        guard TenKCelebration.shouldCelebrate(steps: day.stats.steps, day: day.date, isSample: store.usingSample) else { return }
        let today = Calendar.current.startOfDay(for: Date())
        if !Calendar.current.isDate(selectedDate, inSameDayAs: today) {
            tenKOrigin = nil
            selectDay(today)
            return
        }
        guard tenKOrigin != nil else { return }
        TenKCelebration.markCelebrated(day.date)
        playConfetti()
    }

    private var scrubSteps: Int? {
        guard store.isScrubbing else { return nil }
        return store.displayPoint?.cumulativeSteps
    }

    private func playConfetti() {
        confettiID += 1
        showTenKConfetti = true
        showCongratulations = true
        let id = confettiID
        congratsTask?.cancel()
        congratsTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, confettiID == id else { return }
            showCongratulations = false
        }
    }

    private struct WeatherRequest: Equatable {
        let day: Date
        let retry: Int
    }

    private var weatherRequest: WeatherRequest? {
        guard scenePhase == .active, viewingToday else { return nil }
        return WeatherRequest(day: Calendar.current.startOfDay(for: selectedDate), retry: weatherRetry)
    }

    private var viewingToday: Bool {
        Calendar.current.isDateInToday(selectedDate)
    }

    private var shownSteps: Int {
        if viewingToday {
            if store.isScrubbing, let steps = store.displayPoint?.cumulativeSteps {
                return onScreen(steps)
            }
            return onScreen((store.day?.stats.steps ?? 0) + RewardStore.shared.coinSteps)
        }
        if let pastScrub, let pastDay, let point = pastDay.point(nearestTo: pastScrub) {
            return onScreen(point.cumulativeSteps)
        }
        return onScreen(pastDay?.stats.steps ?? 0)
    }

    /// A one-day total no person can walk stays off the headline.
    private func onScreen(_ steps: Int) -> Int {
        StepGoal.possible(steps) ? steps : 0
    }

    private func nudgeNote(_ note: String) -> some View {
        Button(note) {
            guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.72))
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    private func progressChart(for day: WalkDay) -> some View {
        ProgressChartView(
            day: chartDay(today: day),
            scrubDate: viewingToday ? store.scrubDate : pastScrub,
            weather: showWeather && viewingToday ? weather : nil,
            weatherDays: showWeather && !store.usingSample ? week : nil,
            onWeatherDay: selectDay,
            weatherRefreshFailed: showWeather && viewingToday && weatherRefreshFailed,
            onWeatherRetry: {
                weather = .loading
                weatherRetry += 1
            },
            celebrating: showTenKConfetti && viewingToday,
            showCongratulations: showCongratulations && viewingToday,
            burstID: confettiID,
            friends: chartFriends,
            userName: friends.displayName,
            userPhoto: account.photo,
            portraits: friends.memberPhotos,
            onBegin: beginScrub(at:),
            onChange: updateScrub(at:),
            onEnd: endScrub,
            received: viewingToday && !store.usingSample ? friends.receivedToday : .init(),
            sentBadges: { viewingToday ? friends.sentBadges(to: $0) : .init() },
            availableReaction: { friends.availableReaction(to: $0) },
            onReaction: { code, reaction in
                await friends.send(reaction, to: code)
            },
            onHoldYou: openAccount
        )
        .task(id: friends.friends.map(\.id).joined(separator: ",")) {
            for friend in friends.friends {
                await friends.loadMemberPhoto(recordName: friend.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func readyContent(_ day: WalkDay) -> some View {
        let social = store.usingSample ? nil : RewardStore.shared.socialCheck(for: day, friends: friends)
        return GeometryReader { geo in
            let sixth = geo.size.height / 6
            let content = VStack(spacing: 0) {
                header(for: day)
                    .padding(.top, 4)
                    .padding(.bottom, 3)
                if showGroupSteps {
                    groupSteps.transition(.opacity)
                }
                if let note = friends.nudgeDeliveryNote {
                    nudgeNote(note)
                }
                if store.usingSample {
                    Button("Use live steps", action: store.useLiveWalk)
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 4)
                }
                progressChart(for: day)
                weekBars(chartHeight: (sixth + 22) * 0.8, showStats: !store.usingSample && day.source != .sample)
                    .frame(height: (sixth + 22) * 0.8 + 52)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)

            content
        }
        .sheet(isPresented: $showFriends) {
            FriendsSheet()
        }
        .sheet(item: folderSheet) { folder in
            FriendFolderSheet(folderID: folder.id)
        }
        .onChange(of: showFriends) { _, show in
            guard show else {
                goal = StepGoal.load()
                if !store.usingSample, let live = store.day, live.source == .live {
                    RewardStore.shared.record([DaySteps(date: live.date, steps: live.stats.steps)], goal: goal)
                }
                return
            }
            if let day = store.day { friends.publishNow(day) }
            Task {
                await friends.ensureIdentity()
                await syncOfficialProfile(includePhoto: false, force: true)
            }
        }
        .task(id: social) {
            if let social { await RewardStore.shared.checkSocialAwards(social) }
        }
        .task(id: store.usingSample) {
            await reloadWeek()
        }
        .task(id: scenePhase == .active && !store.usingSample && day.source != .sample ? day.startOfDay : nil) {
            guard scenePhase == .active, !store.usingSample, day.source != .sample else { return }
            RewardStore.shared.sync()
            await RewardStore.shared.refresh()
        }
        .onChange(of: friends.accountCreated) { _, created in
            guard created != nil, !store.usingSample, day.source == .live else { return }
            RewardStore.shared.record(week + [DaySteps(date: day.date, steps: day.stats.steps)], goal: StepGoal.load())
            Task { await RewardStore.shared.refresh() }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { StationHistory.shared.sync() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            StationHistory.shared.accountChanged()
            RewardStore.shared.accountChanged()
        }
        .task(id: weatherRequest) {
            guard let request = weatherRequest else { return }
            while !Task.isCancelled {
                await updateWeather(request, forceRefresh: false)
                try? await Task.sleep(for: .seconds(30 * 60))
            }
        }
        .onChange(of: store.day?.stats.steps) { _, steps in
            guard let steps, StepGoal.possible(steps) else { return }
            if !store.usingSample, let live = store.day, live.source != .sample {
                RewardStore.shared.record([DaySteps(date: live.date, steps: steps)], goal: StepGoal.load())
                habitsCache.update(date: live.date, steps: steps)
            }
            let today = Calendar.current.startOfDay(for: Date())
            if let index = week.firstIndex(where: { Calendar.current.isDate($0.date, inSameDayAs: today) }) {
                week[index].steps = steps
            }
        }
        .onChange(of: store.day?.date) { _, _ in
            Task { await catchNewDay() }
        }
    }

    @MainActor
    private func updateWeather(_ request: WeatherRequest, forceRefresh: Bool) async {
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: request.day) else { return }
        let id = UUID()
        latestWeatherRequest = id
        let result = await WalkForecast.chartConditions(
            for: request.day..<end, prompt: request.retry > 0, forceRefresh: forceRefresh
        )
        guard !Task.isCancelled, id == latestWeatherRequest, request == weatherRequest else { return }
        if forceRefresh, case .unavailable = result, case .loaded = weather {
            weatherRefreshFailed = true
        } else {
            weatherRefreshFailed = false
            weather = result
        }
    }

    private var folderSheet: Binding<FriendFolder?> {
        Binding(
            get: { friends.folders.first(where: { $0.id == folderSheetID }) },
            set: { folderSheetID = $0?.id }
        )
    }

    private var chartFriends: [FriendCurve] {
        if store.usingSample { return [] }
        if viewingToday { return coloredLikeTheList(friends.visibleFriends(from: friends.friends)) }
        return pastFriends
    }

    /// The day chart paints each friend by their place in this list, not the stored slot.
    private func coloredLikeTheList(_ curves: [FriendCurve]) -> [FriendCurve] {
        friends.friends.enumerated().compactMap { index, friend in
            guard let curve = curves.first(where: { $0.id == friend.id }) else { return nil }
            return FriendCurve(id: curve.id, name: curve.name, colorIndex: index, samples: curve.samples)
        }
    }

    private func chartDay(today: WalkDay) -> WalkDay {
        if viewingToday { return today }
        return pastDay ?? DayCharts.emptyDay(on: selectedDate, average: store.averageCurve(on: selectedDate))
    }

    private func beginScrub(at date: Date) {
        if viewingToday {
            store.beginScrub(at: date)
        } else {
            pastScrub = date
        }
    }

    private func updateScrub(at date: Date) {
        if viewingToday {
            store.updateScrub(at: date)
        } else {
            pastScrub = date
        }
    }

    private func endScrub() {
        if viewingToday {
            store.endScrub()
        } else {
            pastScrub = nil
        }
    }

    private func selectDay(_ date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        selectedDate = day
        pastScrub = nil
        store.endScrub()
        guard !Calendar.current.isDateInToday(day) else {
            pastDay = nil
            pastFriends = []
            return
        }
        let steps = week.first { Calendar.current.isDate($0.date, inSameDayAs: day) }?.steps
        let average = store.averageCurve(on: day)
            pastFriends = coloredLikeTheList(friends.visibleFriends(from: storedFriends(on: day)))
            if store.usingSample {
            pastDay = DayCharts.sampleDay(on: day, steps: steps ?? 0, average: average)
            return
        }
        pastDay = DayCharts.emptyDay(on: day, average: average)
        Task {
            let loaded = await DayCharts.ownDay(on: day, steps: steps, average: average, countAll: StepSource.countsAll())
            guard Calendar.current.isDate(selectedDate, inSameDayAs: day) else { return }
            pastDay = loaded
            pastFriends = coloredLikeTheList(friends.visibleFriends(from: storedFriends(on: day)))
        }
    }

    private func storedFriends(on date: Date) -> [FriendCurve] {
        let key = dayKey(date)
        return friends.friends.compactMap { friend in
            guard let past = friends.pastDays[friend.id] else { return nil }
            guard let curve = past.curves[key], curve.contains(where: { $0.steps > 0 }) else { return nil }
            let samples = curve
            return FriendCurve(id: friend.id, name: friend.name, colorIndex: friend.colorIndex, samples: samples)
        }
    }

    private var friendWeekMarks: [FriendWeekMark] {
        let today = Calendar.current.startOfDay(for: Date())
        return friends.visibleFriends(from: friends.friends).enumerated().compactMap { index, friend in
            var days = friends.pastDays[friend.id]?.totals ?? []
            if friend.steps > 0 {
                if let slot = days.firstIndex(where: { Calendar.current.isDate($0.date, inSameDayAs: today) }) {
                    days[slot].steps = max(days[slot].steps, friend.steps)
                } else {
                    days.append(DaySteps(date: today, steps: friend.steps))
                }
            }
            days.sort { $0.date < $1.date }
            guard days.contains(where: { $0.steps > 0 }) else { return nil }
            return FriendWeekMark(id: friend.id, name: friend.name, colorIndex: index, days: days)
        }
    }

    private func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func reloadFriendCharts() async {
        guard !store.usingSample else { return }
        let weeks = await DayCharts.loadWeek(friends.friends)
        friends.adoptCharts(weeks)
        guard !viewingToday else { return }
        pastFriends = coloredLikeTheList(friends.visibleFriends(from: storedFriends(on: selectedDate)))
    }

    private func scheduleChartSync() {
        guard !store.usingSample else { return }
        chartSync?.cancel()
        chartSync = Task {
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            let curves = await DayCharts.publishRecent(code: friends.code, countAll: StepSource.countsAll())
            await friends.publishChartHistory(curves)
            await reloadFriendCharts()
        }
    }

    private func spendCoinForStep(_ frame: CGRect) {
        guard viewingToday, RewardStore.shared.spendCoinForStep() else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        CoinHaptic.drop(index: 0, total: 1)
        let start = CGPoint(x: frame.midX, y: frame.minY + 8)
        let target = youPortraitFrame == .zero ? stepCountFrame : youPortraitFrame
        let end = CGPoint(x: target.midX, y: target.midY)
        let flight = CoinFlight(id: UUID(), start: start, end: end)
        coinFlights.append(flight)
        if reduceMotion {
            landCoinFlight(flight.id)
        }
    }

    private func landCoinFlight(_ id: UUID) {
        guard coinFlights.contains(where: { $0.id == id }) else { return }
        coinFlights.removeAll { $0.id == id }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.2)) {
            portraitCatch = true
        }
        CoinHaptic.drop(index: 1, total: 2)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            stepsGlow = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            RewardStore.shared.creditCoinStep()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.8)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                stepsGlow = false
                portraitCatch = false
            }
        }
    }

    private func weekBars(chartHeight: CGFloat, showStats: Bool) -> some View {
        WeekBarChart(
            days: week.isEmpty ? WeekSteps.placeholder(length: WeekSteps.historyDays) : week,
            chartHeight: chartHeight,
            selected: selectedDate,
            friends: coloredWeekBars ? friendWeekMarks : [],
            rewards: showStats ? $selectedReward : nil,
            onSpendCoin: spendCoinForStep,
            onEditGroup: { folderSheetID = $0 },
            onAddFriend: openSearch,
            onSelect: selectDay
        )
        .padding(.horizontal, 16)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: WeekChartFrameKey.self, value: proxy.frame(in: .global))
            }
        }
    }

    /// Cold launch and every return to the app show today and read steps again.
    private func reopenOnToday() {
        returnToToday()
        Task {
            await store.becameActive()
            await reloadWeek()
            await friends.ensureIdentity()
            await friends.refreshNudgeDelivery()
            await friends.fetchThenUpdateWidget()
            await WalkReminder.refresh()
        }
        celebrateTenKIfNeeded()
    }

    private func returnToToday() {
        selectDay(Calendar.current.startOfDay(for: Date()))
    }

    /// After midnight the stored day is yesterday, so follow today again
    /// unless a past day was opened on purpose during this visit.
    private func catchNewDay() async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if pastDay == nil, !calendar.isDate(selectedDate, inSameDayAs: today) {
            returnToToday()
        }
        await reloadWeek()
    }

    private func reloadWeek() async {
        if store.usingSample {
            week = WeekSteps.sample(todaySteps: store.day?.stats.steps ?? 8_000, length: WeekSteps.historyDays)
            return
        }
        let cached = WeekSteps.cached(length: WeekSteps.historyDays)
        if week.isEmpty, cached.contains(where: { $0.steps > 0 }) {
            week = cached
        }
        week = await WeekSteps.fetch(
            countAll: StepSource.countsAll(),
            todaySteps: store.day?.stats.steps,
            length: WeekSteps.historyDays
        )
        if !store.usingSample, let live = store.day, live.source != .sample {
            RewardStore.shared.record(week + [DaySteps(date: live.date, steps: live.stats.steps)], goal: StepGoal.load())
        }
    }

    private func header(for day: WalkDay) -> some View {
        ZStack {
            if day.source == .sample {
                Text("Sample day")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            HStack(alignment: .top, spacing: 8) {
                    stepCount
                    Spacer(minLength: 8)
                    Button {
                        showChartSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .accessibilityLabel("Settings")
                    .popover(isPresented: $showChartSettings, attachmentAnchor: .point(.bottom), arrowEdge: .top) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Chart interval")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                ChartIntervalControl()
                                Toggle("Show weather", isOn: $showWeather)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(minWidth: 190)
                                WeatherCredit()
                                Divider()
                                Text("Circle size")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                PortraitSizeControl()
                                Text("Line thickness")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                LineWidthControl()
                                Text("Dash")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                DashThicknessControl()
                                Text("Photo border")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                PhotoBorderControl()
                            }
                            .padding(16)
                        }
                        .frame(maxHeight: 420)
                        .presentationCompactAdaptation(.popover)
                        .preferredColorScheme(.dark)
                    }
                    Button {
                        openSearch()
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .zIndex(1)
                    .accessibilityLabel("Search")
            }
        }
        .padding(.horizontal, 20)
    }

    private var stepCount: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                showGroupSteps.toggle()
            }
        } label: {
            StepCountLabel(text: Formatters.steps(shownSteps), glow: stepsGlow)
                .contentShape(Rectangle())
                .shadow(color: stepsGlow ? Color.yellow.opacity(0.9) : .clear, radius: stepsGlow ? 18 : 0)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: StepCountFrameKey.self, value: proxy.frame(in: .named("stepsScreen")))
                    }
                }
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel("\(Formatters.steps(shownSteps)) steps")
        .accessibilityHint(showGroupSteps ? "Hide group step counts" : "Show group step counts")
    }

    private var groupSteps: some View {
        GroupStepColumns {
            ForEach(groupStepRows) { row in
                stepEntry(name: row.name, steps: row.steps, color: row.color)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private var groupStepRows: [GroupStepRow] {
        let time = viewingToday ? store.scrubDate : pastScrub
        var rows = [GroupStepRow(id: "you", name: "You", steps: shownSteps, color: Palette.actual)]
        for friend in chartFriends {
            let sample = friend.samples.last {
                StepGoal.possible($0.steps) && $0.date <= (time ?? .distantFuture)
            }
            rows.append(GroupStepRow(
                id: friend.id,
                name: friend.name.isEmpty ? "Friend" : friend.name,
                steps: sample?.steps,
                color: Palette.friendColor(friend.colorIndex)
            ))
        }
        return rows.sorted {
            let left = $0.steps ?? -1
            let right = $1.steps ?? -1
            if left != right { return left > right }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func stepEntry(name: String, steps: Int?, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name).truncationMode(.tail)
            Text(steps.map(Formatters.steps) ?? "–")
                .monospacedDigit()
                .layoutPriority(1)
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(color)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(steps.map { "\(Formatters.steps($0)) steps" } ?? "No reading")
    }

    private func openAccount() {
        showFriends = true
        if let day = store.day { friends.publishNow(day) }
    }

    private func scheduleProfileSync() {
        guard account.isSignedIn else { return }
        profileSync?.cancel()
        profileSync = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await syncOfficialProfile(includePhoto: false, force: false)
        }
    }

    private func syncOfficialProfile(includePhoto: Bool, force: Bool) async {
        guard account.isSignedIn, let userID = account.userID else { return }
        if !force, Date().timeIntervalSince(lastStatSync) < 45 { return }
        let generation = account.generation
        let days: [DaySteps]
        if store.usingSample {
            days = []
        } else {
            days = await WeekSteps.fetch(countAll: StepSource.countsAll(), todaySteps: store.day?.stats.steps)
        }
        guard account.generation == generation, account.isSignedIn else { return }
        await friends.publishAccount(
            name: account.name,
            email: account.email,
            userID: userID,
            goal: goal,
            days: days,
            photoData: includePhoto ? account.photoData : nil
        )
        lastStatSync = Date()
    }
}

/// The number is a 90pt thin face. “steps” is that face in bold, scaled down,
/// and the view’s top edge is the top of the digits.
/// Highest first, down the left column, then the next column to the right.
private struct GroupStepColumns: Layout {
    var minColumnWidth: CGFloat = 132
    var columnSpacing: CGFloat = 12
    var rowSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let columns = columnCount(width: width, count: subviews.count)
        let rows = rowCount(count: subviews.count, columns: columns)
        let columnWidth = columnWidth(total: width, columns: columns)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }.max() ?? 0
        let total = CGFloat(rows) * height + CGFloat(max(0, rows - 1)) * rowSpacing
        return CGSize(width: width, height: total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnCount(width: bounds.width, count: subviews.count)
        let rows = rowCount(count: subviews.count, columns: columns)
        let columnWidth = columnWidth(total: bounds.width, columns: columns)
        let rowHeight = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }.max() ?? 0
        for index in subviews.indices {
            let column = index / rows
            let row = index % rows
            let origin = CGPoint(
                x: bounds.minX + CGFloat(column) * (columnWidth + columnSpacing),
                y: bounds.minY + CGFloat(row) * (rowHeight + rowSpacing)
            )
            subviews[index].place(
                at: origin,
                proposal: ProposedViewSize(width: columnWidth, height: rowHeight)
            )
        }
    }

    private func columnCount(width: CGFloat, count: Int) -> Int {
        guard count > 1, width > 0 else { return 1 }
        let fit = Int((width + columnSpacing) / (minColumnWidth + columnSpacing))
        return min(count, max(1, fit))
    }

    private func rowCount(count: Int, columns: Int) -> Int {
        max(1, Int(ceil(Double(count) / Double(max(columns, 1)))))
    }

    private func columnWidth(total: CGFloat, columns: Int) -> CGFloat {
        guard columns > 0 else { return total }
        let gaps = CGFloat(max(0, columns - 1)) * columnSpacing
        return max(0, (total - gaps) / CGFloat(columns))
    }
}

private struct GroupStepRow: Identifiable {
    var id: String
    var name: String
    var steps: Int?
    var color: Color
}

private struct StepCountLabel: UIViewRepresentable {
    var text: String
    var glow = false

    func makeUIView(context: Context) -> StepCountCanvas {
        let view = StepCountCanvas()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.contentMode = .redraw
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        return view
    }

    func updateUIView(_ view: StepCountCanvas, context: Context) {
        guard view.steps != text || view.glow != glow else { return }
        view.steps = text
        view.glow = glow
        view.invalidateIntrinsicContentSize()
        view.setNeedsDisplay()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StepCountCanvas, context: Context) -> CGSize? {
        let natural = uiView.naturalSize
        guard natural.width > 0, natural.height > 0 else { return .zero }
        let offered = proposal.width ?? natural.width
        let width = min(max(offered, 1), natural.width)
        let scale = width / natural.width
        return CGSize(width: width, height: natural.height * scale)
    }
}

private final class StepCountCanvas: UIView {
    var steps = "" {
        didSet { invalidateIntrinsicContentSize() }
    }
    var glow = false

    private let faceSize: CGFloat = 90
    private let wordScale: CGFloat = 15 / 90
    private let gap: CGFloat = 6

    override var intrinsicContentSize: CGSize { naturalSize }

    var naturalSize: CGSize {
        let font = face
        let width = textWidth(steps, font: font) + gap + textWidth("steps", font: wordFace) * wordScale
        let height = font.capHeight + abs(font.descender) / 2
        return CGSize(width: ceil(width), height: ceil(height))
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let natural = naturalSize
        guard natural.width > 0, natural.height > 0 else { return }
        let font = face
        let descent = abs(font.descender) / 2
        let numberWidth = textWidth(steps, font: font)
        let fit = rect.width / natural.width

        ctx.saveGState()
        ctx.scaleBy(x: fit, y: fit)
        ctx.translateBy(x: 0, y: natural.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity

        if glow {
            ctx.setShadow(offset: .zero, blur: 16, color: UIColor(red: 1, green: 0.84, blue: 0.2, alpha: 0.95).cgColor)
        }
        let digits = NSAttributedString(string: steps, attributes: [
            .font: font,
            .foregroundColor: glow ? UIColor(red: 1, green: 0.86, blue: 0.28, alpha: 1) : UIColor.white
        ])
        let word = NSAttributedString(string: "steps", attributes: [
            .font: wordFace,
            .foregroundColor: glow ? UIColor(red: 1, green: 0.86, blue: 0.28, alpha: 0.8) : UIColor.white.withAlphaComponent(0.5)
        ])
        ctx.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(CTLineCreateWithAttributedString(digits), ctx)

        ctx.translateBy(x: numberWidth + gap, y: descent)
        ctx.scaleBy(x: wordScale, y: wordScale)
        ctx.textPosition = .zero
        CTLineDraw(CTLineCreateWithAttributedString(word), ctx)
        ctx.restoreGState()
    }

    private var face: UIFont { rounded(weight: .thin) }
    private var wordFace: UIFont { rounded(weight: .bold) }

    private func rounded(weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: faceSize, weight: weight)
        return UIFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: faceSize)
    }

    private func textWidth(_ string: String, font: UIFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 72
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct WeekChartFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct SearchPager: UIViewRepresentable {
    var enabled: Bool
    var searchOpen: Bool
    var ignoredFrame: CGRect
    var onHold: () -> Void
    var onMove: (CGFloat) -> Void
    var onEnd: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> SearchPagerView {
        let view = SearchPagerView()
        view.onHold = onHold
        view.onMove = onMove
        view.onEnd = onEnd
        view.isEnabled = enabled
        view.searchOpen = searchOpen
        view.ignoredFrame = ignoredFrame
        return view
    }

    func updateUIView(_ view: SearchPagerView, context: Context) {
        view.onHold = onHold
        view.onMove = onMove
        view.onEnd = onEnd
        view.isEnabled = enabled
        view.searchOpen = searchOpen
        view.ignoredFrame = ignoredFrame
    }

    static func dismantleUIView(_ view: SearchPagerView, coordinator: ()) {
        view.removePan()
    }
}

private final class SearchPagerView: UIView, UIGestureRecognizerDelegate {
    var onHold: (() -> Void)?
    var onMove: ((CGFloat) -> Void)?
    var onEnd: ((CGFloat, CGFloat) -> Void)?
    var isEnabled = true
    var searchOpen = false
    var ignoredFrame: CGRect = .zero
    private var pan: UIPanGestureRecognizer?
    private var holdObserver: NSObjectProtocol?

    deinit {
        if let holdObserver {
            NotificationCenter.default.removeObserver(holdObserver)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else {
            removePan()
            return
        }
        if pan == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            self.pan = pan
            window.addGestureRecognizer(pan)
        }
        if holdObserver == nil {
            holdObserver = NotificationCenter.default.addObserver(
                forName: ChartHold.changed,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.stopForHold()
            }
        }
    }

    private func stopForHold() {
        guard ChartHold.active else { return }
        if let pan, pan.state == .began || pan.state == .changed || pan.state == .possible {
            pan.isEnabled = false
            pan.isEnabled = true
        }
        onHold?()
    }

    func removePan() {
        pan?.view?.removeGestureRecognizer(pan!)
        pan = nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled, !ChartHold.active, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: window)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        return searchOpen && velocity.x > 0
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isEnabled, !ChartHold.active else { return false }
        if touch.location(in: window).y < 8 { return false }
        if ignoredFrame.width > 1, ignoredFrame.contains(touch.location(in: nil)) { return false }
        var view = touch.view
        while let current = view {
            if current is UITextField || current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        if ChartHold.active { return }
        let translation = pan.translation(in: window).x
        switch pan.state {
        case .changed:
            onMove?(translation)
        case .ended:
            onEnd?(translation, pan.velocity(in: window).x)
        case .cancelled, .failed:
            onHold?()
        default:
            break
        }
    }
}

private struct PullCatcher: UIViewRepresentable {
    var pull: CGFloat
    var enabled: Bool
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> PullCatcherView {
        let view = PullCatcherView()
        view.onChange = onChange
        view.onEnd = onEnd
        view.currentPull = pull
        view.isEnabled = enabled
        return view
    }

    func updateUIView(_ view: PullCatcherView, context: Context) {
        view.onChange = onChange
        view.onEnd = onEnd
        view.currentPull = pull
        view.isEnabled = enabled
    }

    static func dismantleUIView(_ view: PullCatcherView, coordinator: ()) {
        view.removePan()
    }
}

private final class PullCatcherView: UIView, UIGestureRecognizerDelegate {
    var onChange: ((CGFloat) -> Void)?
    var onEnd: ((CGFloat, CGFloat) -> Void)?
    var currentPull: CGFloat = 0
    var isEnabled = true
    private var pan: UIPanGestureRecognizer?
    private var originPull: CGFloat = 0
    private var decided = false
    private var vertical = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else {
            removePan()
            return
        }
        if pan == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            self.pan = pan
            window.addGestureRecognizer(pan)
        }
    }

    func removePan() {
        pan?.view?.removeGestureRecognizer(pan!)
        pan = nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: window)
        if abs(velocity.x) > abs(velocity.y) { return false }
        if velocity.y < 0, currentPull <= 1 { return false }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isEnabled else { return false }
        let top = touch.location(in: window).y
        if top < 8 { return false }
        var view = touch.view
        while let current = view {
            if current is UITextField || current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: window)
        switch pan.state {
        case .began:
            originPull = currentPull
            decided = false
            vertical = false
        case .changed:
            if !decided {
                if abs(translation.x) < 8, abs(translation.y) < 8 { return }
                decided = true
                vertical = abs(translation.y) > abs(translation.x)
                originPull = currentPull
            }
            guard vertical else { return }
            onChange?(originPull + translation.y)
        case .ended, .cancelled, .failed:
            if vertical {
                onEnd?(originPull + translation.y, pan.velocity(in: window).y)
            }
            decided = false
            vertical = false
        default:
            break
        }
    }
}

#Preview("Ready") {
    let store = WalkStore()
    store.showSampleDay()
    return TodayScreen()
        .environment(store)
        .environment(FriendStore())
        .environment(AccountStore())
}

#Preview("Loading") {
    TodayScreen()
        .environment(WalkStore())
        .environment(FriendStore())
        .environment(AccountStore())
}

#Preview("Empty") {
    let store = WalkStore()
    store.loadState = .empty
    return TodayScreen()
        .environment(store)
        .environment(FriendStore())
        .environment(AccountStore())
}

#Preview("Error") {
    let store = WalkStore()
    store.loadState = .failed("Check Motion and Health permissions, then try again.")
    return TodayScreen()
        .environment(store)
        .environment(FriendStore())
        .environment(AccountStore())
}
