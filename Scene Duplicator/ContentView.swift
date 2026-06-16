//
//  ContentView.swift
//  Scene Duplicator
//
//  Created by Naren Hazareesingh on 6/16/26.
//

import SwiftUI
import HomeKit

struct ContentView: View {
    @State private var homeManager = HomeKitManager()
    @State private var selectedScene: HMActionSet?
    @State private var newSceneName = ""
    @State private var showingDuplicateAlert = false
    
    var body: some View {
        NavigationStack {
            List {
                if homeManager.isAuthorized {
                    if homeManager.scenes.isEmpty {
                        ContentUnavailableView(
                            "No Scenes",
                            systemImage: "lightbulb.slash",
                            description: Text("You don't have any HomeKit scenes configured yet.")
                        )
                    } else {
                        Section {
                            ForEach(homeManager.scenes, id: \.uniqueIdentifier) { scene in
                                HStack {
                                    Image(systemName: "lightbulb.fill")
                                        .foregroundStyle(.tint)
                                    VStack(alignment: .leading) {
                                        Text(scene.name)
                                            .font(.headline)
                                        if let homeName = homeManager.selectedHome?.name {
                                            Text(homeName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .onTapGesture {
                                    selectedScene = scene
                                    newSceneName = ""
                                    showingDuplicateAlert = true
                                }
                            }
                        } header: {
                            Text("HomeKit Scenes")
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "HomeKit Access Required",
                        systemImage: "homekit",
                        description: Text("Please grant HomeKit access in Settings to view your scenes.")
                    )
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if !homeManager.homes.isEmpty {
                        Menu {
                            ForEach(homeManager.homes, id: \.uniqueIdentifier) { home in
                                Button {
                                    homeManager.selectHome(home)
                                } label: {
                                    HStack {
                                        Text(home.name)
                                        if home == homeManager.selectedHome {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Text(homeManager.selectedHome?.name ?? "Select Home")
                                    .font(.headline)
                                Image(systemName: "chevron.down.circle.fill")
                                    .imageScale(.small)
                                    .symbolRenderingMode(.hierarchical)
                            }
                        }
                    }
                }
            }
            .refreshable {
                homeManager.refresh()
            }
            .alert("Duplicate Scene", isPresented: $showingDuplicateAlert) {
                TextField("New Scene Name", text: $newSceneName)
                Button("Cancel", role: .cancel) {
                    selectedScene = nil
                    newSceneName = ""
                }
                Button("Duplicate") {
                    if let scene = selectedScene {
                        homeManager.duplicateScene(scene, withName: newSceneName)
                    }
                    selectedScene = nil
                    newSceneName = ""
                }
                .disabled(newSceneName.trimmingCharacters(in: .whitespaces).isEmpty)
            } message: {
                if let sceneName = selectedScene?.name {
                    Text("Enter a name for the duplicate of '\(sceneName)'")
                }
            }
        }
    }
}


#Preview {
    ContentView()
}
