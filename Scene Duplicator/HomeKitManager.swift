//
//  HomeKitManager.swift.swift
//  Scene Duplicator
//
//  Created by Naren Hazareesingh on 6/16/26.
//

import SwiftUI
import HomeKit

@MainActor
@Observable
class HomeKitManager: NSObject {
    var scenes: [HMActionSet] = []
    var homes: [HMHome] = []
    var selectedHome: HMHome?
    var isAuthorized = false

    private let homeManager = HMHomeManager()

    override init() {
        super.init()
        homeManager.delegate = self
    }

    func refresh() {
        updateScenes()
    }

    func selectHome(_ home: HMHome) {
        selectedHome = home
        updateScenes()
    }

    func duplicateScene(_ scene: HMActionSet, withName name: String) {
        guard let home = selectedHome else { return }

        // Create a new scene with the specified name
        home.addActionSet(withName: name) { newActionSet, error in
            guard let newActionSet = newActionSet, error == nil else {
                print("Error creating action set: \(error?.localizedDescription ?? "Unknown error")")
                return
            }

            // Copy all actions from the original scene to the new one
            for action in scene.actions {
                self.copyAction(action, to: newActionSet)
            }

            // Refresh the scenes list
            Task { @MainActor in
                self.updateScenes()
            }
        }
    }

    nonisolated private func copyAction(_ action: HMAction, to actionSet: HMActionSet) {
        // Try to get the characteristic and target value
        guard let characteristic = action.value(forKey: "characteristic") as? HMCharacteristic,
              let targetValue = action.value(forKey: "targetValue") else {
            print("❌ Could not extract action properties from \(type(of: action))")
            return
        }

        // Cast the target value to NSCopying to satisfy the generic constraint
        guard let copyableValue = targetValue as? NSCopying else {
            print("❌ Target value does not conform to NSCopying: \(type(of: targetValue))")
            return
        }

        // Create a new action with the same characteristic and target value
        let newAction = HMCharacteristicWriteAction(characteristic: characteristic, targetValue: copyableValue)

        actionSet.addAction(newAction) { error in
            if let error = error {
                print("❌ Error adding action: \(error.localizedDescription)")
            }
        }
    }

    private func updateHomes() {
        homes = homeManager.homes

        // Select the first home if none is selected, or if the selected home no longer exists
        if selectedHome == nil || !homes.contains(where: { $0.uniqueIdentifier == selectedHome?.uniqueIdentifier }) {
            selectedHome = homes.first(where: { $0.isPrimary }) ?? homes.first
        }

        updateScenes()
    }

    private func updateScenes() {
        guard let home = selectedHome else {
            scenes = []
            return
        }

        scenes = home.actionSets.filter { !$0.name.isEmpty }.sorted { $0.name < $1.name }
    }
}

extension HomeKitManager: HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        isAuthorized = true
        updateHomes()
    }

    func homeManager(_ manager: HMHomeManager, didAdd home: HMHome) {
        updateHomes()
    }

    func homeManager(_ manager: HMHomeManager, didRemove home: HMHome) {
        updateHomes()
    }
}

