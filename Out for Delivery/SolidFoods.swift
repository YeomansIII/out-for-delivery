//
//  SolidFoods.swift
//  Out for Delivery
//
//  The value types behind the solid-food log (Epic 18): a food and its allergens, and the
//  history of foods and allergens built from every meal. Pure logic, so callers map
//  `SolidMeal` managed objects to `MealRecord` on the main actor.
//
//  The history states what was logged. It never says what to offer next, and it never
//  says that a food caused a reaction, only that one was recorded at the same meal.
//

import Foundation

/// The nine major food allergens under US labeling law.
nonisolated enum Allergen: String, CaseIterable, Identifiable, Sendable {
    case milk, egg, peanut, treeNut, wheat, soy, sesame, fish, shellfish

    var id: Self { self }

    var label: String {
        switch self {
        case .milk: "Milk"
        case .egg: "Egg"
        case .peanut: "Peanut"
        case .treeNut: "Tree nuts"
        case .wheat: "Wheat"
        case .soy: "Soy"
        case .sesame: "Sesame"
        case .fish: "Fish"
        case .shellfish: "Shellfish"
        }
    }

    /// Whole words in a food's name that point to this allergen.
    private var words: Set<String> {
        switch self {
        case .milk: ["milk", "yogurt", "yoghurt", "cheese", "butter", "cream", "kefir",
                     "cheddar", "mozzarella", "ricotta", "parmesan"]
        case .egg: ["egg", "eggs", "omelet", "omelette"]
        case .peanut: ["peanut", "peanuts"]
        case .treeNut: ["almond", "almonds", "cashew", "cashews", "walnut", "walnuts", "pecan", "pecans",
                        "pistachio", "pistachios", "hazelnut", "hazelnuts", "macadamia"]
        case .wheat: ["wheat", "bread", "toast", "pasta", "noodles", "couscous", "cracker", "crackers"]
        case .soy: ["soy", "soya", "tofu", "edamame", "tempeh"]
        case .sesame: ["sesame", "tahini", "hummus"]
        case .fish: ["fish", "salmon", "tuna", "cod", "tilapia", "trout", "sardine", "sardines", "haddock", "halibut"]
        case .shellfish: ["shellfish", "shrimp", "prawn", "prawns", "crab", "lobster"]
        }
    }

    /// With one of these words in the name, "milk", "butter" or "cream" is not dairy.
    private static let nonDairyWords: Set<String> = [
        "breast", "almond", "cashew", "coconut", "oat", "rice", "soy", "soya", "peanut", "hazelnut",
        "walnut", "pecan", "pistachio", "macadamia", "nut", "seed", "sunflower", "apple", "vegan",
    ]

    /// A first guess from a food's name, for the caregiver to correct. It only knows
    /// plain names: "Pancakes" gives nothing, because recipes differ.
    static func suggested(for name: String) -> Set<Allergen> {
        let found = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
        return Set(allCases.filter { allergen in
            var matches = allergen.words.intersection(found)
            if allergen == .milk, !found.isDisjoint(with: nonDairyWords) {
                matches.subtract(["milk", "butter", "cream"])
            }
            return !matches.isEmpty
        })
    }
}

