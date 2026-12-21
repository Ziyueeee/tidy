import SwiftUI

struct Preferences: View {
    @ObservedObject var store: Store
    var reset: ()->Void
    @State private var tab = CommandLine.arguments.contains("--memory") ? "Memory" : "General"
    @State private var actionID: UUID?
    @State private var modelID: UUID?
    @State private var error = ""
    @State private var confirm = false
    let pages = ["General","Models","Actions","Memory","Privacy"]
    let symbols = ["gearshape","cpu","wand.and.stars","brain","lock"]
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:16) {
                HStack(spacing:6) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:32,height:32)
                        .accessibilityHidden(true)
                    Text("Tidy").font(.title2.bold())
                }.padding(.horizontal,14).padding(.top,20)
                List(selection:$tab) {
                    ForEach(pages.indices,id:\.self) { i in
                        Label(pages[i],systemImage:symbols[i]).tag(pages[i])
                    }
                }.listStyle(.sidebar)
            }.frame(width:165).background(.thinMaterial)
            Divider()
            VStack(alignment:.leading,spacing:14) {
                Text(tab).font(.title2.bold())
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                ForEach(store.conflicts,id:\.self) { Text($0).foregroundStyle(.orange) }
                switch tab {
                case "Models": models
                case "Actions": actions
                case "Memory": MemorySettings(memory:store.memory,config:store.config)
                case "Privacy": privacy
                default: general
                }
                Spacer(minLength:0)
            }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.frame(minWidth:760,minHeight:600)
        .onAppear { actionID = store.config.primary; modelID = store.config.models.first?.id }
        .onReceive(Timer.publish(every:2,on:.main,in:.common).autoconnect()) { _ in
            if store.trusted != AXIsProcessTrusted() { store.trusted = AXIsProcessTrusted() }
        }
        .onChange(of:tab) { error = "" }
    }
    var general: some View {
        Form {
            if !store.lastResult.isEmpty {
                Section("Last action") { Text(store.lastResult).textSelection(.enabled) }
            }
            Section("Writing") {
                Picker("Default action",selection:$store.config.primary) {
                    if store.config.actions.isEmpty { Text("None").tag(nil as UUID?) }
                    ForEach(store.config.actions) { Text($0.name).tag(Optional($0.id)) }
                }.onChange(of:store.config.primary) { actionID = store.config.primary }
                if let i = store.config.actions.firstIndex(where:{$0.id == store.config.primary}) {
                    options(binding(for:store.config.actions[i]))
                }
            }
            Section("Setup") {
                HStack {
                    Label(store.trusted ? "Accessibility allowed" : "Accessibility required",systemImage:store.trusted ? "checkmark.circle.fill" : "exclamationmark.circle")
                    Spacer()
                    Button("Open System Settings") {
                        let opts = ["AXTrustedCheckOptionPrompt":true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                HStack {
                    Text("Model and API key")
                    Spacer()
                    Button("Configure Models") { tab = "Models" }
                }
            }
            Section("Slack check") {
                HStack {
                    Text(Store.sample).textSelection(.enabled)
                    Spacer()
                    Button("Check Slack") { store.checkSlack() }.disabled(!store.trusted)
                }
                Text("Select this exact sentence in an otherwise empty Slack draft. The check runs your default action on this sample only.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("Select text in an editor and use the action’s shortcut. Tidy sends the selection and prompt to the configured provider. Press Esc to cancel.").foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
    func binding(for action: Action) -> Binding<Action> {
        Binding(get: { store.config.actions.first { $0.id == action.id } ?? action }, set: { update in
            if let i = store.config.actions.firstIndex(where: { $0.id == action.id }) {
                store.config.actions[i] = update
            }
        })
    }
    @ViewBuilder func options(_ action: Binding<Action>) -> some View {
        LabeledContent("Shortcut") {
            ShortcutField(recorder:store.recorder,store:store,action:action.wrappedValue)
                .id(action.wrappedValue.id)
        }
        Picker("Output",selection:action.preview) {
            Text("Instant Replace").tag(false)
            Text("Preview & Replace").tag(true)
        }
    }
    var actions: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Picker("Action",selection:$actionID) {
                    if store.config.actions.isEmpty { Text("None").tag(nil as UUID?) }
                    ForEach(store.config.actions) { Text($0.name).tag(Optional($0.id)) }
                }.id(store.config.actions.map(\.id))
                Button("Add",systemImage:"plus") {
                    let a = Action(name:"New Action",prompt:"",modelID:store.config.models.first?.id,preview:true)
                    store.config.actions.append(a)
                    if store.config.primary == nil { store.config.primary = a.id }
                    actionID = a.id
                }
                Button("Delete",systemImage:"minus") {
                    store.config.actions.removeAll { $0.id == actionID }
                    if store.config.primary == actionID { store.config.primary = store.config.actions.first?.id }
                    actionID = store.config.actions.first?.id
                }.disabled(actionID == nil)
            }
            if let i = store.config.actions.firstIndex(where:{$0.id == actionID}) {
                let a = binding(for:store.config.actions[i])
                TextField("Action name",text:a.name).textFieldStyle(.roundedBorder)
                Picker("Model",selection:a.modelID) {
                    Text("Choose model").tag(nil as UUID?)
                    ForEach(store.config.models) { Text($0.title).tag(Optional($0.id)) }
                }
                HStack { options(a) }
                Text("Prompt").font(.headline)
                Editor(text:a.prompt).frame(minHeight:100)
                Playground(memory:store.memory,action:a.wrappedValue,model:store.config.models.first { $0.id == a.wrappedValue.modelID }).id(actionID)
            }
        }
    }
    var models: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Picker("Provider",selection:$modelID) {
                    if store.config.models.isEmpty { Text("None").tag(nil as UUID?) }
                    ForEach(store.config.models) { Text($0.title).tag(Optional($0.id)) }
                }.id(store.config.models.map(\.id))
                Button("Add",systemImage:"plus") {
                    let m = Model(name:"Local",base:"http://localhost:11434/v1",model:"")
                    store.config.models.append(m)
                    modelID = m.id
                }
                Button("Delete",systemImage:"minus") {
                    guard let id = modelID else { return }
                    do {
                        try Vault.set(id,"")
                        store.config.models.removeAll { $0.id == id }
                        for i in store.config.actions.indices where store.config.actions[i].modelID == id {
                            store.config.actions[i].modelID = nil
                        }
                        modelID = store.config.models.first?.id
                    } catch { self.error = error.localizedDescription }
                }.disabled(modelID == nil)
            }
            if let m = store.config.models.first(where:{$0.id == modelID}) {
                ModelForm(saved:m,draft:m) { updated in
                    if let i = store.config.models.firstIndex(where:{$0.id == updated.id}) { store.config.models[i] = updated }
                }.id(m.id)
            }
        }
    }
    var privacy: some View {
        Form {
            Section("Data") {
                Text("Your action model receives the selection, prompt and enabled context. Screen Context can include nearby messages from other people. OCR runs locally. Images aren’t saved or uploaded. Cloud providers may retain text and charge for usage.")
                Text("No writing history is saved. The last edit stays in memory for Undo. API keys are stored in your login Keychain.")
                Button("Manage Keys") { tab = "Models" }
            }
            Button("Reset Settings and Disconnect Memory…",role:.destructive) { confirm = true }
                .alert("Delete all saved settings and keys?",isPresented:$confirm) {
                    Button("Cancel",role:.cancel) {}
                    Button("Reset",role:.destructive) {
                        do {
                            reset()
                            try store.erase()
                            actionID = store.config.primary
                            modelID = store.config.models.first?.id
                        } catch { self.error = error.localizedDescription }
                    }
                }
        }.formStyle(.grouped)
    }
}
struct Editor: View {
    @Binding var text: String
    var body: some View {
        TextEditor(text:$text).font(.body).padding(6).background(.background,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).stroke(.quaternary))
    }
}
struct ModelForm: View {
    let saved: Model
    @State var draft: Model
    var save: (Model)->Void
    @State private var key = ""
    @State private var clear = false
    @State private var result = ""
    @State private var job: Task<Void,Never>?
    @State private var savedNotice = false
    func secret() throws -> String {
        if clear || saved.base != draft.base || !key.isEmpty { return key.trimmed }
        return try Vault.get(saved.id)
    }
    var body: some View {
        Form {
            Section("OpenAI compatible") {
                TextField("Display name",text:$draft.name)
                TextField("Base URL",text:$draft.base)
                TextField("Model ID",text:$draft.model)
                SecureField("API key",text:$key,prompt:Text("Leave blank to keep existing key")).disabled(clear)
                Toggle("Remove saved key",isOn:$clear).onChange(of:clear) { if clear { key = "" } }
                if draft.base != saved.base { Text("New endpoint. Enter a new key if required.").foregroundStyle(.orange) }
            }
            Section {
                HStack {
                    Button(job == nil ? "Test Connection" : "Cancel") {
                        if let job { job.cancel(); self.job = nil; result = "Cancelled"; return }
                        result = "Testing…"
                        job = Task {
                            defer { if !Task.isCancelled { job = nil } }
                            do {
                                _ = try await Chat().run(draft,key:secret(),prompt:"Return only OK.",input:"Connection test")
                                if !Task.isCancelled { result = "Connected to " + draft.model }
                            } catch { if !Task.isCancelled { result = error.localizedDescription } }
                        }
                    }
                    Spacer()
                    Button("Save") {
                        do {
                            _ = try draft.endpoint()
                            try Vault.set(saved.id,secret())
                            save(draft)
                            savedNotice = !key.isEmpty
                            key = ""
                            clear = false
                            result = "Saved"
                        } catch { result = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(job != nil)
                }
                if !result.isEmpty { Text(result) }
            }
            Text("Include /v1 when required. Test Connection sends a short request using the values above. Save before switching models.").foregroundStyle(.secondary)
        }.formStyle(.grouped)
        .onChange(of:draft) { old,new in
            if old.base != new.base { key = "" }
            job?.cancel(); job = nil; result = ""
        }.onChange(of:key) { job?.cancel(); job = nil; if !savedNotice { result = "" }; savedNotice = false }
        .onDisappear { job?.cancel() }
    }
}
struct Playground: View {
    let memory: MemoryStore
    let action: Action
    let model: Model?
    @State private var input = ""
    @State private var output = ""
    @State private var job: Task<Void,Never>?
    var body: some View {
        HStack {
            Text("Playground").font(.headline)
            Spacer()
            Button(job == nil ? "Test Action" : "Cancel") {
                if let job { job.cancel(); self.job = nil; output = "Cancelled"; return }
                guard let model else { return }
                output = "Processing…"
                job = Task {
                    defer { if !Task.isCancelled { job = nil } }
                    do {
                        let result = try await MemoryWriter(memory:memory).run(model,key:Vault.get(model.id),prompt:action.prompt,input:input)
                        if !Task.isCancelled { output = result }
                    } catch { if !Task.isCancelled { output = error.localizedDescription } }
                }
            }.disabled(job == nil && (model == nil || input.trimmed.isEmpty || action.prompt.trimmed.isEmpty))
        }
        HStack(alignment:.top) {
            VStack(alignment:.leading) { Text("Input"); Editor(text:$input) }
            VStack(alignment:.leading) {
                Text("Output")
                ScrollView { Text(output).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.padding(8).background(.quaternary,in:RoundedRectangle(cornerRadius:7))
            }
        }.frame(height:150).onDisappear { job?.cancel() }
    }
}
