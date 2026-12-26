import AuthenticationServices
import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import WidgetKit

struct FriendsSheet: View {
    @Environment(FriendStore.self) private var friends
    @Environment(WalkStore.self) private var store
    @Environment(AccountStore.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var entering = false
    @State private var typed = ""
    @State private var scanning = false
    @State private var busy = false
    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?
    @State private var tap = FriendTap()
    @State private var showCode = false
    @State private var goal = StepGoal.load()
    @State private var editingGoal = false
    @State private var photoItem: PhotosPickerItem?
    @State private var crop: CropJob?
    @State private var savingFriend: String?
    @State private var signInError: String?
    @AppStorage("steps.addByProximity") private var addByProximity = false
    @AppStorage(WeatherWalkWarnings.enabledKey) private var weatherWarnings = true
    @AppStorage(WalkReminder.enabledKey) private var walkReminder = true
    @AppStorage(WalkReminder.previewKey) private var walkPreview = ""
    @AppStorage(NoonLead.enabledKey) private var noonLead = true
    @AppStorage(ChartBars.coloredKey, store: UserDefaults(suiteName: StepGoal.suite))
    private var coloredWeekBars = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsDenied = false
    @State private var morningBusy = false
    @State private var noonBusy = false
    @State private var notePreview: String?
    @AppStorage(Telemetry.enabledKey) private var shareDiagnostics = true

    var body: some View {
        ZStack {
            NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    profileSection
                    goalButton
                    reminderRow
                    coloredBarsRow
                    diagnosticsRow
                    showCodeButton
                    addButtons
                    BuddyWalkButton()
                    if entering {
                        enterRow
                    }
                    if let message = friends.message {
                        Text(message)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                    }
                    friendList
                }
                .padding(24)
            }
            .background(Color.black)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .tint(.white)
                }
            }
            }
            if showCode {
                codeOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showCode)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $editingGoal) {
            GoalEditSheet(goal: goal) { value in
                goal = StepGoal.save(value)
                Task { await shareGoal() }
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await applyPhoto(item) }
        }
        .onAppear { beginTap() }
        .onDisappear {
            tap.stop()
            WidgetCenter.shared.reloadAllTimelines()
        }
        .fullScreenCover(isPresented: $scanning) {
            FriendScanner { code in
                scanning = false
                guard let code else { return }
                Task { await add(code) }
            }
        }
        .fullScreenCover(item: $crop) { job in
            PhotoCropSheet(image: job.image, title: job.title, onCancel: {
                crop = nil
            }, onSave: { image in
                let code = job.friendCode
                let email = job.email
                crop = nil
                if let code {
                    Task {
                        savingFriend = code
                        await friends.setFriendPhoto(code: code, image: image, editorEmail: email)
                        savingFriend = nil
                    }
                } else {
                    account.setPhoto(image)
                }
            })
        }
    }

    private var profileSection: some View {
        VStack(spacing: 14) {
            if account.isSignedIn {
                let photo = account.photo
                let avatarName = account.name.isEmpty ? friends.displayName : account.name
                PhotosPicker(selection: $photoItem, matching: .images) {
                    FaceAvatar(image: photo, name: avatarName, size: 96)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(account.photo == nil ? "Add photo" : "Change photo")
                TextField("Your name", text: Bindable(account).name)
                    .font(.system(size: 22, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .textInputAutocapitalization(.words)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                if !account.email.isEmpty {
                    Text(account.email)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                if !friends.profileShared {
                    Text("Couldn’t share your profile to iCloud yet.")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                Button("Sign out") {
                    Task {
                        await friends.unpublishAccount()
                        account.signOut()
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.7))
            } else {
                Text("Sign in to add your name and photo.")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.fullName, .email]
                } onCompletion: { result in
                    switch result {
                    case .success(let authorization):
                        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
                        account.signIn(credential, friendName: friends.displayName)
                        if friends.displayName.isEmpty || FriendCode.normalize(friends.displayName) != nil {
                            friends.displayName = account.name
                        }
                        signInError = nil
                    case .failure(let error):
                        if let authError = error as? ASAuthorizationError, authError.code == .canceled { return }
                        signInError = "Couldn’t sign in."
                    }
                }
                .signInWithAppleButtonStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                if let signInError {
                    Text(signInError)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
            }
        }
    }

    private var goalButton: some View {
        Button {
            editingGoal = true
        } label: {
            Text("Walking goal  \(StepGoal.label(goal))")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel("Edit walking goal, \(StepGoal.label(goal))")
    }

    private var reminderRow: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $walkReminder) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Morning reminder")
                        .font(.system(size: 16, weight: .semibold))
                    Text(reminderDetail)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
            .tint(.white)
            if walkReminder {
                WeatherCredit()
                Button {
                    Task { await tryMorningNote() }
                } label: {
                    Text(morningBusy ? "Sending…" : "Try morning note")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(morningBusy)
            }
            Toggle(isOn: $weatherWarnings) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weather walk warnings")
                    Text("Before rain, snow, or high UV, then 30 minutes before and when conditions clear.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.white)
            Toggle(isOn: $noonLead) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Noon walk")
                        .font(.system(size: 16, weight: .semibold))
                    Text(noonDetail)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
            .tint(.white)
            if noonLead {
                Button {
                    Task { await tryNoonNote() }
                } label: {
                    Text(noonBusy ? "Sending…" : "Try noon note")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(noonBusy)
            }
            if (walkReminder || noonLead || weatherWarnings) && notificationsDenied {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: walkReminder) { _, enabled in
            Task {
                await WalkReminder.setEnabled(enabled)
                notificationsDenied = await WalkReminder.isSystemDenied()
            }
        }
        .onChange(of: weatherWarnings) { _, enabled in
            Task {
                if enabled {
                    _ = await WalkReminder.allowAlertsForPreview(.current(), ask: true)
                    let start = Calendar.current.startOfDay(for: Date())
                    if let end = Calendar.current.date(byAdding: .day, value: 1, to: start) {
                        _ = await WalkForecast.chartConditions(for: start..<end, prompt: true)
                    }
                } else {
                    await WeatherWalkWarnings.update(hours: [])
                }
                notificationsDenied = await WalkReminder.isSystemDenied()
            }
        }
        .onChange(of: noonLead) { _, enabled in
            Task {
                if let steps = liveSteps {
                    NoonLead.remember(yourSteps: steps)
                }
                await NoonLead.setEnabled(enabled)
                notificationsDenied = await WalkReminder.isSystemDenied()
            }
        }
        .task { notificationsDenied = await WalkReminder.isSystemDenied() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { notificationsDenied = await WalkReminder.isSystemDenied() }
        }
        .alert("Steps note", isPresented: Binding(
            get: { notePreview != nil },
            set: { if !$0 { notePreview = nil } }
        )) {
            Button("OK", role: .cancel) { notePreview = nil }
        } message: {
            Text(notePreview ?? "")
        }
    }

    private var diagnosticsRow: some View {
        Toggle(isOn: $shareDiagnostics) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Share diagnostics")
                    .font(.system(size: 16, weight: .semibold))
                Text("App version, phone model, and sync checkpoints, to fix problems. No location.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .tint(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var coloredBarsRow: some View {
        Toggle(isOn: $coloredWeekBars) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Colored week bars")
                    .font(.system(size: 16, weight: .semibold))
                Text("Show each person’s color in the bars")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .tint(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: coloredWeekBars) { _, _ in
            UserDefaults(suiteName: StepGoal.suite)?.synchronize()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private var reminderDetail: String {
        if walkReminder && notificationsDenied {
            return "Notifications are off for Steps."
        }
        if !walkPreview.isEmpty, walkPreview != WalkReminder.plainBody {
            return walkPreview
        }
        if !walkPreview.isEmpty, walkPreview == WalkReminder.plainBody {
            return "Allow Location for Steps to add today’s weather"
        }
        return "A walk at \(WalkReminder.timeLabel), with the day's weather"
    }

    private var noonDetail: String {
        if noonLead && notificationsDenied {
            return "Notifications are off for Steps."
        }
        return "Who's out walking at \(NoonLead.timeLabel)"
    }

    private var liveSteps: Int? {
        guard !store.usingSample, let day = store.day, Calendar.current.isDateInToday(day.date) else { return nil }
        return day.stats.steps
    }

    private func tryMorningNote() async {
        guard !morningBusy else { return }
        morningBusy = true
        defer { morningBusy = false }
        if let body = await WalkReminder.previewNow() {
            walkPreview = body
            notePreview = body
        } else {
            notificationsDenied = true
            notePreview = "Notifications are off for Steps. Turn them on in Settings, then try again."
        }
    }

    private func tryNoonNote() async {
        guard !noonBusy else { return }
        noonBusy = true
        defer { noonBusy = false }
        if let steps = liveSteps {
            NoonLead.remember(yourSteps: steps)
        }
        if let text = await NoonLead.previewNow() {
            notePreview = text
        } else {
            notificationsDenied = true
            notePreview = "Notifications are off for Steps. Turn them on in Settings, then try again."
        }
    }

    private func shareGoal() async {
        guard account.isSignedIn, let userID = account.userID else { return }
        let days = store.usingSample
            ? []
            : await WeekSteps.fetch(countAll: StepSource.countsAll(), todaySteps: store.day?.stats.steps)
        await friends.publishAccount(
            name: account.name,
            email: account.email,
            userID: userID,
            goal: goal,
            days: days,
            photoData: nil
        )
    }

    private var showCodeButton: some View {
        Button {
            showCode = true
        } label: {
            Label("Show code", systemImage: "qrcode")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }

    private var codeOverlay: some View {
        ZStack {
            Color.black.opacity(0.84)
                .ignoresSafeArea()
                .onTapGesture { showCode = false }
            VStack(spacing: 16) {
                Text("Show this to a friend")
                    .font(.system(size: 22, weight: .semibold))
                    .multilineTextAlignment(.center)
                Text("Have them open Steps and scan this code to add you.")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                if let image = FriendCodeImage.make(friends.code) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                Text(friends.code)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .tracking(4)
                    .contentShape(Rectangle())
                    .onTapGesture { copyCode() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Copies your code")
                Text(copied ? "Copied" : " ")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(copied ? 0.7 : 0))
                Button("Done") { showCode = false }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
            }
            .padding(28)
            .foregroundStyle(.white)
        }
    }

    private func applyPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        crop = CropJob(image: image, title: "Your photo")
    }

    private var proximityToggle: some View {
        HStack(spacing: 12) {
            Text("Add by proximity")
                .font(.system(size: 16, weight: .semibold))
            Spacer(minLength: 12)
            ContrastSwitch(isOn: $addByProximity)
        }
        .onChange(of: addByProximity) { _, on in
            if on {
                beginTap()
            } else {
                tap.stop()
            }
        }
    }

    private var tapHint: some View {
        VStack(spacing: 6) {
            Text(tap.status)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.65))
                .multilineTextAlignment(.center)
        }
    }

    private func copyCode() {
        guard friends.code.count == 6 else { return }
        UIPasteboard.general.string = friends.code
        copied = true
        copyTask?.cancel()
        copyTask = Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func beginTap() {
        guard addByProximity else {
            tap.stop()
            return
        }
        tap.start(
            code: friends.code,
            name: friends.displayName.isEmpty ? friends.code : friends.displayName,
            skip: Set(friends.friends.map(\.id))
        ) { code in
            await friends.addFromNearby(code: code)
        }
    }

    private var addButtons: some View {
        HStack(spacing: 12) {
            Button {
                entering.toggle()
            } label: {
                Label("Enter code", systemImage: "keyboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Button {
                entering = false
                scanning = true
            } label: {
                Label("Scan", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(.black)
        }
        .disabled(friends.friends.count >= FriendStore.friendLimit || busy)
    }

    private var enterRow: some View {
        HStack(spacing: 10) {
            TextField("Code", text: codeText)
                .font(.system(size: 20, weight: .semibold, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onSubmit { Task { await add(typed) } }
            Button("Add") {
                Task { await add(typed) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(.black)
            .disabled(busy || typed.count < 6)
        }
    }

    private var friendList: some View {
        VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("Show friends on widget")
                            .font(.system(size: 16, weight: .semibold))
                        Spacer(minLength: 12)
                        ContrastSwitch(isOn: Bindable(friends).showOnWidget)
                    }
                    proximityToggle
                    if addByProximity {
                        tapHint
                    }
                    if canEditFriendPhotos, !friends.friends.isEmpty {
                        Text("Tap a face to move, crop, and adjust their photo. Everyone in Steps sees it.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    if friends.friends.isEmpty {
                Text("Add up to five people. Their day shows behind yours.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(friends.friends.enumerated()), id: \.element.id) { index, friend in
                    HStack(spacing: 10) {
                        if canEditFriendPhotos {
                            FriendFacePicker(code: friend.id, name: friend.name, saving: savingFriend == friend.id) { image in
                                crop = CropJob(image: image, title: friend.name, friendCode: friend.id, email: account.email)
                            }
                        }
                            Circle()
                                .fill(Palette.friendColor(index))
                                .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(friend.name)
                                .font(.system(size: 16, weight: .semibold))
                            Text("\(friend.steps.formatted()) steps")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.55))
                        }
                        Spacer()
                        Button {
                            friends.remove(code: friend.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.white.opacity(0.7))
                        .accessibilityLabel("Delete \(friend.name)")
                    }
                    .padding(.vertical, 6)
                    .task(id: friend.id) {
                        guard canEditFriendPhotos else { return }
                        await friends.loadMemberPhoto(recordName: friend.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canEditFriendPhotos: Bool {
        FriendStore.canEditFriendPhotos(email: account.email)
    }

    private var codeText: Binding<String> {
        Binding(
            get: { typed },
            set: { newValue in
                let cleaned = newValue.uppercased().filter { !$0.isWhitespace && $0 != "-" }
                typed = String(cleaned.prefix(6))
            }
        )
    }

    private func add(_ raw: String) async {
        busy = true
        let added = await friends.add(code: raw)
        busy = false
        if added {
            typed = ""
            entering = false
        }
    }
}

struct FriendScanner: View {
    var onCode: (String?) -> Void
    var validateCode: (String) -> String? = FriendCode.normalize

    init(onCode: @escaping (String?) -> Void) {
        self.onCode = onCode
    }

    init(onCode: @escaping (String?) -> Void, validateCode: @escaping (String) -> String?) {
        self.onCode = onCode
        self.validateCode = validateCode
    }
    @State private var denied = false
    @State private var allowed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if denied {
                VStack(spacing: 12) {
                    Text("Camera access is off")
                        .font(.system(size: 20, weight: .semibold))
                    Text("Turn on the camera for Steps in Settings to scan a code.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            } else if allowed {
                ScannerPreview(onCode: { onCode($0) }, validateCode: validateCode)
                    .ignoresSafeArea()
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.85), lineWidth: 2)
                    .frame(width: 240, height: 240)
                VStack {
                    Spacer()
                    Text("Point at their code")
                        .font(.system(size: 16, weight: .semibold))
                        .padding(.bottom, 48)
                }
            }
            VStack {
                HStack {
                    Button("Cancel") { onCode(nil) }
                        .font(.system(size: 17, weight: .semibold))
                        .padding(20)
                    Spacer()
                }
                Spacer()
            }
        }
        .foregroundStyle(.white)
        .task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            if status == .authorized {
                allowed = true
            } else if status == .notDetermined {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                allowed = granted
                denied = !granted
            } else {
                denied = true
            }
        }
    }
}

private struct ScannerPreview: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var validateCode: (String) -> String?

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController(validateCode: validateCode)
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.onCode = onCode
    }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "steps.scanner")
    private var preview: AVCaptureVideoPreviewLayer?
    private var found = false
    private let validateCode: (String) -> String?

    init(validateCode: @escaping (String) -> String?) {
        self.validateCode = validateCode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        validateCode = FriendCode.normalize
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        sessionQueue.async { [weak self] in
            self?.configureSession()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func configureSession() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()
        session.startRunning()
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !found,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue,
              let code = validateCode(value) else { return }
        found = true
        onCode?(code)
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }
}

private struct ContrastSwitch: UIViewRepresentable {
    @Binding var isOn: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UISwitch {
        let control = UISwitch()
        control.onTintColor = .white
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISwitch, context: Context) {
        context.coordinator.parent = self
        if control.isOn != isOn {
            control.setOn(isOn, animated: true)
        }
        control.onTintColor = .white
        control.thumbTintColor = isOn ? .black : .white
    }

    final class Coordinator: NSObject {
        var parent: ContrastSwitch

        init(_ parent: ContrastSwitch) {
            self.parent = parent
        }

        @objc func changed(_ sender: UISwitch) {
            parent.isOn = sender.isOn
            sender.thumbTintColor = sender.isOn ? .black : .white
        }
    }
}

private struct FriendFacePicker: View {
    @Environment(FriendStore.self) private var friends
    var code: String
    var name: String
    var saving: Bool
    var onPicked: (UIImage) -> Void
    @State private var item: PhotosPickerItem?

    var body: some View {
        let photo = friends.memberPhotos[code]
        PhotosPicker(selection: $item, matching: .images) {
            FaceAvatar(image: photo, name: name, size: 36)
        }
        .buttonStyle(.plain)
        .disabled(saving)
        .opacity(saving ? 0.45 : 1)
        .accessibilityLabel("Photo for \(name)")
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            Task { await apply(picked) }
        }
    }

    private func apply(_ picked: PhotosPickerItem) async {
        defer { item = nil }
        guard let data = try? await picked.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        onPicked(image)
    }
}

private struct GoalEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool
    var onSave: (Int) -> Void

    init(goal: Int, onSave: @escaping (Int) -> Void) {
        _text = State(initialValue: String(goal))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextField("20000", text: $text)
                    .keyboardType(.numberPad)
                    .font(.system(size: 48, weight: .thin))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onChange(of: text) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(6))
                        if digits != newValue { text = digits }
                    }
                Text("steps a day")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .navigationTitle("Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .tint(.white)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if let value = Int(text), value > 0 {
                            onSave(value)
                        }
                        dismiss()
                    }
                    .tint(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .onAppear { focused = true }
    }
}
