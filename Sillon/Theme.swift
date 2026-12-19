import AppKit
import CoreText
import SwiftUI

/// Le thème choisi dans Réglages → Apparence. Il est lu au lancement : en changer demande de relancer Sillon.
enum AppTheme: String, CaseIterable {
    /// Sombre et sobre, dans l'esprit d'Ableton : le thème par défaut.
    case studio
    /// Le bonus rétro : l'écran bleu d'un PC sous DOS, en caractères de terminal.
    case textMode
    /// Les couleurs de macOS, claires ou sombres selon le réglage du Mac.
    case classic

    static let key = "theme"
    /// Le thème de ce lancement.
    static let current = stored
    /// Le thème choisi, qui peut différer de celui de ce lancement tant que Sillon n'a pas été relancé.
    static var stored: AppTheme { AppTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .studio }

    var title: String {
        switch self {
        case .studio: String(localized: "Studio (sombre)")
        case .textMode: String(localized: "Mode texte (rétro)")
        case .classic: String(localized: "Classique (comme macOS)")
        }
    }
}

/// Les couleurs d'un thème maison (Studio ou Mode texte). Classique n'en a pas : il prend celles de macOS.
/// Tous les textes passent 4,5:1 sur leur fond (mesuré le 2026-12-14).
private struct Palette {
    /// Barre d'outils de la fenêtre.
    var chrome: Int
    /// Colonne de gauche et colonne Artistes / Genres.
    var panel: Int
    /// Fond des listes, une ligne sur deux.
    var surface: Int
    var alternateRow: Int
    /// Lecteur, bandeaux, barre d'état.
    var bar: Int
    /// Titres des colonnes du tableau.
    var tableHeader: Int
    var line: Int
    var selection: Int
    var inactiveSelection: Int
    /// Le texte d'une ligne choisie, quand la sélection est trop claire pour le texte habituel.
    var selectionText: Int?
    var ink: Int, ink2: Int, ink3: Int
    /// Les titres de sections et de colonnes.
    var titleInk: Int
    /// La couleur des repères vivants : morceau joué, forme d'onde, boutons allumés.
    var accent: Int
    /// Les commandes du système (menus déroulants, boutons radio, curseurs). Claire : sur macOS 26, un menu
    /// déroulant d'une fenêtre au premier plan prend cette teinte pour son texte, et une teinte sombre le
    /// faisait paraître désactivé. Pas la couleur vive : il la veut pour les sélections, pas pour les boutons.
    var controlTint: Int
    var waiting: Int
    var waveformRemaining: Int
    /// La barre d'état en bas de la fenêtre, quand elle a sa propre couleur.
    var statusBackground: Int?
    var statusText: Int?
    /// Les boutons : au repos, survolé, enfoncé, et leur texte.
    var button: Int, buttonHover: Int, buttonPressed: Int, buttonBorder: Int, buttonText: Int
    /// Le bouton par défaut (Entrée), et un bouton allumé (Sync) : le fond, le survol, le texte.
    var prominent: Int, prominentHover: Int, prominentText: Int
    /// Un bouton désactivé : fond et texte éteints.
    var buttonDisabled: Int, buttonDisabledText: Int
    /// Les icônes de la colonne de gauche.
    var sidebarIcon: Int
    /// L'arrondi des boutons : franc en Mode texte, comme les cadres du DOS.
    var buttonRadius: CGFloat

    /// Studio : des gris neutres, et l'ambre pour ce qui est vivant ou choisi (icônes de gauche, sélections).
    static let studio = Palette(
        chrome: 0x1A1A1A, panel: 0x202020, surface: 0x161616, alternateRow: 0x1C1C1C, bar: 0x262626,
        tableHeader: 0x262626, line: 0x333333, selection: 0x6E5122, inactiveSelection: 0x3E3322, selectionText: nil,
        ink: 0xECECEC, ink2: 0xA8A8A8, ink3: 0x878787, titleInk: 0xA8A8A8, accent: 0xFFB547,
        controlTint: 0xD8D8D8, waiting: 0x6A6A6A, waveformRemaining: 0x4A4A4A,
        statusBackground: nil, statusText: nil,
        button: 0x333333, buttonHover: 0x3D3D3D, buttonPressed: 0x4A4A4A, buttonBorder: 0x454545, buttonText: 0xECECEC,
        prominent: 0xFFB547, prominentHover: 0xFFC56E, prominentText: 0x1A1A1A,
        buttonDisabled: 0x232323, buttonDisabledText: 0x6A6A6A, sidebarIcon: 0xFFB547, buttonRadius: 5)

