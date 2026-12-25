import Foundation

/// The named-sport catalogue for the workout pickers (manual add/edit + live tracking), the Apple-side
/// mirror of Android's `WorkoutSport.all` (built from `ExerciseTypes.NAMES` + `EXTRA`). The two lists
/// MUST stay in lockstep , the stored `WorkoutRow.sport` is a cross-platform value (it round-trips
/// through CSV / Apple-Health export), so a sport named here must read identically on Android and
/// vice-versa.
///
/// Apple has no Health Connect, so unlike Android we carry no exercise-type int , just the display
/// name and whether a route makes sense (drives the "· GPS" hint and a sensible GPS default, parity
/// with Android's `Sport.isDistanceSport`). The names are DATA, not UI literals: they're persisted
/// verbatim as the sport label and must never be localised (a translated name would split one sport
/// into two). Free-text stays allowed everywhere , this catalogue is the suggestion set, not a
/// whitelist (#519).
enum WorkoutCatalog {

    /// One selectable activity. `name` is the verbatim stored/display label.
    struct Sport: Identifiable, Hashable {
        let name: String
        /// Types where a route makes sense → GPS hint / default on.
        let isDistanceSport: Bool
        var id: String { name }
    }

    /// Ordered to match Android `WorkoutSport.all`: common / distance first, the rest, the EXTRA
    /// sports HC has no type for (Padel , #77/#152), then the generic "Other" last. Distance flags
    /// mirror Android `ExerciseTypes.DISTANCE_TYPES`.
    static let all: [Sport] = [
        Sport(name: "Running", isDistanceSport: true),
        Sport(name: "Walking", isDistanceSport: true),
        Sport(name: "Hiking", isDistanceSport: true),
        Sport(name: "Cycling", isDistanceSport: true),
        Sport(name: "Open-water swim", isDistanceSport: true),
        Sport(name: "Rowing", isDistanceSport: true),
        // No separate Treadmill run / Treadmill walk: Running and Walking carry a "Track route" switch on the start screen, and
        // with it off the session records no GPS (a treadmill). Old rows saved under those names are folded into Running / Walking.
        Sport(name: "Indoor cycle", isDistanceSport: false),
        Sport(name: "Pool swim", isDistanceSport: false),
        Sport(name: "Row machine", isDistanceSport: false),
        Sport(name: "Elliptical", isDistanceSport: false),
        Sport(name: "Strength Training", isDistanceSport: false),
        // Bodybuilding (#714). A strength-style session with no route, so GPS off.
        Sport(name: "Bodybuilding", isDistanceSport: false),
        Sport(name: "Weightlifting", isDistanceSport: false),
        Sport(name: "HIIT", isDistanceSport: false),
        Sport(name: "Yoga", isDistanceSport: false),
        Sport(name: "Pilates", isDistanceSport: false),
        Sport(name: "Boxing", isDistanceSport: false),
        Sport(name: "Basketball", isDistanceSport: false),
        Sport(name: "Soccer", isDistanceSport: false),
        Sport(name: "Baseball", isDistanceSport: false),
        Sport(name: "Badminton", isDistanceSport: false),
        Sport(name: "Tennis", isDistanceSport: false),
        Sport(name: "Squash", isDistanceSport: false),
        Sport(name: "Racquetball", isDistanceSport: false),
        Sport(name: "Table tennis", isDistanceSport: false),
        Sport(name: "Volleyball", isDistanceSport: false),
        // Martial arts covers the user-requested Jiu-Jitsu plus karate/judo/MMA etc. (#768)
        Sport(name: "Martial arts", isDistanceSport: false),
        Sport(name: "Dancing", isDistanceSport: false),
        Sport(name: "Golf", isDistanceSport: false),
        Sport(name: "Climbing", isDistanceSport: false),
        Sport(name: "Stretching", isDistanceSport: false),
        // Snow sports cover ground → a route makes sense, so GPS defaults on. (#768)
        Sport(name: "Skiing", isDistanceSport: true),
        Sport(name: "Snowboarding", isDistanceSport: true),
        // EXTRA , no Health Connect type, still first-class here. (#77/#152, #768)
        Sport(name: "Padel", isDistanceSport: false),
        Sport(name: "Pickleball", isDistanceSport: false),
        // Bowling (D#850): light lane sport, no route, so GPS stays off.
        Sport(name: "Bowling", isDistanceSport: false),
        // #222 follow-up batch. Names + distance flags kept byte-identical to Android
        // WorkoutSport / ExerciseTypes (Ice Hockey closes a pre-existing Android-only gap). Only the
        // native-HC distance sports (paddling/sailing/skating/snowshoeing) default GPS on.
        Sport(name: "Ice Hockey", isDistanceSport: false),
        Sport(name: "American football", isDistanceSport: false),
        Sport(name: "Australian rules football", isDistanceSport: false),
        Sport(name: "Functional fitness", isDistanceSport: false),
        Sport(name: "Rugby", isDistanceSport: false),
        Sport(name: "Cricket", isDistanceSport: false),
        Sport(name: "Softball", isDistanceSport: false),
        Sport(name: "Handball", isDistanceSport: false),
        Sport(name: "Water polo", isDistanceSport: false),
        Sport(name: "Frisbee", isDistanceSport: false),
        Sport(name: "Surfing", isDistanceSport: false),
        Sport(name: "Kayaking", isDistanceSport: true),
        Sport(name: "Sailing", isDistanceSport: true),
        Sport(name: "Scuba diving", isDistanceSport: false),
        Sport(name: "Ice skating", isDistanceSport: false),
        Sport(name: "Inline skating", isDistanceSport: true),
        Sport(name: "Snowshoeing", isDistanceSport: true),
        Sport(name: "Gymnastics", isDistanceSport: false),
        Sport(name: "Fencing", isDistanceSport: false),
        Sport(name: "Stair climber", isDistanceSport: false),
        Sport(name: "Lacrosse", isDistanceSport: false),
        Sport(name: "Field hockey", isDistanceSport: false),
        Sport(name: "CrossFit", isDistanceSport: false),
        Sport(name: "Kickboxing", isDistanceSport: false),
        Sport(name: "Mountain biking", isDistanceSport: false),
        Sport(name: "Skateboarding", isDistanceSport: false),
        Sport(name: "Stand-up paddleboard", isDistanceSport: false),
        Sport(name: "Spinning", isDistanceSport: false),
        // Air bike: a stationary bike, so no route and GPS stays off.
        Sport(name: "Assault bike", isDistanceSport: false),
        Sport(name: "Jump rope", isDistanceSport: false),
        Sport(name: "Powerlifting", isDistanceSport: false),
        // Long-tail batch (names byte-identical to Android EXTRA). All map to a fallback HC type, GPS off.
        Sport(name: "Rucking", isDistanceSport: false),
        Sport(name: "Sand volleyball", isDistanceSport: false),
        Sport(name: "Archery", isDistanceSport: false),
        Sport(name: "Fishing", isDistanceSport: false),
        Sport(name: "Curling", isDistanceSport: false),
        Sport(name: "Netball", isDistanceSport: false),
        Sport(name: "Gaelic football", isDistanceSport: false),
        Sport(name: "Spikeball", isDistanceSport: false),
        // WHOOP-parity batch: activities in WHOOP's catalogue NOOP lacked. All ride EXTRA on Android
        // (no dedicated HC type) so GPS defaults off, like every other extra. Ordered to match.
        Sport(name: "Meditation", isDistanceSport: false),
        Sport(name: "Horseback riding", isDistanceSport: false),
        Sport(name: "Wheelchair", isDistanceSport: false),
        Sport(name: "Gaming", isDistanceSport: false),
        Sport(name: "Motor racing", isDistanceSport: false),
        // Asked for by a user. GPS off to match Android, where every EXTRA sport is built with
        // isDistanceSport = false regardless of whether it has a route (Mountain biking and Rucking
        // sit the same way). Worth revisiting for all of them together rather than singling this out.
        Sport(name: "Nordic walking", isDistanceSport: false),
        // WHOOP-parity batch 2 (twin of ExerciseTypes EXTRA). GPS off throughout, matching the
        // Android EXTRA convention.
        Sport(name: "Ballet", isDistanceSport: false),
        Sport(name: "Billiards", isDistanceSport: false),
        Sport(name: "Breakdancing", isDistanceSport: false),
        Sport(name: "Cheerleading", isDistanceSport: false),
        Sport(name: "Darts", isDistanceSport: false),
        Sport(name: "Disc golf", isDistanceSport: false),
        Sport(name: "Hurling/Camogie", isDistanceSport: false),
        Sport(name: "Jiu jitsu", isDistanceSport: false),
        Sport(name: "Judo", isDistanceSport: false),
        Sport(name: "Kiteboarding", isDistanceSport: false),
        Sport(name: "Motocross", isDistanceSport: false),
        Sport(name: "Muay Thai", isDistanceSport: false),
        Sport(name: "Paintball", isDistanceSport: false),
        Sport(name: "Parkour", isDistanceSport: false),
        Sport(name: "Polo", isDistanceSport: false),
        Sport(name: "Skydiving", isDistanceSport: false),
        // Additional activities backed by the existing WHOOP activity icon set.
        Sport(name: "Barre", isDistanceSport: false),
        Sport(name: "Barre3", isDistanceSport: false),
        Sport(name: "Barry's", isDistanceSport: false),
        Sport(name: "Bartending", isDistanceSport: false),
        Sport(name: "Bouldering", isDistanceSport: false),
        Sport(name: "Box Fitness", isDistanceSport: false),
        Sport(name: "Caddying", isDistanceSport: false),
        Sport(name: "Canoeing", isDistanceSport: true),
        Sport(name: "Chess", isDistanceSport: false),
        Sport(name: "Circus Arts", isDistanceSport: false),
        Sport(name: "Cleaning", isDistanceSport: false),
        Sport(name: "Coaching", isDistanceSport: false),
        Sport(name: "Commuting", isDistanceSport: false),
        Sport(name: "Cooking", isDistanceSport: false),
        Sport(name: "Cross-country Skiing", isDistanceSport: true),
        Sport(name: "Dedicated Parenting", isDistanceSport: false),
        Sport(name: "DJ", isDistanceSport: false),
        Sport(name: "Dog Walking", isDistanceSport: true),
        Sport(name: "Driving", isDistanceSport: false),
        Sport(name: "Duathlon", isDistanceSport: true),
        Sport(name: "F45 Training", isDistanceSport: false),
        Sport(name: "Firefighting", isDistanceSport: false),
        Sport(name: "Freediving", isDistanceSport: false),
        Sport(name: "Hacky Sack", isDistanceSport: false),
        Sport(name: "Hand Cycling", isDistanceSport: true),
        Sport(name: "High Stress Work", isDistanceSport: false),
        Sport(name: "Hot Dog Challenge", isDistanceSport: false),
        Sport(name: "Hot Yoga", isDistanceSport: false),
        Sport(name: "Jet Skiing", isDistanceSport: true),
        Sport(name: "Kickball", isDistanceSport: false),
        Sport(name: "WHOOP Labs", isDistanceSport: false),
        Sport(name: "WHOOP Labs Driving", isDistanceSport: false),
        Sport(name: "Manual Labor", isDistanceSport: false),
        Sport(name: "Mountaineering", isDistanceSport: true),
        Sport(name: "Musical Performance", isDistanceSport: false),
        Sport(name: "Nursing A Baby", isDistanceSport: false),
        Sport(name: "Obstacle Course Racing", isDistanceSport: true),
        Sport(name: "Operations Flying", isDistanceSport: false),
        Sport(name: "Operations Medical", isDistanceSport: false),
        Sport(name: "Operations Tactical", isDistanceSport: false),
        Sport(name: "Operations Water", isDistanceSport: false),
        Sport(name: "Paddle Tennis", isDistanceSport: false),
        Sport(name: "Paddleboarding", isDistanceSport: true),
        Sport(name: "Poker", isDistanceSport: false),
        Sport(name: "Public Speaking", isDistanceSport: false),
        Sport(name: "Pumping", isDistanceSport: false),
        Sport(name: "Race Walking", isDistanceSport: true),
        Sport(name: "Refereeing", isDistanceSport: false),
        Sport(name: "Reformer Pilates", isDistanceSport: false),
        Sport(name: "Roller Hockey", isDistanceSport: false),
        Sport(name: "Scootering", isDistanceSport: true),
        Sport(name: "Sculpt Yoga", isDistanceSport: false),
        Sport(name: "Ski Erg", isDistanceSport: false),
        Sport(name: "Ski Touring", isDistanceSport: true),
        Sport(name: "Snow Shoveling", isDistanceSport: false),
        Sport(name: "Solidcore", isDistanceSport: false),
        Sport(name: "Sport Fishing", isDistanceSport: false),
        Sport(name: "Sprint Training", isDistanceSport: false),
        Sport(name: "Stadium Steps", isDistanceSport: false),
        Sport(name: "Stage Performance", isDistanceSport: false),
        Sport(name: "Stroller Jogging", isDistanceSport: true),
        Sport(name: "Stroller Walking", isDistanceSport: true),
        Sport(name: "Taekwondo", isDistanceSport: false),
        Sport(name: "Thrill Ride", isDistanceSport: false),
        Sport(name: "Toddler Wearing", isDistanceSport: false),
        Sport(name: "Track And Field", isDistanceSport: true),
        Sport(name: "Trail Running", isDistanceSport: true),
        Sport(name: "Trampoline", isDistanceSport: false),
        Sport(name: "Triathlon", isDistanceSport: true),
        Sport(name: "Unicycling", isDistanceSport: true),
        Sport(name: "Vagus Nerve Stimulation", isDistanceSport: false),
        Sport(name: "Vertical Climber", isDistanceSport: false),
        Sport(name: "Wakeboarding", isDistanceSport: true),
        Sport(name: "Watching Sports", isDistanceSport: false),
        Sport(name: "Water Aerobics", isDistanceSport: false),
        Sport(name: "Water Skiing", isDistanceSport: true),
        Sport(name: "Winter Biathlon", isDistanceSport: true),
        Sport(name: "Woodchopping", isDistanceSport: false),
        Sport(name: "Wrestling", isDistanceSport: false),
        Sport(name: "Yard Work / Gardening", isDistanceSport: false),
        Sport(name: "Other", isDistanceSport: false),
    ]

