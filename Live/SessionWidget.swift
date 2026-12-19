import ActivityKit
import SwiftUI
import WidgetKit

@main struct SessionWidgets: WidgetBundle {
    var body: some Widget { SessionWidget() }
}

private typealias Context = ActivityViewContext<SessionActivity>

private struct SessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionActivity.self) { context in
            VStack(spacing: 12) {
                HStack {
                    PhaseLabel(context: context)
                    Spacer(minLength: 4)
                    Countdown(context: context)
                }
                Controls(context: context)
            }
            .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseLabel(context: context)
                        .dynamicIsland(verticalPlacement: .belowIfTooWide)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Countdown(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Controls(context: context).padding(.top, 8)
                }
            } compactLeading: {
                PhaseSymbol(context: context)
            } compactTrailing: {
                Countdown(context: context, compact: true)
            } minimal: {
                PhaseSymbol(context: context)
            }
            .keylineTint(.cyan)
        }
    }
}

private extension ActivityViewContext where Attributes == SessionActivity {
    // If iOS suspended the host, the original deadline still expires the UI.
    var phase: SessionStatus { state.phase.displayed(expired: isStale) }

    var timerWindow: ClosedRange<Date> {
        let interval = attributes.window
        let limit = min(interval.upperBound, state.deadline)
        return interval.lowerBound...max(interval.lowerBound, limit)
    }

    var symbol: String {
        switch phase {
        case .working: "gearshape"
        case .waiting: "hourglass"
        case .outOfTime: "timer"
        case .ended: "stop.circle"
        }
    }
}

private struct PhaseSymbol: View {
    let context: Context

    var body: some View {
        Image(systemName: context.symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.cyan)
            .accessibilityLabel(Text(context.phase.title))
    }
}

private struct PhaseLabel: View {
    let context: Context

    var body: some View {
        HStack(spacing: 8) {
            PhaseSymbol(context: context).accessibilityHidden(true)
            Text(context.phase.title).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}

private struct Countdown: View {
    let context: Context
    var compact = false
    @Environment(\.isDynamicIslandLimitedInWidth) private var limited

    var body: some View {
        // At limited width each compact view fits a 28-point circle.
        if context.phase.active && !(compact && limited) {
            let timer = Text(timerInterval: context.timerWindow, showsHours: false)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if !compact {
                    Text("Up to").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                timer
                    .font(compact ? .system(size: 15, weight: .semibold) : .title3.weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: compact ? 42 : 52)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Maximum time remaining")
            .accessibilityValue(timer)
        }
    }
}

private struct Controls: View {
    let context: Context

    var body: some View {
        VStack(spacing: 8) {
            if context.phase.active {
                ProgressView(timerInterval: context.timerWindow) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(.cyan)
                .accessibilityHidden(true)

                HStack {
                    Text("Go Home to stop")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2).minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Button(intent: StopSessionIntent(activityID: context.activityID)) {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.headline).labelStyle(.titleAndIcon).foregroundStyle(.white)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(Color(red: 0.78, green: 0.11, blue: 0.17))
                    .accessibilityLabel("Stop session")
                    .layoutPriority(1)
                }
            }
        }
    }
}

#if DEBUG
// Preview only. No session, network connection or input grant is created.
private enum ProgressFixture {
    static let start = Date.now
    static let session = SessionActivity(window: start...start.addingTimeInterval(180))
    static let working = SessionActivity.ContentState(phase: .working, deadline: start.addingTimeInterval(90))
    static let waiting = SessionActivity.ContentState(phase: .waiting, deadline: start.addingTimeInterval(26))
    static let expired = SessionActivity.ContentState(phase: .outOfTime, deadline: start)
}

#Preview("Lock Screen", as: .content, using: ProgressFixture.session) {
    SessionWidget()
} contentStates: {
    ProgressFixture.working
    ProgressFixture.waiting
    ProgressFixture.expired
}

#Preview("Dynamic Island", as: .dynamicIsland(.expanded), using: ProgressFixture.session) {
    SessionWidget()
} contentStates: {
    ProgressFixture.working
    ProgressFixture.waiting
    ProgressFixture.expired
}
#endif
