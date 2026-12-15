//
//  ContentView.swift
//  Scene Duplicator
//
//  Created by Naren Hazareesingh on 6/16/26.
//

import SwiftUI
import HomeKit

struct ContentView: View {
    
    // Helper function to get the appropriate SF Symbol for a scene type
    private func symbolName(for scene: HMActionSet) -> String {
        switch scene.actionSetType {
        case HMActionSetTypeWakeUp:
            return "sunrise.fill"
        case HMActionSetTypeSleep:
            return "moon.stars.fill"
        case HMActionSetTypeHomeDeparture:
            return "arrow.right.circle.fill"
        case HMActionSetTypeHomeArrival:
            return "arrow.down.circle.fill"
        case HMActionSetTypeUserDefined:
            return "house.fill"
        default:
            return "house.fill"
        }
    }
    
    @State private var homeManager = HomeKitManager()
    @State private var selectedSceneID: UUID?
    @State private var newSceneName = ""
    @State private var showingDuplicateAlert = false
    
    var body: some View {
        NavigationStack {
            List(selection: $selectedSceneID) {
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
                                    Image(systemName: symbolName(for: scene))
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
                            }
                        } header: {
                            Text("HomeKit Scenes")
                        }
                        .onChange(of: selectedSceneID) { oldValue, newValue in
                            if newValue != nil {
                                newSceneName = ""
                                showingDuplicateAlert = true
                            }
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
                ToolbarItem(placement: .topBarTrailing) {
                    if let home = homeManager.selectedHome {
                        NavigationLink {
                            SwapView(home: home)
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }
                    }
                }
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
                    selectedSceneID = nil
                    newSceneName = ""
                }
                Button("Duplicate") {
                    if let sceneID = selectedSceneID,
                       let scene = homeManager.scenes.first(where: { $0.uniqueIdentifier == sceneID }) {
                        homeManager.duplicateScene(scene, withName: newSceneName)
                    }
                    selectedSceneID = nil
                    newSceneName = ""
                }
                .disabled(newSceneName.trimmingCharacters(in: .whitespaces).isEmpty)
            } message: {
                if let sceneID = selectedSceneID,
                   let sceneName = homeManager.scenes.first(where: { $0.uniqueIdentifier == sceneID })?.name {
                    Text("Enter a name for the duplicate of '\(sceneName)'")
                }
            }
        }
    }
}


#Preview {
    ContentView()
}
