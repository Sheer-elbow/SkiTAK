import SwiftUI

/// Chooses the base map and what is drawn over it
struct LayersSheet: View {
    @Binding var base: String
    @Binding var slopes: Bool
    @Binding var routes: Bool
    @Binding var pistes: Bool
    let onGo: (SkiArea) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Map") {
                    ForEach(MapLayers.bases) { layer in
                        Button { base = layer.id } label: {
                            HStack {
                                title(of: layer)
                                Spacer()
                                if base == layer.id {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(base == layer.id ? .isSelected : [])
                    }
                }
                Section {
                    Toggle(isOn: $pistes) { title(of: MapLayers.pistes) }
                    Toggle(isOn: $slopes) { title(of: MapLayers.slopes) }
                    Toggle(isOn: $routes) { title(of: MapLayers.routes) }
                } header: {
                    Text("Show on the map")
                } footer: {
                    Text("Without a signal, the piste map shows wherever the others can't load. Pick it above to see only that.")
                }
                Section {
                    ForEach(SkiArea.all) { area in
                        Button(area.name) {
                            onGo(area)
                            dismiss()
                        }
                    }
                } header: {
                    Text("Go to")
                } footer: {
                    Text("Heights: © IGN and © Regione Piemonte (CC BY 4.0)")
                }
            }
            .navigationTitle("Map layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func title(of layer: MapLayer) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(layer.name)
            Text(layer.detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}
