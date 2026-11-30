import SwiftUI
import MapKit

/// Apple Maps address suggestions as you type. Only what you type goes to Apple; nothing about your car.
@MainActor
final class AddressSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" { didSet { update() } }
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    @Published private(set) var failed = false
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .address
    }

    private func update() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { completer.cancel(); results = []; failed = false; return }
        completer.queryFragment = text
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated {
            results = Array(completer.results.prefix(5))
            failed = false
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { failed = true }
    }

    /// Where a suggestion is, with the address as the owner saw it.
    func place(for completion: MKLocalSearchCompletion) async throws -> HomePlace {
        let response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
        guard let item = response.mapItems.first else { throw HomeRequest.Problem.place }
        let coordinate: CLLocationCoordinate2D
        if #available(iOS 26, *) { coordinate = item.location.coordinate } else { coordinate = item.placemark.coordinate }
        let label = [completion.title, completion.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
        let place = HomePlace(latitude: coordinate.latitude, longitude: coordinate.longitude, label: label)
        try place.validate()
        return place
    }
}

/// Type your address, pick it from the list, and see it on a map.
struct HomeAddressPicker: View {
    @Binding var place: HomePlace?
    /// True while the owner is typing, so a screen can make room for the suggestions.
    var searching: Binding<Bool>? = nil
    /// Put the cursor in the field as soon as it shows (the Settings sheet, opened to type an address).
    var autofocus = false
    @StateObject private var search = AddressSearch()
    @State private var resolving: MKLocalSearchCompletion?
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let place {
                chosen(place)
            } else {
                field
                if !search.results.isEmpty { suggestions }
                if let message = problem ?? (search.failed ? "Apple Maps couldn't find that address. Check it and try again." : nil) {
                    Text(message).sparcFont(13).foregroundStyle(SPARCTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(.snappy, value: place)
        .animation(.snappy, value: search.results)
        .onChange(of: focused) { _, value in withAnimation(.snappy) { searching?.wrappedValue = value } }
        .task {
            guard autofocus, place == nil else { return }
            // A sheet takes the cursor only once it has finished sliding up.
            try? await Task.sleep(for: .milliseconds(450))
            focused = true
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(SPARCTheme.tertiary).accessibilityHidden(true)
            TextField("", text: $search.query, prompt: Text("Search your home address").foregroundStyle(Color(white: 0.42)))
                .sparcFont(16)
                .textContentType(.fullStreetAddress)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .accessibilityLabel("Home address")
                .accessibilityIdentifier("home.address")
            if !search.query.isEmpty {
                Button { search.query = ""; problem = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(SPARCTheme.tertiary)
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .sparcSurface(radius: 18)
    }

    private var suggestions: some View {
        VStack(spacing: 0) {
            ForEach(Array(search.results.enumerated()), id: \.offset) { index, completion in
                if index > 0 { Rectangle().fill(SPARCTheme.line).frame(height: 1).padding(.leading, 52) }
                Button { Task { await pick(completion) } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "mappin.circle.fill").font(.system(size: 22)).foregroundStyle(SPARCTheme.spark)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(completion.title).sparcFont(15, weight: .semibold).lineLimit(1)
                            if !completion.subtitle.isEmpty {
                                Text(completion.subtitle).sparcFont(13).foregroundStyle(SPARCTheme.muted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        if resolving == completion { ProgressView().tint(SPARCTheme.spark) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SPARCPressStyle())
                .disabled(resolving != nil)
                .accessibilityIdentifier("home.suggestion.\(index)")
            }
        }
        .sparcSurface(radius: 18)
    }

    private func chosen(_ place: HomePlace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HomeMapPreview(place: place)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "house.fill").foregroundStyle(SPARCTheme.spark).accessibilityHidden(true)
                Text(place.cleanLabel ?? "Your home").sparcFont(15, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Change") { self.place = nil; search.query = "" }
                    .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                    .frame(minHeight: 30)
                    .accessibilityIdentifier("home.change")
            }
            .accessibilityElement(children: .contain)
        }
        .padding(12)
        .sparcSurface(radius: 24)
    }

    private func pick(_ completion: MKLocalSearchCompletion) async {
        focused = false
        problem = nil
        resolving = completion
        defer { resolving = nil }
        do { place = try await search.place(for: completion) }
        catch { problem = "Apple Maps couldn't place that address. Try another one from the list." }
    }
}

/// A still map of home with a house pin.
struct HomeMapPreview: View {
    let place: HomePlace

    var body: some View {
        let center = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 450, longitudinalMeters: 450)),
            interactionModes: []) {
            Marker("Home", systemImage: "house.fill", coordinate: center).tint(SPARCTheme.spark)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: 168)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .allowsHitTesting(false)
        .id("\(place.latitude),\(place.longitude)")
        .accessibilityElement()
        .accessibilityLabel("Map of your home")
    }
}

/// Tesla's Vehicle Location is off: SPARC can save home but can't see where the car is, so it says so and offers
/// the fix (sign in with Tesla again and allow it).
struct TeslaLocationNote: View {
    @EnvironmentObject private var store: AppStore
    var carName: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "location.slash.fill").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(SPARCTheme.warning).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow Location in Tesla").sparcFont(15, weight: .semibold)
                Text("Tesla's Vehicle Location permission is off, so SPARC can't see where \(carName) is parked yet. Until you allow it, every plug-in counts as home.")
                    .sparcFont(13).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                Button(store.teslaAuthorizationInProgress ? "Finish signing in to Tesla" : "Allow in Tesla") {
                    Task { await store.authorizeTesla(freshSignIn: true); await store.refresh() }
                }
                .sparcFont(14, weight: .semibold).foregroundStyle(SPARCTheme.spark)
                .frame(minHeight: 40)
                .disabled(store.teslaAuthorizationInProgress)
                .accessibilityIdentifier("home.allowLocation")
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sparcSurface(radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.locationOff")
    }
}

/// Settings: change home by its address.
struct HomeAddressSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var place: HomePlace?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("SPARC compares your Tesla with this address. Your iPhone only learns whether the car is home, and how far away when it isn't.")
                        .sparcFont(14).foregroundStyle(SPARCTheme.muted).fixedSize(horizontal: false, vertical: true)
                    HomeAddressPicker(place: $place, autofocus: true)
                    if let message = store.errorMessage {
                        Text(message).sparcFont(13).foregroundStyle(SPARCTheme.dangerText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(SPARCTheme.background.ignoresSafeArea())
            .navigationTitle("Home address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        Task {
                            saving = true
                            await store.saveTeslaHome(place)
                            saving = false
                            if store.errorMessage == nil { dismiss() }
                        }
                    }
                    .disabled(place == nil || saving)
                    .accessibilityIdentifier("home.save")
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(SPARCTheme.spark)
        .onAppear { store.errorMessage = nil }
    }
}
