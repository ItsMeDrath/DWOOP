#if os(iOS)
import SwiftUI
import StrandDesign

// The activity pictures: one light, thin silhouette per activity, kept in Assets.xcassets/ActivityIcons (one `act-<id>` image set each) as template
// images, so they take the colour of the text around them. To change a picture, replace the PNG inside its image set; to add one, add an image set and
// a line in StrandiOSShared/ActivityPictures.swift (the Live Activities read the same table; their bundle holds a copy of the image sets). A name is looked up by its letters only (case, spaces and punctuation ignored); an activity with no picture keeps its SF Symbol.
enum NunaActivityIcons {

    /// The asset name of the picture of an activity, or nil when it has none.
    static func asset(for name: String) -> String? { ActivityPictures.asset(for: name) }
    static func has(_ name: String) -> Bool { asset(for: name) != nil }

    /// The icon name of an activity for the views that take a symbol string (`NunaGlyph`, `NunaIconTile`, `NunaListRow`): `act:<id>` when the
    /// activity has its picture, so it reads the same as in the activity picker, otherwise `fallback` (its SF Symbol by default).
    static func iconName(for name: String, fallback: String? = nil) -> String {
        if let asset = asset(for: name) { return "act:" + String(asset.dropFirst(4)) }
        return fallback ?? ActivitySport.symbol(for: name)
    }
}

/// An activity's picture at `size` points, in the colour of the surrounding foreground style; its SF Symbol when it has none.
struct NunaActivityGlyph: View {
    let name: String
    var size: CGFloat = 24
    var body: some View {
        if let asset = NunaActivityIcons.asset(for: name) {
            Image(asset).renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            NunaGlyph(ActivitySport.symbol(for: name), pointSize: size * 0.85, weight: .regular).frame(width: size, height: size)
        }
    }
}

/// An icon given either as an SF Symbol name, as Anya's mark, as `act:<id>` or as `met:<id>`, a drawn metric picture from Assets.xcassets/MetricIcons (thin line, template image,
/// so it takes the colour of the text around it). `size` is the point size of the symbol; a picture is drawn a little larger to match its weight.
struct NunaIcon: View {
    let name: String
    var size: CGFloat = 18
    var weight: Font.Weight = .regular
    var body: some View {
        if name == NunaGlyph.anya || name == StrapPicture.symbol || name.hasPrefix("act:") {
            // Anya's mark and the activity pictures are drawn by `NunaGlyph`, so a settings row can carry either.
            NunaGlyph(name, pointSize: size, weight: weight)
        } else if name.hasPrefix("met:") {
            Image("met-" + name.dropFirst(4)).renderingMode(.template).resizable().scaledToFit()
                .frame(width: size * 1.3, height: size * 1.3).accessibilityHidden(true)
        } else if let vital = NunaVitalGlyph(name: name, size: size * 1.15) {
            vital
        } else {
            Image(systemName: name).font(.nuna(size: size, weight: weight))
        }
    }
}
#endif
