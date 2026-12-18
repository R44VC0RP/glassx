import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .launching: Color.clear
            case .signedOut: LoginView()
            case .signedIn: MainView()
            }
        }
        .tint(.xBlue)
        .preferredColorScheme(.dark)
        .modifier(DebugAppearActive())
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.appDidResignActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.appDidBecomeActive()
        }
        #if DEBUG
        .onAppear {
            // `--window-width N`: screenshot narrow layouts.
            let args = CommandLine.arguments
            // `--simulate-keys "jjjo⎋"`: deliver real key events to the window (⎋ = Escape, | = 1.5s pause).
            if let i = args.firstIndex(of: "--simulate-keys"), let keys = args[safe: i + 1] {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(6))
                    for character in keys {
                        if character == "|" { try? await Task.sleep(for: .seconds(1.5)); continue }
                        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
                        let isEscape = character == "⎋"
                        let text = isEscape ? "\u{1b}" : String(character)
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil, characters: text,
                                                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: isEscape ? 53 : 0) {
                                window.sendEvent(event)
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(keys.count > 12 ? 30 : 700))
                    }
                }
            }
            let width = args.firstIndex(of: "--window-width").flatMap { args[safe: $0 + 1] }.flatMap(Double.init)
            let height = args.firstIndex(of: "--window-height").flatMap { args[safe: $0 + 1] }.flatMap(Double.init)
            if width != nil || height != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    for window in NSApp.windows where window.isVisible && window.canBecomeMain {
                        var frame = window.frame
                        let top = frame.maxY
                        if let width { frame.size.width = width }
                        if let height { frame.size.height = height; frame.origin.y = top - height }
                        window.setFrame(frame, display: true)
                    }
                }
            }
        }
        #endif
        .containerBackground(Color.black, for: .window)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "glassx" else { return .systemAction }
            switch url.host() {
            case "user": model.open(.user(url.lastPathComponent))
            case "search":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
                model.open(.search(query))
            default: break
            }
            return .handled
        })
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    /// Window width; below this the switcher drops its titles so the toolbar never overflows.
    @State private var windowWidth: CGFloat = 1200
    private var compactNavigation: Bool { windowWidth < 960 }

    var body: some View {
        @Bindable var model = model
        let path = model.paths[model.section] ?? []
        SlidingStack(path: path, swipeEnabled: model.compose == nil && model.confirmDelete == nil) {
            root(for: model.section)
        } goBack: { [section = model.section] in
            guard model.section == section, model.paths[section] == path, !path.isEmpty,
                  model.compose == nil, model.confirmDelete == nil else { return }
            model.paths[section]?.removeLast()
        }
        .id(model.section)
        .toolbar {
            if !path.isEmpty {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.backward") { model.paths[model.section]?.removeLast() }
                }
            }
            ToolbarItem(placement: .principal) { SectionSwitcher(showTitles: !compactNavigation) }
                .sharedBackgroundVisibility(.hidden)
            sharedToolbar
        }
        .toolbar(removing: .title)
        .onKeyPress(.escape) {
            guard !(model.paths[model.section] ?? []).isEmpty else { return .ignored }
            model.paths[model.section]?.removeLast()
            return .handled
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .overlay(alignment: .top) {
            if let banner = model.banner {
                GlassBanner(text: banner, systemImage: model.bannerSymbol) { withAnimation { model.banner = nil } }
                    .padding(.top, 52)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: banner) {
                        try? await Task.sleep(for: .seconds(6))
                        withAnimation { model.banner = nil }
                    }
            }
        }
        .animation(.smooth, value: model.banner)
        .confirmationDialog("Delete post?", isPresented: Binding(get: { model.confirmDelete != nil }, set: { if !$0 { model.confirmDelete = nil } }),
                            presenting: model.confirmDelete) { tweet in
            Button("Delete", role: .destructive) { model.delete(tweet) }
        } message: { _ in
            Text("This can't be undone, and it will be removed from your profile, the timelines of anyone following you, and search results.")
        }
        .overlay {
            if let target = model.compose {
                ComposerOverlay(target: target).id(target.id)
            }
        }
    }

    @ViewBuilder private func root(for section: Section) -> some View {
        switch section {
        case .home: HomeView()
        case .search: ExploreView()
        case .notifications: NotificationsView()
        case .bookmarks: BookmarksView()
        case .profile:
            if let viewer = model.viewer { ProfileView(screenName: viewer.screenName) } else { ProgressView() }
        }
    }

    @ToolbarContentBuilder private var sharedToolbar: some ToolbarContent {
        if !model.scheduler.queue.isEmpty {
            ToolbarItem(placement: .primaryAction) { QueueToolbarButton() }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Refresh", systemImage: "arrow.clockwise") { model.refreshToken = UUID() }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("New Post", systemImage: "square.and.pencil") { model.compose = ComposeTarget() }
                .buttonStyle(.glassProminent)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) { AccountMenu() }
    }
}

