import SwiftUI

struct PointerSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SteppedSlider(
            header: "Trackpad",
            title: "Pointer Speed",
            footer: "1× is the standard speed. Raise it if you want the pointer to travel further.",
            range: KeyboardConfig.pointerGainRange,
            value: $model.draft.pointerGain
        ) { gain in
            (Double(gain) / 4).formatted(.number.precision(.fractionLength(0...2))) + "×"
        }
    }
}

struct ScrollSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        Section {
            ScrollStepPicker(title: "Mac", setting: .mac)
            ScrollStepPicker(title: "iPhone, Up and Down", setting: .iPhoneVertical)
            ScrollStepPicker(title: "iPhone, Sideways", setting: .iPhoneSideways)
        } header: {
            Text("Scroll Step")
        } footer: {
            if model.supports(.mac) {
                Text("How far each step of a two-finger swipe scrolls. 1 is the slowest and steadiest. Original uses the trackpad’s own uneven steps.")
            } else {
                Text("Update the keyboard to K31_MOD_11 to adjust all of these.")
            }
        }
    }
}

private struct ScrollStepPicker: View {
    @Environment(KeyboardModel.self) private var model
    let title: LocalizedStringKey
    let setting: KeyboardConfig.ScrollSetting

    var body: some View {
        @Bindable var model = model
        Picker(title, selection: $model.draft[scroll: setting]) {
            ForEach(ScrollStep.allCases) { step in
                if step == .original {
                    Text("Original").tag(step)
                } else {
                    Text(Int(step.rawValue), format: .number).tag(step)
                }
            }
        }
        .disabled(!model.supports(setting))
    }
}

struct WakeSection: View {
    @Environment(KeyboardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SteppedSlider(
            title: "Wake Delay",
            footer: "How long the pointer can take to respond after a pause. Shorter feels quicker and uses more battery. The default is about 38 ms; stock firmware uses about 173 ms. The connected device can choose a longer delay.",
            range: KeyboardConfig.slaveLatencyRange,
            value: $model.draft.slaveLatency
        ) { latency in
            let delay = Measurement(value: Double(latency) * 7.5, unit: UnitDuration.milliseconds)
            return delay.formatted(.measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(0))))
        }
    }
}

private struct SteppedSlider: View {
    var header: LocalizedStringKey?
    let title: LocalizedStringKey
    let footer: LocalizedStringKey
    let range: ClosedRange<Int>
    @Binding var value: Int
    let format: (Int) -> String

    var body: some View {
        Section {
            LabeledContent(title) {
                Text(format(value)).monospacedDigit()
            }
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            ) {
                Text(title)
            }
            .accessibilityValue(format(value))
        } header: {
            if let header { Text(header) }
        } footer: {
            Text(footer)
        }
    }
}
