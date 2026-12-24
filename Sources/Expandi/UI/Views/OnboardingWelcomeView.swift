import SwiftUI

public struct OnboardingWelcomeView: View {
    let onChooseStarterPack: () -> Void
    let onChooseEmpty: () -> Void
    /// Set when there already is a library: leaves everything as it is.
    let onKeepLibrary: (() -> Void)?
    
    /// What to do once the user agrees to replace the existing library.
    @State private var pendingReplacement: (() -> Void)? = nil
    @State private var hoveredCard: Int? = nil
    @ObservedObject private var store = SnippetStore.shared
    
    public init(
        onChooseStarterPack: @escaping () -> Void,
        onChooseEmpty: @escaping () -> Void,
        onKeepLibrary: (() -> Void)? = nil
    ) {
        self.onKeepLibrary = onKeepLibrary
        self.onChooseStarterPack = onChooseStarterPack
        self.onChooseEmpty = onChooseEmpty
    }
    
    public var body: some View {
        VStack(spacing: 24) {
            // Header
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.blue.opacity(0.8), Color.purple.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 64, height: 64)
                    
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                }
                .shadow(color: Color.blue.opacity(0.3), radius: 8, x: 0, y: 4)
                
                Text("Welcome to Expandi")
                    .font(.system(size: 24, weight: .bold))
                
                Text("Effortless text expansion and snippet management for macOS.\nHow would you like to set up your library?")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
            
            // Cards Grid
            HStack(spacing: 16) {
                // Option 1: Starter Pack (Recommended)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "sparkles")
                            .font(.system(size: 20))
                            .foregroundStyle(.blue)
                        Spacer()
                        Text("Recommended")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                    
                    Text("Sample Snippets")
                        .font(.system(size: 15, weight: .semibold))
                    
                    Text("Pre-loaded with ready-to-use snippets for dates & times, email templates, code macros, emojis, and dynamic fill-in forms.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    Spacer()
                    
                    Button {
                        choose(onChooseStarterPack)
                    } label: {
                        HStack {
                            Spacer()
                            Text("Use Sample Snippets")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(hoveredCard == 1 ? 0.1 : 0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.blue.opacity(hoveredCard == 1 ? 0.5 : 0.2), lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .onHover { isHovered in
                    hoveredCard = isHovered ? 1 : nil
                }
                
                // Option 2: Start Empty
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "square.dashed")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Clean Slate")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12))
                            .foregroundStyle(.secondary)
                            .clipShape(Capsule())
                    }
                    
                    Text("Start Empty")
                        .font(.system(size: 15, weight: .semibold))
                    
                    Text("Start with zero snippets and a clean workspace. Perfect if you prefer to build your own or import an existing CSV / JSON collection.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    Spacer()
                    
                    Button {
                        choose(onChooseEmpty)
                    } label: {
                        HStack {
                            Spacer()
                            Text("Start Empty")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(hoveredCard == 2 ? 0.1 : 0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(hoveredCard == 2 ? 0.4 : 0.2), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .onHover { isHovered in
                    hoveredCard = isHovered ? 2 : nil
                }
            }
            .frame(height: 200)
            
            Toggle("Open Expandi automatically when I log in", isOn: Binding(
                get: { store.settings.launchAtLogin },
                set: { newValue in
                    store.settings.launchAtLogin = newValue
                    store.saveSettings()
                    LaunchAtLoginManager.shared.setEnabled(newValue)
                }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            
            if let onKeepLibrary {
                Button("Keep My Current Library", action: onKeepLibrary)
                    .keyboardShortcut(.cancelAction)
            }
            
            // Footer Info
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                Text("You can change your starter library or restore factory defaults anytime in Preferences > Advanced.")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .padding(.bottom, 6)
        }
        .padding(28)
        .frame(width: 580, height: onKeepLibrary == nil ? 505 : 550)
        .alert("Replace your current library?", isPresented: Binding(
            get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }
        )) {
            Button("Cancel", role: .cancel) {}
            Button("Replace", role: .destructive) { [pendingReplacement] in pendingReplacement?() }
        } message: {
            Text("Your snippets and groups will be removed. A copy is saved first, and you can restore it in Preferences > Advanced.")
        }
    }
    
    private func choose(_ action: @escaping () -> Void) {
        if onKeepLibrary == nil { action() } else { pendingReplacement = action }
    }
}