    /// Mode texte : les 16 couleurs d'un écran VGA. Fond bleu, sélection cyan en texte noir, titres jaunes.
    static let textMode = Palette(
        chrome: 0x000080, panel: 0x0000A8, surface: 0x0000A8, alternateRow: 0x0A0AB8, bar: 0x000080,
        tableHeader: 0x0000A8, line: 0xA8A8A8, selection: 0x00A8A8, inactiveSelection: 0x000060, selectionText: 0x000000,
        ink: 0xFCFCFC, ink2: 0xA8A8A8, ink3: 0x9C9CFF, titleInk: 0xFCFC54, accent: 0xFCFC54,
        controlTint: 0xFCFCFC, waiting: 0x7C7CD8, waveformRemaining: 0x5454FC,
        statusBackground: 0x00A8A8, statusText: 0x000000,
        button: 0xA8A8A8, buttonHover: 0xFCFCFC, buttonPressed: 0x54FCFC, buttonBorder: 0x000000, buttonText: 0x000000,
        prominent: 0x00A8A8, prominentHover: 0x54FCFC, prominentText: 0x000000,
        buttonDisabled: 0x000080, buttonDisabledText: 0x7C7CD8, sidebarIcon: 0x54FCFC, buttonRadius: 0)
}

/// Le thème : toutes les valeurs visuelles de l'app sont définies ici.
/// Changer le style de Sillon, c'est changer ce fichier, pas les écrans.
enum Theme {
    /// Vrai pour un thème maison (Studio ou Mode texte) ; faux pour Classique.
    static let isCustom = AppTheme.current != .classic
    static let isTextMode = AppTheme.current == .textMode
    private static let palette: Palette = isTextMode ? .textMode : .studio

    /// Toutes les fenêtres en sombre pour un thème maison ; `nil` : l'apparence choisie sur le Mac.
    static let appearance: NSAppearance? = isCustom ? NSAppearance(named: .darkAqua) : nil

