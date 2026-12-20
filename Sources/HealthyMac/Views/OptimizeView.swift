import SwiftUI

struct OptimizeView: View {
    @Bindable var model: OptimizeModel
    @AppStorage("useTrash") private var useTrash = true
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Maintenance jobs macOS does not run on its own. Each one fixes a specific problem; none of them makes a healthy Mac faster. Pick what matches what you see.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider()
            List(model.tasks) { task in
                row(task)
            }
            Divider()
            footer
        }
        .navigationTitle("Optimize")
        .onAppear { model.measure() }
    }

    private func row(_ task: OptimizeTask) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: .member(task.id, of: $model.selected))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(model.isRunning)
            Image(systemName: task.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(task.title).fontWeight(.medium)
                    if task.needsAdmin {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Requires administrator password")
                    }
                    if task.id == "crashreports", let bytes = model.crashReportBytes {
                        Badge(text: bytes > 0 ? FileSize.format(bytes) : "Nothing to remove")
                    }
                }
                Text(task.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let effect = task.sideEffect {
                    Label(effect, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            status(model.states[task.id])
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private func status(_ state: OptimizeModel.State?) -> some View {
        switch state {
        case .running:
            ProgressView().controlSize(.small)
        case .done(let note):
            Label(note ?? "Done", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        case .failed(let reason):
            Label("Failed", systemImage: "xmark.octagon.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .help(reason)
        case nil:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Button("Recommended") { model.selectRecommended() }
                .help("Tick the quick jobs that interrupt nothing")
            Button("None") { model.selected = [] }
            Text("\(model.selected.count) of \(model.tasks.count) selected")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button {
                confirming = true
            } label: {
                if model.isRunning { ProgressView().controlSize(.small) } else { Text("Run Selected") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selected.isEmpty || model.isRunning)
            .confirmationDialog("Run \(model.selected.count) job(s)?", isPresented: $confirming) {
                Button("Run") { model.run(useTrash: useTrash) }
            } message: {
                Text(confirmationText)
            }
        }
        .padding(10)
    }

    private var confirmationText: String {
        var lines = model.selectedTasks.map { "• " + $0.title }
        if model.needsAdmin { lines.append("\nYou will be asked for the administrator password once.") }
        if !model.sideEffects.isEmpty { lines.append("\n" + model.sideEffects.joined(separator: "\n")) }
        return lines.joined(separator: "\n")
    }
}
