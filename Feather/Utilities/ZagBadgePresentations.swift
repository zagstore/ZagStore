/// Presenters dismiss independently, including when a toolbar leaves the hierarchy.
struct ZagBadgePresentations {
	private var presenters: Set<String> = []
	var isPresented: Bool { !presenters.isEmpty }

	mutating func set(_ id: String, presented: Bool) {
		if presented { presenters.insert(id) } else { presenters.remove(id) }
	}
}
