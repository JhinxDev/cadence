import CadenceCore
import SwiftUI

/// The short message with its Undo.
struct MessageBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            if let message = app.messages.current {
                HStack(spacing: Theme.Space.m) {
                    Text(message.text)
                        .font(.subheadline)
                        .foregroundStyle(message.isError ? Theme.danger : Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if message.undo != nil {
                        Button("Undo") { app.messages.undo() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accentInk)
                            .frame(minWidth: 44, minHeight: 32)
                            .accessibilityIdentifier("message.undo")
                    }
                }
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.s)
                .frame(minHeight: 48)
                .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.large))
                .padding(.horizontal, Theme.Space.l)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("message.bar")
                .id(message.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.messages.current?.id)
    }
}

extension View {
    /// For sheets that open nothing further: messages show on top of them too.
    func messageHost(bottom: CGFloat = Theme.Space.s) -> some View {
        overlay(alignment: .bottom) {
            MessageBar().padding(.bottom, bottom)
        }
    }

    /// For the screens that can be on top: the root, Now Playing, the queue and lyrics. The one on
    /// top shows messages, sheets and questions.
    func appLayer(messageBottom: CGFloat = Theme.Space.s) -> some View {
        modifier(AppLayer(messageBottom: messageBottom))
    }
}

private struct AppLayer: ViewModifier {
    let messageBottom: CGFloat
    @Environment(AppModel.self) private var app
    @State private var id = UUID()

    private var isTop: Bool { app.router.layers.last == id }

    func body(content: Content) -> some View {
        content
            .messageHost(bottom: messageBottom)
            .sheet(item: Binding(
                get: { isTop ? app.router.sheet : nil },
                set: { if isTop { app.router.sheet = $0 } }
            )) { sheet in
                switch sheet {
                case .addToPlaylist(let tracks):
                    AddToPlaylistView(tracks: tracks)
                        .messageHost()
                        .environment(app)
                }
            }
            .alert(
                app.router.confirmation?.title ?? "",
                isPresented: Binding(
                    get: { isTop && app.router.confirmation != nil },
                    set: { if !$0 && isTop { app.router.confirmation = nil } }
                ),
                presenting: app.router.confirmation
            ) { confirmation in
                Button(confirmation.button, role: .destructive) { confirmation.action() }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
            .onAppear {
                if !app.router.layers.contains(id) { app.router.layers.append(id) }
            }
            .onDisappear { app.router.layers.removeAll { $0 == id } }
    }
}
