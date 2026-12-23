import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WalkingPadWidgets: WidgetBundle {
    var body: some Widget { PadLiveActivity() }
}

// Tapping any of these opens the app.
struct PadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PadActivity.self) { context in
            HStack {
                Image(systemName: "figure.walk").font(.title).foregroundStyle(.green)
                speed(context).font(.title.bold())
                Spacer()
                timer(context).font(.title2)
            }
            .foregroundStyle(.white)
            .padding()
            .activityBackgroundTint(.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "figure.walk").font(.title).foregroundStyle(.green).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) { speed(context).font(.title.bold()) }
                DynamicIslandExpandedRegion(.trailing) { timer(context).font(.title3) }
            } compactLeading: {
                Image(systemName: "figure.walk").foregroundStyle(.green)
            } compactTrailing: {
                Text(number(context)).monospacedDigit().bold()
            } minimal: {
                Text(number(context)).monospacedDigit().font(.caption2.bold())
            }
        }
    }

    // Never show an old speed as if it were current.
    private func number(_ c: ActivityViewContext<PadActivity>) -> String {
        c.isStale || c.state.lost ? "–" : String(format: "%.1f", c.state.mph)
    }

    private func speed(_ c: ActivityViewContext<PadActivity>) -> some View {
        Text(c.isStale || c.state.lost ? "Not connected" : "\(number(c)) mph").monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
    }

    @ViewBuilder private func timer(_ c: ActivityViewContext<PadActivity>) -> some View {
        if !c.isStale && !c.state.lost {
            Text(c.state.startedAt, style: .timer).monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 80)
        }
    }
}