    /// Les polices livrées avec l'app (VT323, licence OFL : `Fonts/VT323-OFL.txt`). À appeler au lancement.
    static func registerFonts() {
        guard let url = Bundle.main.url(forResource: "VT323-Regular", withExtension: "ttf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    static let chrome = rgb(palette.chrome)
    static let panel = rgb(palette.panel)
    static let surface = rgb(palette.surface)
    static let alternateRow = rgb(palette.alternateRow)
    static let header = rgb(palette.bar)
    static let tableHeader = rgb(palette.tableHeader)
    static let line = rgb(palette.line)
    static let selection = rgb(palette.selection)
    static let inactiveSelection = rgb(palette.inactiveSelection)
    static let selectionText = palette.selectionText.map { rgb($0) }
    /// Le bas des titres de colonnes : un double trait en Mode texte, comme les cadres du DOS.
    static let doubleRule = isTextMode

    static let accentNS: NSColor = isCustom ? rgb(palette.accent) : .controlAccentColor
    static let accent: Color = isCustom ? Color(nsColor: rgb(palette.accent)) : .accentColor
    /// La teinte des commandes du système ; `nil` : celle du Mac.
    static let controlTint: Color? = isCustom ? Color(nsColor: rgb(palette.controlTint)) : nil
    /// Fond du lecteur, des panneaux et des bandeaux.
    static let bar: AnyShapeStyle = isCustom ? AnyShapeStyle(Color(nsColor: header)) : AnyShapeStyle(.bar)
    /// Fond de ce qui flotte au-dessus du contenu (opération en cours, commandes du visualiseur) : plein
    /// dans un thème maison, le matériau translucide de macOS en Classique.
    static let overlayBackground: AnyShapeStyle = isCustom ? AnyShapeStyle(Color(nsColor: header)) : AnyShapeStyle(.regularMaterial)
    /// Fond d'une vue de contenu (liste vide, message).
    static let contentBackground: AnyShapeStyle = isCustom ? AnyShapeStyle(Color(nsColor: surface)) : AnyShapeStyle(.background)
    /// La barre d'état en bas de la fenêtre : cyan en texte noir en Mode texte, comme la ligne d'aide du DOS.
    static let statusBackground: AnyShapeStyle = palette.statusBackground.map { AnyShapeStyle(Color(nsColor: rgb($0))) } ?? bar
    static let statusText: AnyShapeStyle = isCustom
        ? palette.statusText.map { AnyShapeStyle(Color(nsColor: rgb($0))) } ?? AnyShapeStyle(.secondary)
        : AnyShapeStyle(.secondary)
    /// Mode texte : toute l'interface en caractères de même largeur.
    static let fontDesign: Font.Design? = isTextMode ? .monospaced : nil

    // Tableau des morceaux
    static let rowHeight: CGFloat = isCustom ? 24 : 22
    static let cellFont = isTextMode ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: NSFont.systemFontSize)
    /// Chiffres de même largeur, pour que les durées et compteurs s'alignent.
    static let numberFont = isTextMode ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        : NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    /// Titres des colonnes : petites capitales espacées en Studio, caractères de terminal en Mode texte.
    static let headerFont = isTextMode ? NSFont(name: "VT323-Regular", size: 17) ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        : NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    static let headerKerning: CGFloat = isTextMode ? 0.4 : 0.6
    static let headerText = rgb(palette.titleInk)
    static let primaryText = isCustom ? rgb(palette.ink) : NSColor.labelColor
    static let secondaryText = isCustom ? rgb(palette.ink2) : NSColor.secondaryLabelColor
    static let ratingColor = secondaryText
    /// Un morceau dont le fichier n'est pas joignable (disque débranché, fichier manquant).
    static let unavailableText = isCustom ? rgb(palette.ink3) : NSColor.tertiaryLabelColor
    /// La colonne d'analyse : coche pleine une fois le morceau analysé, cercle vide en attendant.
    static let analyzedTint = secondaryText
    static let waitingTint = isCustom ? rgb(palette.waiting) : NSColor.tertiaryLabelColor

    /// Le titre du morceau en cours de lecture.
    static let playingText = accentNS

    // Barre du lecteur
    static let playerCoverSize: CGFloat = 40
    static let playerCoverCornerRadius: CGFloat = 4
    static let waveformHeight: CGFloat = 28
    static let waveformBarWidth: CGFloat = 2
    static let waveformBarSpacing: CGFloat = 1
    static let waveformPlayed = accent
    static let waveformRemaining: Color = isCustom ? Color(nsColor: rgb(palette.waveformRemaining)) : Color.secondary.opacity(0.35)
    static let waveformRemainingNS: NSColor = isCustom ? rgb(palette.waveformRemaining) : NSColor.secondaryLabelColor.withAlphaComponent(0.35)

    // Grille des albums
    static let albumCoverSize: CGFloat = 160
    static let albumSpacing: CGFloat = 22
    static let coverCornerRadius: CGFloat = 6
    /// Taille des pochettes gardées en cache, en pixels (2× la taille affichée, pour les écrans Retina).
    static let coverPixelSize = 320

    // Boutons (thèmes maison ; Classique garde ceux de macOS)
    static let button = color(palette.button)
    static let buttonHover = color(palette.buttonHover)
    static let buttonPressed = color(palette.buttonPressed)
    static let buttonBorder = color(palette.buttonBorder)
    static let buttonText = color(palette.buttonText)
    static let prominent = color(palette.prominent)
    static let prominentHover = color(palette.prominentHover)
    static let prominentText = color(palette.prominentText)
    static let buttonDisabled = color(palette.buttonDisabled)
    static let buttonDisabledText = color(palette.buttonDisabledText)
    static let buttonRadius = palette.buttonRadius
    /// Les icônes de la colonne de gauche : gris en Studio (le bleu de macOS jurait avec l'ambre), cyan en Mode texte.
    static let sidebarIcon: Color? = isCustom ? color(palette.sidebarIcon) : nil

    private static func color(_ value: Int) -> Color { Color(nsColor: rgb(value)) }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// Applique `change` avec un thème maison seulement : Classique garde l'apparence de macOS telle quelle.
    /// Le thème ne change pas pendant que l'app tourne : la vue garde toujours la même forme.
    @ViewBuilder func themed<Changed: View>(_ change: (Self) -> Changed) -> some View {
        if Theme.isCustom { change(self) } else { self }
    }
}

/// Un titre de section (colonne de gauche) : petites capitales espacées en Studio, caractères
/// de terminal jaunes en Mode texte.
struct SectionTitle: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        if Theme.isTextMode {
            Text(text).font(.custom("VT323-Regular", size: 18)).kerning(0.4).textCase(.uppercase)
                .foregroundStyle(Color(nsColor: Theme.headerText))
        } else {
            Text(text)
                .themed { $0.font(.system(size: 10.5, weight: .semibold)).kerning(0.6).textCase(.uppercase) }
        }
    }
}