private struct SlidingStack<Root: View>: View {
    let path: [Route]
    let swipeEnabled: Bool
    @ViewBuilder let root: () -> Root
    let goBack: () -> Void
    @State private var progress: CGFloat = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                pane(root(), depth: 0, width: geometry.size.width)
                ForEach(path.enumerated(), id: \.offset) { index, route in
                    pane(RouteView(route: route).id(route), depth: index + 1, width: geometry.size.width)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: path)
            .overlay {
                if swipeEnabled && !path.isEmpty {
                    SwipeMonitor(progress: $progress) {
                        // AppKit has already animated the pane offscreen.
                        var transaction = Transaction()
                        transaction.disablesAnimations = progress > 0
                        withTransaction(transaction) {
                            progress = 0
                            goBack()
                        }
                    }
                    .id(path)
                    .allowsHitTesting(false)
                    .onDisappear { progress = 0 }
                }
            }
        }
        .background(Color.black)
    }

    private func pane(_ content: some View, depth: Int, width: CGFloat) -> some View {
        let distance = path.count - depth
        let front = distance == 0
        let offset = front ? progress : -0.25 * (1 - progress)
        return content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .environment(\.scenePhase, front ? phase : .background)
            .disabled(!front)
            .allowsHitTesting(front && progress == 0)
            .accessibilityHidden(!front)
            .overlay(Color.black.opacity(front ? 0 : 0.25 * (1 - progress)).allowsHitTesting(false))
            .offset(x: reduceMotion ? 0 : offset * width)
            .opacity(distance > 1 ? 0 : reduceMotion && front ? 1 - progress : 1)
            .zIndex(Double(depth))
    }
}

