import SwiftUI

@main
struct PyroclastMain {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first?.hasPrefix("--") == true {
            do { try LabCommandLine.run(args) }
            catch {
                FileHandle.standardError.write(Data("Pyroclast: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        } else {
            PyroclastApp.main()
        }
    }
}

private struct PyroclastApp: App {
    @StateObject private var lab = LabController()

    var body: some Scene {
        Window("Pyroclast", id: "lab") {
            LabView(lab: lab)
        }
        .defaultSize(width: 1340, height: 810)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Load Configuration…", action: lab.loadPreset).keyboardShortcut("o")
                Button("Save Configuration…", action: lab.savePreset).keyboardShortcut("s")
            }
        }
    }
}