/// Les boutons d'un thème maison : un fond plein qui s'éclaircit au survol et s'enfonce au clic, un texte
/// toujours lisible, et un bouton désactivé nettement éteint. Un bouton qui n'est pas désactivé ne doit
/// jamais paraître grisé.
struct ThemedButtonStyle: ButtonStyle {
    /// Le bouton par défaut (Entrée) : la couleur vive du thème.
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        ThemedButtonBody(label: configuration.label, isPressed: configuration.isPressed, isOn: prominent)
    }
}

/// Un interrupteur en forme de bouton (Sync) : allumé, il prend la couleur vive du thème.
struct ThemedToggleButtonStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(ThemedButtonStyle(prominent: configuration.isOn))
    }
}

/// Une case à cocher d'un thème maison. Celle de macOS, gris foncé sur fond gris foncé, a l'air
/// désactivée même quand elle répond : ici une case vide garde un contour clair, une case cochée est
/// pleine et claire (pas dans la couleur vive : il la veut pour les sélections, pas pour les boutons),
/// et seule une case désactivée est éteinte.
struct ThemedCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemedCheckbox(configuration: configuration)
    }
}

private struct ThemedCheckbox: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                let shape = RoundedRectangle(cornerRadius: min(Theme.buttonRadius, 3))
                shape.fill(fill)
                    .overlay(shape.strokeBorder(border, lineWidth: 1))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(isEnabled ? Color(nsColor: Theme.surface) : Theme.buttonDisabledText)
                        }
                    }
                    .frame(width: 14, height: 14)
                configuration.label
                    .foregroundStyle(isEnabled ? Color(nsColor: Theme.primaryText) : Theme.buttonDisabledText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var fill: Color {
        guard isEnabled else { return Theme.buttonDisabled }
        return Color(nsColor: configuration.isOn ? Theme.primaryText : Theme.surface)
    }

    private var border: Color {
        guard isEnabled else { return Color(nsColor: Theme.line) }
        return configuration.isOn ? .clear : Color(nsColor: Theme.secondaryText)
    }
}

private struct ThemedButtonBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var isHovered = false

    var body: some View {
        let small = controlSize == .small || controlSize == .mini
        label
            .lineLimit(1)
            .foregroundStyle(!isEnabled ? Theme.buttonDisabledText : isOn ? Theme.prominentText : Theme.buttonText)
            .padding(.horizontal, small ? 7 : 10)
            .padding(.vertical, small ? 2 : 4)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(isOn && isEnabled ? .clear : Theme.buttonBorder, lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }

    private var fill: Color {
        guard isEnabled else { return Theme.buttonDisabled }
        if isOn { return isPressed || isHovered ? Theme.prominentHover : Theme.prominent }
        return isPressed ? Theme.buttonPressed : isHovered ? Theme.buttonHover : Theme.button
    }
}

extension View {
    /// Les boutons de cette vue prennent le style du thème (rien ne change en Classique).
    func themedButtons() -> some View {
        themed { $0.buttonStyle(ThemedButtonStyle()) }
    }

    /// Le contenu d'une feuille ou d'une bulle : les boutons du thème, sur un fond plein (celui de macOS
    /// est translucide). Rien ne change en Classique.
    func themedSheet() -> some View {
        themedButtons().themedCheckboxes().themed { $0.presentationBackground(Color(nsColor: Theme.panel)) }
    }

    /// Les cases à cocher de cette vue prennent le style du thème (rien ne change en Classique). Pas sur
    /// une vue qui porte des menus : une case de menu doit rester celle de macOS.
    func themedCheckboxes() -> some View {
        themed { $0.toggleStyle(ThemedCheckboxStyle()) }
    }

    /// Le bouton par défaut (Entrée) dans la couleur vive du thème (rien ne change en Classique).
    func prominentButton() -> some View {
        themed { $0.buttonStyle(ThemedButtonStyle(prominent: true)) }
    }

    /// Un interrupteur en forme de bouton (Sync), allumé dans la couleur vive du thème.
    @ViewBuilder func toggleButton() -> some View {
        if Theme.isCustom { toggleStyle(ThemedToggleButtonStyle()) } else { toggleStyle(.button) }
    }
}