    /// The default sport for a live workout when the user starts one without picking , the generic
    /// "Other", matching Android `WorkoutSport.default`. (The auto-detector relabels detected bouts;
    /// this is only the manual-start fallback.)
    static let defaultSportName = "Other"

    /// Case-insensitive lookup of the suggestion matching a (possibly free-typed) label, or nil for
    /// an off-catalogue sport , which is still valid, just not in the suggestion set.
    static func sport(named name: String) -> Sport? {
        let q = name.trimmingCharacters(in: .whitespaces)
        if WorkoutSource.canonicalSport(q) == "Strength Training" { return all.first { $0.name == "Strength Training" } }
        return all.first { $0.name.caseInsensitiveCompare(q) == .orderedSame }
    }

    /// Catalogue filtered by a search query (empty → the whole list). Names only, case-insensitive.
    /// Searching an alternate strength label still returns the single canonical Strength Training activity.
    static func matching(_ query: String) -> [Sport] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        if WorkoutSource.canonicalSport(q) == "Strength Training" { return all.filter { $0.name == "Strength Training" } }
        return all.filter { $0.name.range(of: q, options: .caseInsensitive) != nil }
    }

    /// Sports where a step count is meaningful , feet on the ground , so the workout summary can show
    /// steps (#398). Deliberately narrow: running, walking and hiking (with or without a route), NOT cycling/rowing/
    /// swimming (no footfalls) or gym/court sports (a step tally would be noise). Kept in lockstep with
    /// the Android `WorkoutCatalog.ON_FOOT_SPORTS`.
    static let onFootSportNames: Set<String> = [
        "Running", "Walking", "Hiking",
    ]

    /// Whether `sportName` (a catalogue name, possibly free-typed) is an on-foot sport that should show a
    /// step count. Case-insensitive, whitespace-trimmed.
    static func isOnFoot(_ sportName: String) -> Bool {
        let q = sportName.trimmingCharacters(in: .whitespaces)
        return onFootSportNames.contains { $0.caseInsensitiveCompare(q) == .orderedSame }
    }

    /// Whether the summary shows Steps for this sport, and so whether the count is kept on the workout. The one rule for both.
    static func tracksSteps(_ sportName: String) -> Bool {
        let s = sportName.lowercased().trimmingCharacters(in: .whitespaces)
        if s.contains("treadmill") { return true }
        if s.contains("swim") || (s.contains("row") && !s.contains("arrow")) || s.contains("cycl") || s.contains("bik") || s.contains("spinning") { return false }
        return isOnFoot(sportName) || [
            "ruck", "trek", "nordic", "snowshoe", "walk", "run", "hik",
            "dog walk", "race walk", "stroller walk", "stroller jog", "stadium step"
        ].contains { s.contains($0) }
    }

    /// Sports that record a route and so show the "Track route" switch on the start screen. GPS is on by default; switching it off
    /// records no location (a treadmill or an indoor session).
    static func canTrackRoute(_ sportName: String) -> Bool {
        sport(named: sportName)?.isDistanceSport ?? false
    }

    /// Whether a distance can still be worked out from steps when the route is off (feet on the ground), as on a treadmill.
    static func estimatesDistanceFromSteps(_ sportName: String) -> Bool {
        isOnFoot(sportName)
    }
}
