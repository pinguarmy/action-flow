enum SidebarSection: String, CaseIterable, Identifiable {
    case rules, activity, permissions, settings, gestureLab

    var id: Self { self }
    var title: String {
        switch self {
        case .rules: return "Rules"
        case .activity: return "Activity"
        case .permissions: return "Permissions"
        case .settings: return "Settings"
        case .gestureLab: return "Gesture Lab"
        }
    }
    var systemImage: String {
        switch self {
        case .rules: return "slider.horizontal.3"
        case .activity: return "clock.arrow.circlepath"
        case .permissions: return "hand.raised"
        case .settings: return "gearshape"
        case .gestureLab: return "hand.draw"
        }
    }
}