/// One food in a meal.
nonisolated struct SolidFood: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var allergens: Set<Allergen>

    /// Foods are the same when their names match, ignoring case.
    var id: String { Self.key(name) }

    init(name: String, allergens: Set<Allergen> = []) {
        self.name = name
        self.allergens = allergens
    }

    private static func key(_ name: String) -> String { name.lowercased() }

    // MARK: Storage

    private enum CodingKeys: String, CodingKey { case name, allergens }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        // Skip allergens this version does not know rather than losing the food.
        let raws = try container.decodeIfPresent([String].self, forKey: .allergens) ?? []
        allergens = Set(raws.compactMap(Allergen.init(rawValue:)))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(Allergen.allCases.filter(allergens.contains).map(\.rawValue), forKey: .allergens)
    }

    static func decode(_ raw: String?) -> [SolidFood] {
        guard let raw else { return [] }
        return (try? JSONDecoder().decode([SolidFood].self, from: Data(raw.utf8))) ?? []
    }

    static func encode(_ foods: [SolidFood]) -> String? {
        guard !foods.isEmpty, let data = try? JSONEncoder().encode(foods) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Entry

    /// Splits typed text into food names: "banana,  oat  cereal" is Banana and Oat cereal.
    static func names(from text: String) -> [String] {
        text.split { $0 == "," || $0.isNewline }.compactMap { part in
            let name = part.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return name.isEmpty ? nil : name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    /// `foods` with everything in `text` added. A food offered before keeps its earlier
    /// spelling and allergens; a new one gets a first guess. Repeats are ignored.
    static func adding(_ text: String, to foods: [SolidFood], history: [FoodHistory]) -> [SolidFood] {
        names(from: text).reduce(into: foods) { result, name in
            let id = key(name)
            guard !result.contains(where: { $0.id == id }) else { return }
            result.append(history.first { $0.id == id }?.food
                          ?? SolidFood(name: name, allergens: Allergen.suggested(for: name)))
        }
    }
}

/// How the baby took to a meal, picked as one of three faces. It is an opinion only: a
/// disliked food may still have been eaten, so it does not change what the history counts.
nonisolated enum MealLiking: String, CaseIterable, Identifiable, Sendable {
    case liked, neutral, disliked

    var id: Self { self }

    var face: String {
        switch self {
        case .liked: "🙂"
        case .neutral: "😐"
        case .disliked: "🙁"
        }
    }

    var label: String {
        switch self {
        case .liked: "Liked it"
        case .neutral: "It was OK"
        case .disliked: "Didn’t like it"
        }
    }
}

/// Something a caregiver saw after a meal. A record only.
nonisolated enum FoodReaction: String, CaseIterable, Identifiable, Sendable {
    case rash, swelling, vomiting, diarrhea, breathing, other

    var id: Self { self }

    var label: String {
        switch self {
        case .rash: "Rash or hives"
        case .swelling: "Swelling"
        case .vomiting: "Vomiting"
        case .diarrhea: "Diarrhea"
        case .breathing: "Coughing or trouble breathing"
        case .other: "Other reaction"
        }
    }

    /// The labels on one line in a fixed order, or nil for none.
    static func names(_ reactions: Set<FoodReaction>) -> String? {
        reactions.isEmpty ? nil : allCases.filter(reactions.contains).map(\.label).joined(separator: ", ")
    }
}

/// What the history needs from a meal, as plain values.
nonisolated struct MealRecord: Equatable, Sendable {
    var date: Date
    var foods: [SolidFood]
    var reactions: Set<FoodReaction> = []
}

/// Everything logged about one food.
nonisolated struct FoodHistory: Equatable, Identifiable, Sendable {
    /// The latest spelling and allergens.
    var food: SolidFood
    var firstOffered: Date
    var lastOffered: Date
    var timesOffered = 0
    /// Reactions recorded at any meal that included it.
    var reactions: Set<FoodReaction> = []

    var id: String { food.id }

    /// Every food in `meals`, most recently offered first.
    static func all(from meals: [MealRecord]) -> [FoodHistory] {
        var byID: [String: FoodHistory] = [:]
        for meal in meals.sorted(by: { $0.date < $1.date }) {
            for food in meal.foods {
                var entry = byID[food.id]
                    ?? FoodHistory(food: food, firstOffered: meal.date, lastOffered: meal.date)
                entry.food = food
                entry.lastOffered = meal.date
                entry.timesOffered += 1
                entry.reactions.formUnion(meal.reactions)
                byID[food.id] = entry
            }
        }
        return byID.values.sorted {
            $0.lastOffered == $1.lastOffered ? $0.id < $1.id : $0.lastOffered > $1.lastOffered
        }
    }
}

/// Everything logged about one allergen.
nonisolated struct AllergenHistory: Equatable, Identifiable, Sendable {
    var allergen: Allergen
    /// nil when no logged meal contained it.
    var firstOffered: Date?
    /// Meals that contained it.
    var timesOffered: Int
    var reactions: Set<FoodReaction>

    var id: Allergen { allergen }

    /// One entry for every allergen, logged or not, in a fixed order.
    static func all(from meals: [MealRecord]) -> [AllergenHistory] {
        Allergen.allCases.map { allergen in
            let matching = meals.filter { $0.foods.contains { $0.allergens.contains(allergen) } }
            return AllergenHistory(allergen: allergen,
                                   firstOffered: matching.map(\.date).min(),
                                   timesOffered: matching.count,
                                   reactions: matching.reduce(into: []) { $0.formUnion($1.reactions) })
        }
    }
}