private struct SwipeMonitor: NSViewRepresentable {
    @Binding var progress: CGFloat
    let goBack: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let direction: CGFloat = context.environment.layoutDirection == .leftToRight ? 1 : -1
        var pending = false
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak view] event in
            guard let view, let window = view.window, event.window === window, window.isKeyWindow,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return event }
            if event.type == .swipe {
                guard event.deltaX * direction > 0 else { return event }
                goBack()
                return nil
            }

            // Decide once per gesture so a vertical scroll can't turn into Back.
            if event.phase == .began { pending = true }
            guard pending, event.phase == .began || event.phase == .changed,
                  NSEvent.isSwipeTrackingFromScrollEventsEnabled else { return event }
            let x = event.scrollingDeltaX, y = event.scrollingDeltaY
            guard x != 0 || y != 0 else { return event }
            pending = false
            guard x * direction > 2 * abs(y) else { return event }
            event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                                  dampenAmountThresholdMin: min(0, direction), max: max(0, direction)) { [weak view] amount, _, complete, stop in
                guard view?.window?.isKeyWindow == true else {
                    stop.pointee = true
                    progress = 0
                    return
                }
                if complete && amount == direction { goBack() }
                else { progress = complete ? 0 : amount * direction }
            }
            return nil
        }
        return view
    }

    final class Coordinator { var monitor: Any? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Top-level navigation: one Liquid Glass capsule with icon + title segments and a sliding selection.
/// Shows icons only when the window is narrow.
private struct SectionSwitcher: View {
    var showTitles: Bool
    @Environment(AppModel.self) private var model
    @Namespace private var selection

    var body: some View {
        segments(showTitles: showTitles)
            .animation(.smooth(duration: 0.3), value: showTitles)
    }

    private func segments(showTitles: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Section.allCases) { section in
                SectionSegment(section: section, isSelected: model.section == section, showTitle: showTitles, namespace: selection) {
                    withAnimation(.bouncy(duration: 0.35)) { model.section = section }
                }
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct SectionSegment: View {
    var section: Section
    var isSelected: Bool
    var showTitle: Bool
    var namespace: Namespace.ID
    var action: () -> Void
    @AppStorage("homeShowsFollowing") private var following = false
    @AppStorage("notificationsTab") private var notificationsTab = "all"
    @AppStorage("searchLatest") private var searchLatest = false
    @State private var hovering = false

    /// While a section is active, its segment doubles as that section's view switch
    /// (For You / Following, All / Priority / Mentions, Top / Latest).
    private var isHomeMenu: Bool { isSelected && [.home, .notifications, .search].contains(section) }

    var body: some View {
        Group {
            if isHomeMenu {
                Menu {
                    switch section {
                    case .home:
                        Picker("Timeline", selection: $following.animation(.smooth)) {
                            Label("For You", systemImage: "sparkles").tag(false)
                            Label("Following", systemImage: "person.2").tag(true)
                        }
                        .pickerStyle(.inline)
                    case .notifications:
                        Picker("Notifications", selection: $notificationsTab.animation(.smooth)) {
                            Label("All", systemImage: "bell").tag("all")
                            Label("Priority", systemImage: "star").tag("priority")
                            Label("Mentions", systemImage: "at").tag("mentions")
                        }
                        .pickerStyle(.inline)
                    default:
                        Picker("Search results", selection: $searchLatest.animation(.smooth)) {
                            Label("Top", systemImage: "flame").tag(false)
                            Label("Latest", systemImage: "clock").tag(true)
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    label
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
            } else {
                Button(action: action) { label }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(isHomeMenu ? menuHelp : section.title)
        .accessibilityLabel(isHomeMenu ? "Home, \(title)" : section.title)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private var title: String {
        guard isHomeMenu else { return section.title }
        switch section {
        case .home: return following ? "Following" : "For You"
        case .notifications:
            switch notificationsTab {
            case "priority": return "Priority"
            case "mentions": return "Mentions"
            default: return "Notifications"
            }
        default: return searchLatest ? "Explore · Latest" : "Explore · Top"
        }
    }

    private var menuHelp: String {
        switch section {
        case .home: "Switch between For You and Following"
        case .notifications: "Show all notifications, priority ones, or mentions"
        default: "Sort search results by Top or Latest"
        }
    }

    private var label: some View {
        HStack(spacing: 7) {
            Image(systemName: isSelected ? section.selectedSymbol : section.symbol)
                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18)
            if showTitle {
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .contentTransition(.interpolate)
                    .fixedSize()
            }
            if isHomeMenu {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.7)
            }
        }
        .foregroundStyle(isSelected ? Color.white : (hovering ? Color.white.opacity(0.9) : Color.xGray))
        .padding(.horizontal, showTitle ? 14 : 12)
        .frame(height: 30)
        .background {
            if isSelected {
                Capsule().fill(.white.opacity(hovering && isHomeMenu ? 0.18 : 0.14))
                    .matchedGeometryEffect(id: "selection", in: namespace)
            } else if hovering {
                Capsule().fill(.white.opacity(0.06))
            }
        }
        .contentShape(Capsule())
        .animation(.smooth(duration: 0.25), value: following)
    }
}

/// The signed-in account, as a toolbar menu.
private struct AccountMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            if let viewer = model.viewer {
                SwiftUI.Section("\(viewer.name) · @\(viewer.screenName)") {
                    Button("View Profile", systemImage: "person") { model.section = .profile }
                    Button("Open on x.com", systemImage: "safari") {
                        NSWorkspace.shared.open(URL(string: "https://x.com/\(viewer.screenName)")!)
                    }
                }
            }
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { model.signOut() }
        } label: {
            Avatar(user: model.viewer, size: 24)
        }
        .menuIndicator(.hidden)
        .help("Account")
        .accessibilityLabel("Account")
    }
}

/// Debug-only `--appear-active`: render as the focused window (for recordings made while another
/// app has focus).
private struct DebugAppearActive: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if CommandLine.arguments.contains("--appear-active") {
            content
                .environment(\.appearsActive, true)
                .environment(\.controlActiveState, .key)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
