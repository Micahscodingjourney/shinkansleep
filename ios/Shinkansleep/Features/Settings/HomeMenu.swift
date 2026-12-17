//
//  HomeMenu.swift
//  Shinkansleep — Features/Settings
//
//  Discoverable Settings (docs/WAVE1.md §7 F7): Home's sun/moon opens Settings, which is fun
//  but easy to miss, so the toolbar also has a labelled menu with Settings, delay
//  certificates and "Add a train". The certificate sheet is presented from here, which keeps
//  HomeView's own state untouched.
//

import SwiftUI

struct HomeMenu: View {
    var onSettings: () -> Void
    var onAddTrain: () -> Void

    @State private var showsCertificates = false

    var body: some View {
        Menu {
            Button("Settings", systemImage: "gearshape", action: onSettings)
            Button("Delay certificates", systemImage: "doc.text", action: { showsCertificates = true })
            Button("Add a train", systemImage: "plus.circle", action: onAddTrain)
        } label: {
            Label("Menu", systemImage: "line.3.horizontal.circle")
        }
        .accessibilityLabel("Menu")
        .accessibilityHint("Settings, delay certificates and adding a train")
        .accessibilityIdentifier("homeMenu")
        .sheet(isPresented: $showsCertificates) {
            CertificateSheet()
        }
    }
}
