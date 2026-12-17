import SwiftUI

/// Une voie verticale de table de mixage.
struct VerticalFader: View {
    @Binding var value: Float

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(.quaternary).frame(width: 4)
                Capsule().fill(Theme.accent).frame(width: 4, height: height * CGFloat(value))
                RoundedRectangle(cornerRadius: 3)
                    .fill(.background.secondary)
                    .shadow(radius: 1)
                    .frame(width: 26, height: 12)
                    .offset(y: -(height - 12) * CGFloat(value))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = Float(min(max(1 - (drag.location.y - 6) / (height - 12), 0), 1))
            })
        }
        .frame(width: 30, height: 110)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int((value * 100).rounded())) %"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, 0)
            @unknown default: break
            }
        }
    }
}

/// Un bouton à tenir appuyé : `action(true)` à l'appui, `action(false)` au relâchement.
struct HoldButton<Content: View>: View {
    let help: LocalizedStringKey
    @ViewBuilder let content: Content
    let action: (Bool) -> Void
    @State private var isPressed = false

    var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: 5).fill(isPressed ? Theme.accent.opacity(0.3) : Color.secondary.opacity(0.12)))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !isPressed {
                        isPressed = true
                        action(true)
                    }
                }
                .onEnded { _ in
                    isPressed = false
                    action(false)
                })
            .help(help)
            .accessibilityAddTraits(.isButton)
    }
}

/// Le crossfader : une ligne grise, colorée seulement du milieu jusqu'au bouton.
struct Crossfader: View {
    @Binding var value: Float

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, knob: CGFloat = 14
            let travel = width - knob
            let x = knob / 2 + travel * CGFloat((value + 1) / 2)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 4)
                Capsule().fill(Theme.accent)
                    .frame(width: abs(x - width / 2), height: 4)
                    .offset(x: min(x, width / 2))
                Rectangle().fill(.secondary).frame(width: 1, height: 10).offset(x: width / 2)
                RoundedRectangle(cornerRadius: 3)
                    .fill(.background.secondary)
                    .shadow(radius: 1)
                    .frame(width: knob, height: 22)
                    .offset(x: x - knob / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let position = (drag.location.x - knob / 2) / travel
                value = Float(min(max(position * 2 - 1, -1), 1))
            })
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel(Text("Crossfader"))
        .accessibilityValue(Text(value == 0 ? "Milieu" : value < 0 ? "Vers A" : "Vers B"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.1, 1)
            case .decrement: value = max(value - 0.1, -1)
            @unknown default: break
            }
        }
    }
}
