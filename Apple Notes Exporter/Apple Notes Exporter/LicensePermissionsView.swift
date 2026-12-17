//
//  LicensePermissionsView.swift
//  Apple Notes Exporter
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import SwiftUI
import FullDiskAccess
import AppKit
import OSLog

struct LicensePermissionsView: View {
    @ObservedObject var sharedState: AppleNotesExporterState
    @Binding var showLicensePermissionsView: Bool
    
    // Preserve license agreement across re-entry. If the user previously accepted
    // (e.g. dialog re-opens because Full Disk Access was revoked), we don't force
    // them to re-check the agreement toggle.
    @State private var agreedToLicense = UserDefaults.standard.bool(forKey: "licenseAcceptedGPLv3")
    @State private var gplTextExpanded = false
    @State private var fullDiskPermissionGranted = false
    @State private var checkingFullDiskPermission = false
    @State private var showFullDiskAccessHelp = false
    
    @State private var permissionCheckTimer: Timer?
    
    /// Touch every FDA-protected path we can so this signed binary shows up
    /// (unchecked) in System Settings > Privacy > Full Disk Access.
    /// There is still no API that grants the permission.
    func registerWithFullDiskAccessList() {
        // Notes group container: the path we actually need, absolute so TCC
        // can match this process.
        _ = hasNotesDatabaseAccess()

        // Read a few bytes of NoteStore.sqlite if it exists. Listing the
        // directory is not always enough for TCC to create the Privacy entry.
        let dbURL = URL(fileURLWithPath: defaultNotesDatabasePath())
        if let handle = try? FileHandle(forReadingFrom: dbURL) {
            _ = try? handle.read(upToCount: 64)
            try? handle.close()
        }

        // Stocks/Safari probe from FullDiskAccess: on 10.15+ this is what
        // actually inserts the app into the Full Disk Access list.
        _ = FullDiskAccess.isGranted
    }

    func requestFullDiskAccess() {
        registerWithFullDiskAccessList()
    }

    func openFullDiskAccessHelp() {
        showFullDiskAccessHelp = true
    }
    
    func hasFullDiskAccess() -> Bool {
        hasNotesDatabaseAccess()
    }
    
    func checkPermission() {
        Logger.noteQuery.debug("Checking for Full Disk Access permission...")
        checkingFullDiskPermission = true
        let startTime = Date()
        
        let granted = hasFullDiskAccess()
        
        // Calculate how long to wait to ensure at least 1 second of loading
        let elapsed = Date().timeIntervalSince(startTime)
        let minimumDelay = max(0, 1.0 - elapsed)
        
        DispatchQueue.main.asyncAfter(deadline: .now() + minimumDelay) {
            self.fullDiskPermissionGranted = granted
            self.checkingFullDiskPermission = false
            
            if granted {
                self.permissionCheckTimer?.invalidate()
                self.permissionCheckTimer = nil
            }
        }
    }

    func startPermissionCheckLoop() {
        permissionCheckTimer?.invalidate() // avoid duplicates
        
        // Precheck if the app is launched already having the permission
        let granted = hasFullDiskAccess()
        if granted {
            // If the app is opened already having the permissions, do not start the loop to check
            self.fullDiskPermissionGranted = true
            self.checkingFullDiskPermission = false
            return
        }
        
        // Request and check immediately
        self.requestFullDiskAccess()
        self.checkPermission()
        
        // Continue checking every 3 seconds if not granted
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            // Only continue checking if permission is not granted
            if !self.fullDiskPermissionGranted {
                self.checkPermission()
            } else {
                self.permissionCheckTimer?.invalidate()
                self.permissionCheckTimer = nil
            }
        }
        
