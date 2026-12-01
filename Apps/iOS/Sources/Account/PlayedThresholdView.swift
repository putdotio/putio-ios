import PutioCore
import SwiftUI

struct PlayedThresholdView: View {
  let preferences: PutioAccountPreferencesModel

  var body: some View {
    let percent =
      preferences.account?.playedThresholdPercent ?? PutioPlayedRule.defaultThresholdPercent
    List {
      PutioSettingsSection(PutioPlayedThresholdChoices.summary) {
        PutioChoiceList(
          selection: percent,
          options: PutioPlayedThresholdChoices.options(including: percent),
          save: { percent in
            try await preferences.save(.playedThreshold(percent)).requireSaved()
          }
        ) { percent in
          PutioChoice(
            PutioPlayedThresholdChoices.title(for: percent),
            description: PutioPlayedThresholdChoices.isDefault(percent)
              ? PutioPlayedThresholdChoices.defaultLabel : nil)
        }
        .disabled(!preferences.canSave)
      }
      .listRowBackground(PutioTheme.Colors.surface)
    }
    .navigationTitle(PutioPlayedThresholdChoices.title)
    .navigationBarTitleDisplayMode(.inline)
    .putioFont(PutioTheme.Typography.body)
    .putioContentBackground()
    .putioSettingSaveFailures()
  }
}
