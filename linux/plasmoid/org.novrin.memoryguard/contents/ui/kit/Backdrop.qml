// Novrin app kit: the window's deep gradient with its blue, teal and violet glows. Original Novrin work.
import QtQuick

Rectangle {
    id: backdrop
    clip: true
    gradient: Gradient {
        GradientStop { position: 0; color: "#131b4a" }
        GradientStop { position: 0.48; color: "#0e1330" }
        GradientStop { position: 1; color: "#0a0e25" }
    }
    Glow { tint: "#3554d1"; strength: 0.5; width: 900; height: 640; x: -width / 2; y: -0.1 * backdrop.height - height / 2 }
    Glow { tint: "#14b8a6"; strength: 0.24; width: 760; height: 560; x: 1.05 * backdrop.width - width / 2; y: 1.1 * backdrop.height - height / 2 }
    Glow { tint: "#6d5bd6"; strength: 0.2; stop: 0.7; width: 520; height: 380; x: 0.72 * backdrop.width - width / 2; y: -0.06 * backdrop.height - height / 2 }
}
