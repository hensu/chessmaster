// Chessmaster — GPL-3.0-or-later
import SwiftUI
import BoardUI
import ChessDomain
import SupabaseSync

/// Paid: a picture of any board in, the best move out (or every move that is
/// equally strong). The player checks the board in between, because photos
/// get misread. The Scan tab: opening it goes straight to the camera.
struct ScanScreen: View {
    @Environment(DependencyContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ScanViewModel()
    @State private var showPaywall = false
    @State private var paywallSource = "board_scan"
    @State private var showCamera = false
    /// Where the player came from; closing the camera goes back there.
    @State private var cameFrom = AppTab.play
    @State private var gotPhoto = false
    /// A free player's photo, read as soon as they have a plan.
    @State private var waiting: (image: UIImage, source: String)?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if model.setup != nil {
                    board
                } else {
                    reading
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Scan Your Board")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("BoardScan")
        .toolbar {
            if model.setup != nil || model.photo != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.discard()
                        openCamera()
                    } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Discard scan")
                }
            }
            if model.setup != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showCamera = true } label: { Image(systemName: "camera") }
                    .accessibilityLabel("New photo")
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: cameraClosed) {
            BoardCameraScreen { image, source in
                gotPhoto = true
                if let image, !container.entitlements.isPremium { waiting = (image, source) } else { model.read(image, source: source) }
            }
        }
        .sheet(isPresented: $showPaywall, onDismiss: paywallClosed) {
            AppPaywall(source: paywallSource)
        }
        .onAppear {
            model.attach(container)
            #if DEBUG
            // --preview-scan=<FEN placement>: a read board without the backend;
            // --preview-scan-photo=<path>: the picture shown next to it.
            if model.setup == nil, let scan = ScanViewModel.preview() {
                model.load(scan)
                if let path = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--preview-scan-photo=") }) {
                    model.previewPhoto(path: String(path.dropFirst("--preview-scan-photo=".count)))
                }
            }
            #endif
        }
        .onChange(of: router.selectedTab, initial: true) { old, tab in
            guard tab == .scan else { return }
            if old != .scan { cameFrom = old }
            model.attach(container)
            model.track("opened", ["source": "tab"])
            openCamera()
        }
        .onDisappear {
            // The camera covers this screen too; only leaving it stops the work.
            if !showCamera { model.stop() }
        }
    }

    /// Straight to the camera, unless a board is already on screen. Free
    /// players too: the upgrade sheet comes when they have a photo.
    private func openCamera() {
        guard model.setup == nil, !model.reading else { return }
        showCamera = true
    }

    private func cameraClosed() {
        if waiting != nil { upgrade("board_scan") } else if !gotPhoto { leave() }
        gotPhoto = false
    }

    private func paywallClosed() {
        guard let photo = waiting else { return }
        waiting = nil
        if container.entitlements.isPremium { model.read(photo.image, source: photo.source) } else { leave() }
    }

    /// Without a board there is nothing to see here.
    private func leave() {
        if router.selectedTab == .scan, model.setup == nil { router.selectedTab = cameFrom }
    }

    // MARK: - Reading the photo

    private var reading: some View {
        VStack(spacing: 18) {
            if let photo = model.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if model.reading {
                ProgressView("Reading the board…")
                    .padding(.vertical, 12)
                speedNudge
            } else if let message = model.message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                if model.limitReached {
                    Button { upgrade("board_scan_limit") } label: {
                        Label("Upgrade to Diamond", systemImage: "crown.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                Button { showCamera = true } label: {
                    Label("Scan a board", systemImage: "camera.fill").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("scanStart")
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.large)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
    }

    private func upgrade(_ source: String) {
        paywallSource = source
        showPaywall = true
    }

    /// Platinum reads on the normal lane; Diamond's first 100 a month are fast.
    @ViewBuilder
    private var speedNudge: some View {
        if container.entitlements.plan == .platinum {
            Button {
                model.track("speed_tapped")
                upgrade("board_scan_speed")
            } label: {
                Label("Get 2× faster scans with Diamond", systemImage: "bolt.fill")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .tint(.blue)
            .accessibilityIdentifier("scanSpeed")
        }
    }

    // MARK: - The board

    @ViewBuilder
    private var board: some View {
        @Bindable var model = model
        if model.suggestions.isEmpty {
            HStack(spacing: 12) {
                if let photo = model.photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                if let problem = model.problemText {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                } else {
                    Text("Does this match your board? Tap a square to fix it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }

        if model.colorsOff {
            Label("Board looks a quarter turn off. Next time, put a light square at each player's bottom right. Photo from the side? Tap Turn board.", systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        BoardView(
            pieces: model.setup?.boardPieces ?? [],
            orientation: model.orientation,
            arrows: model.arrows,
            interactive: false
        )
        .overlay { squarePicker }

        if !model.suggestions.isEmpty { result }

        if model.selected != nil {
            palette
        } else {
            choice("To move", selection: $model.sideToMove)
            choice("Photo taken from", selection: $model.bottomSide)
            Button { model.turnBoard() } label: {
                Label("Turn board", systemImage: "rotate.right")
                    .font(.subheadline.weight(.medium))
            }
            .tint(.green)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("scanTurn")
        }
        speedNudge
        if let remaining = model.remaining, remaining <= 25 {
            Text("\(remaining) \(remaining == 1 ? "scan" : "scans") left this month")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let message = model.message {
            Text(message).font(.headline)
        }

        if model.suggestions.isEmpty {
            Button {
                model.findBestMove()
            } label: {
                Group {
                    if model.thinking {
                        ProgressView()
                    } else {
                        Text(model.findTitle).font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.large)
            .disabled(model.thinking || model.problemText != nil)
            .accessibilityIdentifier("scanFindMove")
        }
    }

    private func choice(_ title: String, selection: Binding<Piece.Color>) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
            Picker(title, selection: selection) {
                Text("White").tag(Piece.Color.white)
                Text("Black").tag(Piece.Color.black)
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
        }
    }

    private var squarePicker: some View {
        GeometryReader { proxy in
            let size = proxy.size.width / 8
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                if let selected = model.selected {
                    let rect = SquareGeometry.rect(of: selected, squareSize: size, orientation: model.orientation)
                    Rectangle()
                        .strokeBorder(.green, lineWidth: 3)
                        .frame(width: size, height: size)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                let square = SquareGeometry.square(at: tap.location, squareSize: size, orientation: model.orientation)
                model.selected = square == model.selected ? nil : square
            })
        }
    }

    /// What should be on the selected square.
    private var palette: some View {
        VStack(spacing: 8) {
            ForEach(Piece.Color.allCases, id: \.self) { color in
                HStack(spacing: 6) {
                    ForEach([Piece.Kind.king, .queen, .rook, .bishop, .knight, .pawn], id: \.self) { kind in
                        Button {
                            model.setSelected(to: .init(kind, color))
                        } label: {
                            pieceImage(kind: kind, color: color)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(BoardTheme.brown.darkSquare, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityLabel("Put \(ScanViewModel.name(color)) \(ScanViewModel.name(kind))")
                    }
                }
            }
            HStack {
                Button("Empty square", systemImage: "xmark") { model.setSelected(to: nil) }
                Spacer()
                Button("Cancel") { model.selected = nil }
            }
            .font(.subheadline)
        }
        .buttonStyle(.plain)
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.suggestions.count == 1 ? "Best move" : "\(model.suggestions.count) equally strong moves")
                .font(.headline)
            ForEach(model.suggestions) { move in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Text(move.san)
                            .font(.title2.bold())
                            .foregroundStyle(.green)
                            .frame(minWidth: 70, alignment: .leading)
                        Text(move.detail).font(.subheadline)
                    }
                    if let reason = move.reason { Text(reason).font(.subheadline) }
                    if let reply = move.reply {
                        Label(reply, systemImage: "ellipsis")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let evaluation = model.evaluation {
                Text(evaluation).font(.subheadline).foregroundStyle(.secondary)
            }
            if model.suggestions.contains(where: \.isCastling) {
                Text("Castling only works if the king and that rook haven't moved yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(spacing: 10) {
                Text(model.liked == nil ? "Was this helpful?" : "Thanks for the feedback!")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                HStack(spacing: 36) {
                    thumb(up: true)
                    thumb(up: false)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .animation(.spring(response: 0.35, dampingFraction: 0.5), value: model.liked)
            .sensoryFeedback(.success, trigger: model.liked) { _, new in new != nil }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scanResult")
    }

    /// The chosen thumb fills, bounces and grows; the other one fades back.
    private func thumb(up: Bool) -> some View {
        let chosen = model.liked == up
        let name = up ? "hand.thumbsup" : "hand.thumbsdown"
        return Button { model.rate(up) } label: {
            Image(systemName: chosen ? name + ".fill" : name)
                .font(.system(size: 34))
                .foregroundStyle(up ? Color.green : .red)
                .symbolEffect(.bounce, value: chosen)
                .scaleEffect(chosen && !reduceMotion ? 1.25 : 1)
                .rotationEffect(.degrees(chosen && !reduceMotion ? (up ? -12 : 12) : 0))
                .frame(width: 64, height: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(model.liked == !up ? 0.25 : 1)
        .allowsHitTesting(model.liked == nil)
        .accessibilityLabel(up ? "Thumbs up" : "Thumbs down")
        .accessibilityIdentifier(up ? "scanThumbUp" : "scanThumbDown")
    }
}
