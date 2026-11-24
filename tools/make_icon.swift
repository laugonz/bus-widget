// Genera el icono de la app (1024×1024) con SwiftUI.
// Uso: swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import AppKit
import SwiftUI

struct IconView: View {
    let green = Color(red: 0.56, green: 0.75, blue: 0.26)       // verde interurbanos CRTM
    let greenDark = Color(red: 0.33, green: 0.55, blue: 0.13)

    var body: some View {
        ZStack {
            LinearGradient(colors: [green, greenDark], startPoint: .top, endPoint: .bottom)

            // Carretera: línea discontinua bajo el bus
            HStack(spacing: 46) {
                ForEach(0..<6) { _ in
                    Capsule().fill(.white.opacity(0.35)).frame(width: 90, height: 22)
                }
            }
            .offset(y: 330)

            Image(systemName: "bus.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 560, height: 560)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 14)
                .offset(y: 10)

            // Ondas de "tiempo real"
            Image(systemName: "dot.radiowaves.up.forward")
                .resizable()
                .scaledToFit()
                .frame(width: 190, height: 190)
                .foregroundStyle(.white)
                .offset(x: 300, y: -310)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func render() {
    let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
    let renderer = ImageRenderer(content: IconView())
    renderer.scale = 1
    guard let cg = renderer.cgImage else { fatalError("no se pudo renderizar") }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("no PNG") }
    try! png.write(to: URL(fileURLWithPath: out))
    print("icono guardado en \(out) (\(cg.width)×\(cg.height))")
}

MainActor.assumeIsolated { render() }
