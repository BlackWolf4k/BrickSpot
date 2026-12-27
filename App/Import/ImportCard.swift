import ManualKit
import SwiftUI

/// The popup shown while a new manual is prepared: the model builds itself up as its pieces are recognised.
struct ImportCard: View {
    let job: ImportJob
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 18).fill(Theme.paper)
                if let picture = job.picture {
                    let size = Self.size(of: picture, stage: job.stage)
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: size.width, height: size.height)
                        .padding(.bottom, max(14, (Self.stageSize.height - size.height) / 2))
                }
            }
            .frame(width: Self.stageSize.width, height: Self.stageSize.height)
            .clipShape(.rect(cornerRadius: 18))
            .accessibilityHidden(true)

            VStack(spacing: 3) {
                Text("Learning the pieces").font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.identity)
            }
            ProgressView(value: job.fraction)
                .tint(Theme.highlight)
                .animation(.linear(duration: 0.12), value: job.fraction)
            Button("Cancel", action: cancel)
                .buttonBorderShape(.capsule)
                .keyboardShortcut(.cancelAction)
        }
        .padding(18)
        .frame(width: Self.stageSize.width + 36)
        .background(.thickMaterial, in: .rect(cornerRadius: 32))
        .overlay { RoundedRectangle(cornerRadius: 32).strokeBorder(.white.opacity(0.18)) }
        .shadow(color: .black.opacity(0.35), radius: 36, y: 14)
    }

    private var detail: String {
        switch job.stage {
        case .readingPages: "Collecting the parts"
        case .findingPieces: if let step = job.step, let count = job.stepCount { "Step \(step) of \(count)" } else { "Following the steps" }
        case .saving: "Almost done"
        }
    }

    private static let stageSize = CGSize(width: 300, height: 190)

    /// Small beginnings stay visible and big models still fit, so the build seems to grow.
    private static func size(of picture: CGImage, stage: ImportProgress.Stage) -> CGSize {
        let w = CGFloat(picture.width), h = CGFloat(picture.height), room = CGSize(width: stageSize.width - 32, height: stageSize.height - 28)
        let fit = min(room.width / w, room.height / h)
        let share = stage == .readingPages ? 0.6 : min(1, 0.45 + max(w, h) / 650)
        return CGSize(width: w * fit * share, height: h * fit * share)
    }
}