        permissionCheckTimer = timer
    }
    
    var body: some View {
        VStack {
            VStack {
                ScrollView {
                    VStack{
                        Text("GNU General Public License v3.0").font(.title2).multilineTextAlignment(.leading).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Apple Notes Exporter")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Copyright © 2026 Konstantin Zaremski")
                            .padding(.bottom, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.")
                            .padding(.bottom, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.")
                            .padding(.bottom, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundColor(.red)
                        Text("You should have received a copy of the GNU General Public License along with this program. If not, see https://www.gnu.org/licenses/.")
                            .padding(.bottom, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        // Expandable full GPLv3 license text
                        Button(action: { gplTextExpanded.toggle() }) {
                            HStack(spacing: 6) {
                                Text(gplTextExpanded ? "▼" : "▶").font(.caption).frame(width: 12)
                                Text(gplTextExpanded ? "Hide full license text" : "View full license text")
                                    .font(.callout)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointerOnHover()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 5)

                        if gplTextExpanded {
                            if let path = Bundle.main.path(forResource: "GPLv3-LICENSE", ofType: "txt", inDirectory: "Licenses"),
                               let text = try? String(contentsOfFile: path, encoding: .utf8) {
                                Text(text)
                                    .font(.system(size: 10, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(SwiftUI.Color.gray.opacity(0.15))
                                    .cornerRadius(4)
                                    .padding(.bottom, 5)
                            } else {
                                Text("Full license text unavailable. See https://www.gnu.org/licenses/gpl-3.0.txt")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.bottom, 5)
                            }
                        }

                        Divider()
                        Text("Third-Party Licenses").font(.title2).multilineTextAlignment(.leading).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 5)

                        Text("This software uses the following open-source libraries. Full license texts are bundled with the application.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 5)

                        VStack(alignment: .leading, spacing: 8) {
                            LicenseEntryView(
                                name: "FullDiskAccess",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2024 Mahdi Bchatnia",
                                url: "https://github.com/inket/FullDiskAccess",
                                filename: "FullDiskAccess-LICENSE"
                            )
                            LicenseEntryView(
                                name: "Sparkle",
                                licenseType: "MIT License (includes BSD, MIT and zlib licensed components)",
                                copyright: "Copyright (c) 2006-2013 Andy Matuschak and the Sparkle project contributors",
                                url: "https://github.com/sparkle-project/Sparkle",
                                filename: "Sparkle-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-html-to-pdf",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright coenttb",
                                url: "https://github.com/kzaremski/swift-html-to-pdf",
                                filename: "swift-html-to-pdf-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-argument-parser",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright Apple Inc. and the Swift project authors",
                                url: "https://github.com/apple/swift-argument-parser",
                                filename: "swift-argument-parser-LICENSE"
                            )
                            LicenseEntryView(
                                name: "mcp-swift-sdk",
                                licenseType: "MIT License / Apache 2.0 License",
                                copyright: "Copyright Anthropic, PBC and the MCP project authors",
                                url: "https://github.com/modelcontextprotocol/swift-sdk",
                                filename: "mcp-swift-sdk-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-nio",
                                licenseType: "Apache 2.0 License",
                                copyright: "Copyright Apple Inc. and the SwiftNIO project authors",
                                url: "https://github.com/apple/swift-nio",
                                filename: "swift-nio-LICENSE",
                                noticeFilename: "swift-nio-NOTICE"
                            )
                            LicenseEntryView(
                                name: "swift-log",
                                licenseType: "Apache 2.0 License",
                                copyright: "Copyright Apple Inc. and the Swift Logging API project authors",
                                url: "https://github.com/apple/swift-log",
                                filename: "swift-log-LICENSE",
                                noticeFilename: "swift-log-NOTICE"
                            )
                            LicenseEntryView(
                                name: "swift-atomics",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright Apple Inc. and the Swift project authors",
                                url: "https://github.com/apple/swift-atomics",
                                filename: "swift-atomics-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-collections",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright Apple Inc. and the Swift project authors",
                                url: "https://github.com/apple/swift-collections",
                                filename: "swift-collections-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-system",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright Apple Inc. and the Swift project authors",
                                url: "https://github.com/apple/swift-system",
                                filename: "swift-system-LICENSE"
                            )
                            LicenseEntryView(
                                name: "EventSource",
                                licenseType: "MIT License",
                                copyright: "Copyright Mattt Zmuda",
                                url: "https://github.com/mattt/eventsource",
                                filename: "EventSource-LICENSE"
                            )
                            LicenseEntryView(
                                name: "SwiftProtobuf",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright 2008 Google Inc.",
                                url: "https://github.com/apple/swift-protobuf",
                                filename: "SwiftProtobuf-LICENSE"
                            )
                            LicenseEntryView(
                                name: "combine-schedulers",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2020 Point-Free, Inc.",
                                url: "https://github.com/pointfreeco/combine-schedulers",
                                filename: "combine-schedulers-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-clocks",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2022 Point-Free",
                                url: "https://github.com/pointfreeco/swift-clocks",
                                filename: "swift-clocks-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-concurrency-extras",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2023 Point-Free",
                                url: "https://github.com/pointfreeco/swift-concurrency-extras",
                                filename: "swift-concurrency-extras-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-dependencies",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2022 Point-Free, Inc.",
                                url: "https://github.com/pointfreeco/swift-dependencies",
                                filename: "swift-dependencies-LICENSE"
                            )
                            LicenseEntryView(
                                name: "swift-syntax",
                                licenseType: "Apache 2.0 License (with Runtime Library Exception)",
                                copyright: "Copyright (c) 2014-2023 Apple Inc. and the Swift project authors",
                                url: "https://github.com/swiftlang/swift-syntax",
                                filename: "swift-syntax-LICENSE"
                            )
                            LicenseEntryView(
                                name: "xctest-dynamic-overlay",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2021 Point-Free, Inc.",
                                url: "https://github.com/pointfreeco/xctest-dynamic-overlay",
                                filename: "xctest-dynamic-overlay-LICENSE"
                            )
                        }

                        Divider()
                            .padding(.top, 10)

                        Text("Acknowledgements").font(.title2).multilineTextAlignment(.leading).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 5)

                        Text("This project's protobuf schema for Apple Notes is based on the groundwork and research done by threeplanetssoftware.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 5)

                        VStack(alignment: .leading, spacing: 8) {
                            LicenseEntryView(
                                name: "apple_cloud_notes_parser",
                                licenseType: "MIT License",
                                copyright: "Copyright (c) 2019 Three Planets Software",
                                url: "https://github.com/threeplanetssoftware/apple_cloud_notes_parser",
                                filename: "threeplanetssoftware-LICENSE"
                            )
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity, alignment: .leading)
            .border(SwiftUI.Color.gray, width: 1)
            .padding([.top, .bottom], 5)
            
            Toggle("By using Apple Notes Exporter I hereby agree to the above license terms.", isOn: $agreedToLicense)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.bottom], 5)
            
            HStack(alignment: .center) {
                Image(systemName: "info.circle")
                Text("Apple Notes Exporter needs Full Disk Access to read your Notes database.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                
                if fullDiskPermissionGranted {
                    HStack{
                        Image(systemName: "checkmark.circle.fill")
                        Text("Granted")
                    }.foregroundColor(.green)
                } else {
                    if checkingFullDiskPermission {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .padding([.top, .bottom], -15)
                            .padding([.trailing], -10)
                            .scaleEffect(0.5)
                    } else {
                        Image(systemName: "x.circle.fill")
                            .foregroundColor(.red)
                    }
                    Button("Open Settings") {
                        registerWithFullDiskAccessList()
                        FullDiskAccess.openSystemSettings()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.bottom], 10)
            
            HStack {
                Spacer()
                Button("Help") {
                    openFullDiskAccessHelp()
                }
                Button {
                    exit(0)
                } label: {
                    Text("Cancel")
                }
                Button {
                    // Mark license as accepted and persist to UserDefaults
                    sharedState.licenseAccepted = true
                    UserDefaults.standard.set(true, forKey: "licenseAcceptedGPLv3")
                    // Start loading immediately before dismissing
                    sharedState.reload()
                    showLicensePermissionsView = false
                } label: {
                    Text("Continue")
                }
                .disabled(!agreedToLicense || !fullDiskPermissionGranted)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert(isPresented: $showFullDiskAccessHelp) {
            Alert(
                title: Text("Enable Full Disk Access"),
                message: Text("The app often does not appear in the Privacy list on its own. In System Settings > Privacy & Security > Full Disk Access, click +, or drag Apple Notes Exporter.app from Finder (or the Applications folder) into the list. Use this exact copy of the app, not a different build."),
                dismissButton: .default(Text("OK"))
            )
        }
        .onAppear {
            startPermissionCheckLoop()
        }
        .onDisappear {
            permissionCheckTimer?.invalidate()
        }
    }
}

/// A reusable view for displaying a third-party license entry with expandable full text
struct LicenseEntryView: View {
    let name: String
    let licenseType: String
    let copyright: String
    let url: String
    let filename: String
    /// An Apache 2.0 NOTICE file, which section 4(d) of the license requires
    /// to travel with the package's license.
    var noticeFilename: String? = nil

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: { expanded.toggle() }) {
                HStack {
                    Text(expanded ? "▼" : "▶").font(.caption).frame(width: 12)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(name) — \(licenseType)").font(.body).bold()
                        Text(copyright).font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerOnHover()

            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Link("View on GitHub", destination: URL(string: url)!)
                        .font(.caption)
                        .pointerOnHover()

                    if let path = Bundle.main.path(forResource: filename, ofType: "txt", inDirectory: "Licenses"),
                       let text = try? String(contentsOfFile: path, encoding: .utf8) {
                        Text(text)
                            .font(.system(size: 9, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(SwiftUI.Color.gray.opacity(0.15))
                            .cornerRadius(4)
                    } else {
                        Text("License text bundled as \(filename).txt")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if let noticeFilename,
                       let path = Bundle.main.path(forResource: noticeFilename, ofType: "txt", inDirectory: "Licenses"),
                       let text = try? String(contentsOfFile: path, encoding: .utf8) {
                        Text("NOTICE").font(.caption).bold()
                        Text(text)
                            .font(.system(size: 9, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(SwiftUI.Color.gray.opacity(0.15))
                            .cornerRadius(4)
                    }
                }
                .padding(.leading, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
