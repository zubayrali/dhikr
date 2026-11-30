import AppKit
import SwiftUI

/// Real system glass for the popover, backed by NSGlassEffectView.
///
/// Unlike the legacy `.regularMaterial` + fixed-alpha-overlay recipe, this is
/// the same Liquid Glass the system renders — its transparency follows
/// System Settings > Appearance exactly like native panels (and Vorssaint)
/// do. Pre-macOS-26 callers must keep the legacy material fallback.
@available(macOS 26.0, *)
struct PanelGlassBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.cornerRadius = cornerRadius
    }
}
