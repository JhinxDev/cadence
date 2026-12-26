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
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("message.bar")
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.s)
                .transition(.opacity)
                .id(message.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.messages.current?.id)
    }
}

extension View {
    /// For screens without a tab bar: messages show on top of their content.
    func messageHost() -> some View {
        overlay(alignment: .bottom) { MessageBar() }
    }

    /// For the screens that can be on top: the root, Now Playing, the queue and lyrics. The one on
    /// top shows sheets and questions, and messages unless its pages do that themselves.
    func appLayer(showsMessages: Bool = true) -> some View {
        modifier(AppLayer(showsMessages: showsMessages))
    }
}

private struct AppLayer: ViewModifier {
    let showsMessages: Bool
    @Environment(AppModel.self) private var app
    @State private var id = UUID()

    private var isTop: Bool { app.router.layers.last == id }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if showsMessages { MessageBar() }
            }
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
