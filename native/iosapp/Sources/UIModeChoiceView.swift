import SwiftUI

/// Shown once, the first time the app opens: the native app (the default) or the web version of RoonSage.
/// The choice is kept in `roonsage_ui_mode`; the web version has a button to come back.
struct UIModeChoiceView: View {
    @AppStorage("roonsage_ui_mode") private var uiMode = "native"
    @AppStorage("roonsage_ui_choice_seen") private var choiceSeen = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("choice.title")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("choice.subtitle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                uiMode = "native"
                choiceSeen = true
            } label: {
                Text("choice.native").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button {
                uiMode = "webapp"
                choiceSeen = true
            } label: {
                Text("choice.web").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            Text("choice.footer")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(28)
        .interactiveDismissDisabled()
    }
}
